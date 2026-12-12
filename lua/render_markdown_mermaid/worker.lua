local WorkerPool = {}
WorkerPool.__index = WorkerPool

local DEFAULT_IDLE_TIMEOUT = 30000

local function close_timer(timer)
    if timer and not timer:is_closing() then
        pcall(timer.stop, timer)
        pcall(timer.close, timer)
    end
end

---@param options table
---@return table
function WorkerPool.new(options)
    return setmetatable({
        options = options,
        idle = {},
        all = {},
        next_id = 0,
        disposed = false,
        idle_timeout = options.idle_timeout or DEFAULT_IDLE_TIMEOUT,
    }, WorkerPool)
end

---@private
---@param worker table
function WorkerPool:remove_idle(worker)
    close_timer(worker.idle_timer)
    worker.idle_timer = nil
    for index, item in ipairs(self.idle) do
        if item == worker then
            table.remove(self.idle, index)
            return
        end
    end
end

---@private
---@param worker table
function WorkerPool:destroy(worker)
    if worker.dead then
        return
    end
    worker.dead = true
    self:remove_idle(worker)
    self.all[worker] = nil
    if worker.request then
        close_timer(worker.request.timer)
        worker.request = nil
    end
    if worker.process then
        pcall(worker.process.kill, worker.process, 15)
        worker.process = nil
    end
end

---@private
---@param worker table
function WorkerPool:release(worker)
    if self.disposed or worker.dead or not self.all[worker] then
        return
    end
    self.idle[#self.idle + 1] = worker
    local timer = vim.uv.new_timer()
    worker.idle_timer = timer
    timer:start(
        self.idle_timeout,
        0,
        vim.schedule_wrap(function()
            if self.disposed or worker.dead or worker.idle_timer ~= timer then
                return
            end
            self:remove_idle(worker)
            self.all[worker] = nil
            worker.dead = true
            local process = worker.process
            worker.process = nil
            if process then
                local ok = pcall(process.write, process, nil)
                if not ok then
                    pcall(process.kill, process, 15)
                end
            end
        end)
    )
end

---@private
---@param worker table
---@param line string
function WorkerPool:handle_line(worker, line)
    local request = worker.request
    if not request then
        self:destroy(worker)
        return
    end
    worker.request = nil
    close_timer(request.timer)

    local ok, data = pcall(vim.json.decode, line)
    if not ok or type(data) ~= 'table' or data.id ~= request.id or type(data.ok) ~= 'boolean' then
        self:destroy(worker)
        request.callback({ code = 0, signal = 0, stdout = line, stderr = '' })
        return
    end

    self:release(worker)
    if data.ok then
        request.callback({ code = 0, signal = 0, stdout = line, stderr = '', parsed = data })
    else
        local message = type(data.error) == 'string' and data.error or 'Bridge conversion failed'
        request.callback({ code = 1, signal = 0, stdout = '', stderr = message })
    end
end

---@private
---@return table?, string?
function WorkerPool:spawn()
    local worker = {
        buffer = '',
        stderr = {},
        dead = false,
    }
    local ok, process = pcall(
        vim.system,
        { self.options.node, self.options.bridge, '--worker' },
        {
            stdin = true,
            text = true,
            stdout = function(err, data)
                if err or not data then
                    return
                end
                vim.schedule(function()
                    if self.disposed or worker.dead then
                        return
                    end
                    worker.buffer = worker.buffer .. data
                    while not worker.dead do
                        local newline = worker.buffer:find('\n', 1, true)
                        if not newline then
                            break
                        end
                        local line = worker.buffer:sub(1, newline - 1):gsub('\r$', '')
                        worker.buffer = worker.buffer:sub(newline + 1)
                        if line ~= '' then
                            self:handle_line(worker, line)
                        end
                    end
                end)
            end,
            stderr = function(err, data)
                if not err and data then
                    worker.stderr[#worker.stderr + 1] = data
                end
            end,
        },
        vim.schedule_wrap(function(result)
            if worker.dead then
                return
            end
            worker.dead = true
            self:remove_idle(worker)
            self.all[worker] = nil
            worker.process = nil
            local request = worker.request
            worker.request = nil
            if request then
                close_timer(request.timer)
                local stderr = table.concat(worker.stderr)
                if stderr == '' and type(result.stderr) == 'string' then
                    stderr = result.stderr
                end
                local code = result.code
                if code == 0 then
                    code = 1
                end
                request.callback({
                    code = code,
                    signal = result.signal or 0,
                    stdout = worker.buffer,
                    stderr = stderr,
                })
            end
        end)
    )
    if not ok then
        return nil, tostring(process)
    end
    worker.process = process
    self.all[worker] = true
    return worker, nil
end

---@private
---@return table?, string?, boolean
function WorkerPool:acquire()
    while #self.idle > 0 do
        local worker = table.remove(self.idle)
        close_timer(worker.idle_timer)
        worker.idle_timer = nil
        if not worker.dead and worker.process then
            return worker, nil, true
        end
    end
    local worker, err = self:spawn()
    return worker, err, false
end

---@param source string
---@param callback fun(result: table)
---@return table?, string?
function WorkerPool:run(source, callback)
    if self.disposed then
        return nil, 'Renderer disposed'
    end
    local worker, err, reused = self:acquire()
    if not worker then
        return nil, err
    end
    self.next_id = self.next_id + 1
    local id = self.next_id
    local payload = vim.json.encode({ id = id, source = source }) .. '\n'
    local wrote, write_err = pcall(worker.process.write, worker.process, payload)
    if not wrote and reused then
        self:destroy(worker)
        worker, err = self:spawn()
        if not worker then
            return nil, err
        end
        wrote, write_err = pcall(worker.process.write, worker.process, payload)
    end
    if not wrote then
        self:destroy(worker)
        return nil, tostring(write_err)
    end

    local timer = vim.uv.new_timer()
    local request = {
        id = id,
        callback = callback,
        timer = timer,
    }
    worker.request = request
    timer:start(
        self.options.timeout,
        0,
        vim.schedule_wrap(function()
            if self.disposed or worker.request ~= request then
                return
            end
            worker.request = nil
            self:destroy(worker)
            callback({ code = 124, signal = 15, stdout = '', stderr = '' })
        end)
    )

    local pool = self
    local handle = {}
    function handle:kill()
        if worker.request == request then
            worker.request = nil
            close_timer(timer)
            pool:destroy(worker)
        end
    end
    return handle, nil
end

function WorkerPool:dispose()
    self.disposed = true
    local workers = {}
    for worker in pairs(self.all) do
        workers[#workers + 1] = worker
    end
    for _, worker in ipairs(workers) do
        self:destroy(worker)
    end
    self.idle = {}
    self.all = {}
end

return WorkerPool
