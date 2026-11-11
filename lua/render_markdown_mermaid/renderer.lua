local Renderer = {}
Renderer.__index = Renderer
local lifecycle = vim.api.nvim_create_augroup('RenderMarkdownMermaid', { clear = false })

local function failure(message)
    return { status = 'error', message = message }
end

-- Validate the process boundary once. Internal users only see ready/error results.
local function decode(result)
    if result.code ~= 0 then
        local message = vim.trim(result.stderr or '')
        if result.code == 124 then
            message = 'Conversion timed out'
        elseif message == '' then
            message = ('Bridge exited with code %s (signal %s)'):format(result.code, result.signal)
        end
        return failure(message)
    end
    local ok, data = pcall(vim.json.decode, result.stdout or '')
    local function strings(value)
        if type(value) ~= 'table' or not vim.islist(value) then
            return false
        end
        for _, text in ipairs(value) do
            if type(text) ~= 'string' or text:find('[%z\1-\31\127]') then
                return false
            end
        end
        return true
    end
    if not ok or type(data) ~= 'table' or not strings(data.lines) or not strings(data.warnings) then
        return failure('Invalid bridge response: expected lines and warnings arrays of printable strings')
    end
    if #data.warnings > 0 then
        return failure('Mermaid warnings: ' .. table.concat(data.warnings, '; '))
    end
    if #data.lines == 0 then
        return failure('Bridge returned an empty diagram')
    end
    local lines = {}
    for _, line in ipairs(data.lines) do
        lines[#lines + 1] = line:gsub('%s+$', '')
    end
    return { status = 'ready', lines = lines }
end

function Renderer.new(options)
    return setmetatable({ options = options, buffers = {}, cache = {}, clock = 0, disposed = false }, Renderer)
end

function Renderer:remember(source, result)
    self.clock = self.clock + 1
    self.cache[source] = { result = result, used = self.clock }
    local count, oldest, age = 0, nil, math.huge
    for key, item in pairs(self.cache) do
        count = count + 1
        if item.used < age then
            oldest, age = key, item.used
        end
    end
    if count > self.options.cache_size then
        self.cache[oldest] = nil
    end
end

function Renderer:forget(buf)
    local state = self.buffers[buf]
    self.buffers[buf] = nil
    if state then
        state.refresh = nil
        vim.api.nvim_del_autocmd(state.cleanup)
        for _, item in pairs(state.items) do
            if item.job then
                item.job:kill(15)
            end
        end
    end
end

function Renderer:dispose()
    self.disposed = true
    for buf in pairs(self.buffers) do
        self:forget(buf)
    end
    self.cache = {}
end

-- A render request may be dropped inside render-markdown's debounce window.
-- Retry through the public API until parse acknowledges it, without reading its state.
function Renderer:refresh(buf, state)
    if state.refresh then
        return
    end
    local token = {}
    state.refresh = token
    local delays = { 0, 50, 100, 200, 400, 800, 1600 }
    local function attempt(index)
        vim.defer_fn(function()
            if self.disposed or self.buffers[buf] ~= state or state.refresh ~= token then
                return
            end
            if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
                return
            end
            local ok, api = pcall(require, 'render-markdown')
            if not ok or type(api.render) ~= 'function' or type(api.get) ~= 'function' then
                state.refresh_error = 'render-markdown public render/get API is unavailable'
                state.refresh = nil
                return
            end
            if not api.get() or #vim.fn.win_findbuf(buf) == 0 then
                state.refresh = nil
                return
            end
            local rendered, err = pcall(api.render, { buf = buf })
            if not rendered then
                state.refresh_error = tostring(err)
                state.refresh = nil
                return
            end
            if index < #delays then
                attempt(index + 1)
            else
                -- Disabled buffers and non-rendering modes legitimately do not parse.
                -- A missing acknowledgement is not a conversion error.
                vim.schedule(function()
                    if state.refresh == token then
                        state.refresh = nil
                    end
                end)
            end
        end, delays[index])
    end
    attempt(1)
end

function Renderer:state(buf)
    local state = self.buffers[buf]
    if not state then
        state = { items = {}, report = {} }
        self.buffers[buf] = state
        -- Own the cleanup handle so repeated setup/retry does not retain old
        -- renderer instances through permanent buffer-attachment callbacks.
        state.cleanup = vim.api.nvim_create_autocmd({ 'BufUnload', 'BufWipeout' }, {
            group = lifecycle,
            buffer = buf,
            callback = function()
                self:forget(buf)
            end,
        })
    end
    return state
end

function Renderer:begin(buf)
    local state = self:state(buf)
    state.refresh = nil
    state.refresh_error = nil
    if not state.collecting then
        state.collecting = {}
        state.report = {}
    end
    return state
end

function Renderer:get(buf, source)
    local state = self.buffers[buf]
    state.collecting[source] = true
    local item = state.items[source]
    if item then
        return item.result
    end
    local cached = self.cache[source]
    if cached then
        self.clock = self.clock + 1
        cached.used = self.clock
    end
    item = { result = cached and cached.result or { status = 'queued' } }
    state.items[source] = item
    return item.result
end

function Renderer:pump(buf, state)
    local active = 0
    for _, item in pairs(state.items) do
        if item.result.status == 'running' then
            active = active + 1
        end
    end
    for source, item in pairs(state.items) do
        if active >= self.options.max_concurrent then
            break
        end
        if item.result.status == 'queued' then
            if vim.fn.executable(self.options.node) ~= 1 then
                item.result = failure('Node executable not found: ' .. self.options.node)
            elseif vim.fn.filereadable(self.options.bridge) ~= 1 then
                item.result = failure('Prebuilt bridge not found: ' .. self.options.bridge)
            else
                item.result = { status = 'running' }
                local ok, job = pcall(
                    vim.system,
                    { self.options.node, self.options.bridge },
                    {
                        stdin = source,
                        text = true,
                        timeout = self.options.timeout,
                    },
                    vim.schedule_wrap(function(result)
                        if self.disposed or self.buffers[buf] ~= state or state.items[source] ~= item then
                            return
                        end
                        item.job = nil
                        item.result = decode(result)
                        self:remember(source, item.result)
                        self:refresh(buf, state)
                        self:pump(buf, state)
                    end)
                )
                if ok then
                    item.job = job
                    active = active + 1
                else
                    item.result = failure('Unable to start Node: ' .. tostring(job))
                end
            end
            if item.result.status == 'error' then
                self:remember(source, item.result)
            end
        end
    end
end

function Renderer:finish(buf)
    local state = self.buffers[buf]
    for source, item in pairs(state.items) do
        if not state.collecting[source] then
            state.items[source] = nil
            if item.job then
                item.job:kill(15)
            end
        end
    end
    state.collecting = nil
    self:pump(buf, state)
end

function Renderer:info(buf)
    local state = self.buffers[buf]
    if not state then
        return { diagrams = {}, message = 'No Mermaid fences parsed in this buffer' }
    end
    local diagrams = {}
    for _, fence in ipairs(state.report) do
        local result = state.items[fence.source].result
        local status = result.status
        local message = result.message
        if status == 'ready' then
            local width = require('render_markdown_mermaid.fences').width(buf)
            for _, line in ipairs(result.lines) do
                if vim.fn.strdisplaywidth(line) > width then
                    status, message = 'too_wide', 'Diagram exceeds available window width'
                    break
                end
            end
        end
        diagrams[#diagrams + 1] = { row = fence.row + 1, status = status, message = message }
    end
    return { diagrams = diagrams, refresh_error = state.refresh_error }
end

return Renderer
