local fences = require('render_markdown_mermaid.fences')
local WorkerPool = require('render_markdown_mermaid.worker')

local Renderer = {}
Renderer.__index = Renderer
local lifecycle = vim.api.nvim_create_augroup('RenderMarkdownMermaid', { clear = false })

local VALID_ROLES = {
    border = true,
    text = true,
    edge = true,
    edgeLabel = true,
    title = true,
    none = true,
}

local function failure(message)
    return { status = 'error', message = message }
end

local function snippet(text)
    local clean = vim.trim((text or ''):gsub('[%z\1-\31\127]', function(ch)
        return ('\\x%02x'):format(ch:byte())
    end))
    if #clean > 120 then
        clean = clean:sub(1, 120) .. '...'
    end
    return clean
end

local function is_printable_string(value)
    return type(value) == 'string' and not value:find('[%z\1-\31\127]')
end

local function is_string_list(value)
    if type(value) ~= 'table' or not vim.islist(value) then
        return false
    end
    for _, text in ipairs(value) do
        if not is_printable_string(text) then
            return false
        end
    end
    return true
end

local function is_span_rows(value, expected_rows)
    if type(value) ~= 'table' or not vim.islist(value) or #value ~= expected_rows then
        return false
    end
    for _, row in ipairs(value) do
        if type(row) ~= 'table' or not vim.islist(row) then
            return false
        end
        for _, span in ipairs(row) do
            if
                type(span) ~= 'table'
                or not vim.islist(span)
                or #span ~= 2
                or not is_printable_string(span[1])
                or not VALID_ROLES[span[2]]
            then
                return false
            end
        end
    end
    return true
end

local function trim_spans(row)
    local out = {}
    for _, span in ipairs(row) do
        out[#out + 1] = { span[1], span[2] }
    end
    while #out > 0 do
        local last = out[#out]
        last[1] = last[1]:gsub('%s+$', '')
        if last[1] == '' then
            table.remove(out)
        else
            break
        end
    end
    return out
end

-- Validate the process boundary once. Internal users only see ready/error results.
local function decode(result, allow_warnings)
    if result.code ~= 0 then
        local message = vim.trim(result.stderr or '')
        if result.code == 124 then
            message = 'Conversion timed out'
        elseif message == '' then
            message = ('Bridge exited with code %s (signal %s)'):format(result.code, result.signal)
        end
        return failure(message)
    end
    local ok, data
    if type(result.parsed) == 'table' then
        ok, data = true, result.parsed
    else
        ok, data = pcall(vim.json.decode, result.stdout or '')
    end
    if
        not ok
        or type(data) ~= 'table'
        or not is_string_list(data.lines)
        or not is_string_list(data.warnings)
        or (data.spans ~= nil and not is_span_rows(data.spans, #data.lines))
    then
        local message = 'Invalid bridge response: expected lines and warnings arrays of printable strings'
        local preview = snippet(result.stdout)
        if preview ~= '' then
            message = message .. ' (got: ' .. preview .. ')'
        end
        return failure(message)
    end
    if #data.warnings > 0 and not allow_warnings then
        return failure('Mermaid warnings: ' .. table.concat(data.warnings, '; '))
    end
    if #data.lines == 0 then
        return failure('Bridge returned an empty diagram')
    end
    local lines = {}
    local spans = {}
    for i, line in ipairs(data.lines) do
        local trimmed = line:gsub('%s+$', '')
        lines[i] = trimmed
        if data.spans then
            spans[i] = trim_spans(data.spans[i])
        elseif trimmed ~= '' then
            spans[i] = { { trimmed, 'none' } }
        else
            spans[i] = {}
        end
    end
    return {
        status = 'ready',
        lines = lines,
        spans = spans,
        warnings = #data.warnings > 0 and data.warnings or nil,
    }
end

function Renderer.width_of(result)
    local ambiwidth = vim.o.ambiwidth
    if result._width and result._ambiwidth == ambiwidth then
        return result._width
    end
    local max_width = 0
    for _, line in ipairs(result.lines) do
        local width = vim.fn.strdisplaywidth(line)
        if width > max_width then
            max_width = width
        end
    end
    result._width = max_width
    result._ambiwidth = ambiwidth
    return max_width
end

function Renderer.new(options)
    local self = setmetatable({
        options = options,
        buffers = {},
        cache = {},
        clock = 0,
        disposed = false,
        pool = WorkerPool.new(options),
    }, Renderer)
    self.leave = vim.api.nvim_create_autocmd('VimLeavePre', {
        group = lifecycle,
        callback = function()
            self:dispose()
        end,
    })
    return self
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
        state.needs_refresh = false
        pcall(vim.api.nvim_del_autocmd, state.cleanup)
        pcall(vim.api.nvim_del_autocmd, state.resume)
        for _, item in pairs(state.items) do
            if item.job then
                pcall(item.job.kill, item.job, 15)
                item.job = nil
            end
        end
    end
end

function Renderer:dispose()
    if self.disposed then
        return
    end
    self.disposed = true
    pcall(vim.api.nvim_del_autocmd, self.leave)
    local bufs = vim.tbl_keys(self.buffers)
    for _, buf in ipairs(bufs) do
        self:forget(buf)
    end
    self.pool:dispose()
    self.cache = {}
end

local function has_ready_items(state)
    for _, item in pairs(state.items) do
        if item.result and item.result.status == 'ready' then
            return true
        end
    end
    return false
end

-- A render request may be dropped inside render-markdown's debounce window.
-- Retry through the public API until parse acknowledges it, without reading its state.
function Renderer:refresh(buf, state)
    state.needs_refresh = true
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
                state.refresh = nil
                return
            end
            local ok, api = pcall(require, 'render-markdown')
            if not ok or type(api.render) ~= 'function' or type(api.get) ~= 'function' then
                state.refresh_error = 'render-markdown public render/get API is unavailable'
                state.refresh = nil
                return
            end
            if not api.get(buf) or #vim.fn.win_findbuf(buf) == 0 then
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
                -- Keep needs_refresh set so returning to a rendering mode/window retries.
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
        state = { items = {}, report = {}, needs_refresh = false, last_width = nil }
        self.buffers[buf] = state
        -- Own cleanup handles so repeated setup/retry does not retain old
        -- renderer instances through permanent buffer-attachment callbacks.
        state.cleanup = vim.api.nvim_create_autocmd({ 'BufUnload', 'BufWipeout' }, {
            group = lifecycle,
            buffer = buf,
            callback = function()
                self:forget(buf)
            end,
        })
        state.resume = vim.api.nvim_create_autocmd({ 'BufWinEnter', 'WinEnter', 'ModeChanged' }, {
            group = lifecycle,
            buffer = buf,
            callback = function(args)
                if self.disposed or self.buffers[buf] ~= state then
                    return
                end
                if state.needs_refresh then
                    self:refresh(buf, state)
                elseif
                    (args.event == 'BufWinEnter' or args.event == 'WinEnter')
                    and state.last_width ~= nil
                    and has_ready_items(state)
                    and fences.width(buf) ~= state.last_width
                then
                    self:refresh(buf, state)
                end
            end,
        })
    end
    return state
end

function Renderer:begin(buf, width)
    local state = self:state(buf)
    state.refresh = nil
    state.refresh_error = nil
    state.needs_refresh = false
    if width ~= nil then
        state.last_width = width
    end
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

local function ordered_sources(buf, state)
    local ranges = fences.visible_ranges(buf)
    local visible, rest, seen = {}, {}, {}
    local function is_visible(row)
        for _, range in ipairs(ranges) do
            if row >= range[1] and row <= range[2] then
                return true
            end
        end
        return false
    end
    for _, fence in ipairs(state.report) do
        if not seen[fence.source] and state.items[fence.source] then
            seen[fence.source] = true
            if is_visible(fence.row) then
                visible[#visible + 1] = fence.source
            else
                rest[#rest + 1] = fence.source
            end
        end
    end
    for source in pairs(state.items) do
        if not seen[source] then
            seen[source] = true
            rest[#rest + 1] = source
        end
    end
    vim.list_extend(visible, rest)
    return visible
end

function Renderer:pump(buf, state)
    local active = 0
    for _, item in pairs(state.items) do
        if item.result.status == 'running' then
            active = active + 1
        end
    end
    for _, source in ipairs(ordered_sources(buf, state)) do
        if active >= self.options.max_concurrent then
            break
        end
        local item = state.items[source]
        if item and item.result.status == 'queued' then
            if vim.fn.executable(self.options.node) ~= 1 then
                item.result = failure('Node executable not found: ' .. self.options.node)
            elseif vim.fn.filereadable(self.options.bridge) ~= 1 then
                item.result = failure('Prebuilt bridge not found: ' .. self.options.bridge)
            else
                item.result = { status = 'running' }
                local job, err = self.pool:run(source, function(result)
                    if self.disposed or self.buffers[buf] ~= state or state.items[source] ~= item then
                        return
                    end
                    item.job = nil
                    item.result = decode(result, self.options.allow_warnings)
                    self:remember(source, item.result)
                    self:refresh(buf, state)
                    self:pump(buf, state)
                end)
                if job then
                    item.job = job
                    active = active + 1
                else
                    item.result = failure('Unable to start Node: ' .. tostring(err))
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
                pcall(item.job.kill, item.job, 15)
                item.job = nil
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
    local available = fences.width(buf)
    local diagrams = {}
    for _, fence in ipairs(state.report) do
        local entry = state.items[fence.source]
        local result = entry and entry.result or { status = 'queued' }
        local status = result.status
        local message = result.message
        local diagram_width
        if status == 'ready' then
            diagram_width = Renderer.width_of(result)
            if diagram_width > available then
                status = 'too_wide'
                message = ('Diagram width %d exceeds available window width %d'):format(diagram_width, available)
            end
        end
        diagrams[#diagrams + 1] = {
            row = fence.row + 1,
            status = status,
            message = message,
            width = diagram_width,
            available_width = diagram_width and available or nil,
            warnings = result.warnings,
        }
    end
    return { diagrams = diagrams, refresh_error = state.refresh_error }
end

return Renderer
