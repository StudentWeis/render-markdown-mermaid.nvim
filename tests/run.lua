vim.opt.runtimepath:prepend(vim.fn.getcwd())
for path in (vim.env.NVIM_TEST_RTP or ''):gmatch('[^:]+') do
    vim.opt.runtimepath:append(path)
end

local Renderer = require('render_markdown_mermaid.renderer')
local fences_mod = require('render_markdown_mermaid.fences')
local plugin = require('render_markdown_mermaid')
local failures, passed = {}, 0
local original_system = vim.system
local original_api = package.loaded['render-markdown']
local buffers, engines = {}, {}
local workers, requests

local function equal(expected, actual)
    assert(vim.deep_equal(expected, actual), 'expected ' .. vim.inspect(expected) .. ', got ' .. vim.inspect(actual))
end

local function buffer(lines)
    local buf = vim.api.nvim_create_buf(true, false)
    buffers[#buffers + 1] = buf
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines or {})
    return buf
end

local function context(buf)
    local parser = vim.treesitter.get_parser(buf, 'markdown')
    return { buf = buf, root = parser:parse()[1]:root(), last = true }
end

local function wait(predicate)
    assert(vim.wait(4000, predicate, 10), 'Timed out waiting for result')
end

local function mock_engine(opts)
    workers = {}
    requests = {}
    vim.system = function(command, options, on_exit)
        local proc = {
            command = command,
            options = options,
            on_exit = on_exit,
            killed = false,
            eof = false,
            written = {},
        }
        function proc:write(data)
            if data == nil then
                self.eof = true
                if on_exit then
                    on_exit({ code = 0, signal = 0, stdout = '', stderr = '' })
                end
                return
            end
            self.written[#self.written + 1] = data
            local ok, decoded = pcall(vim.json.decode, vim.trim(data))
            local req = {
                worker = self,
                id = ok and decoded.id or nil,
                source = ok and decoded.source or data,
                raw = data,
            }
            requests[#requests + 1] = req
        end
        function proc:kill()
            self.killed = true
        end
        workers[#workers + 1] = proc
        return proc
    end
    local engine = Renderer.new(vim.tbl_extend('force', {
        node = vim.v.progpath,
        bridge = vim.fn.getcwd() .. '/dist/render.mjs',
        timeout = 2000,
        cache_size = 2,
        max_concurrent = 2,
        allow_warnings = false,
    }, opts or {}))
    engines[#engines + 1] = engine
    return engine
end

local function request(engine, buf, sources)
    engine:begin(buf)
    local results = {}
    for _, source in ipairs(sources) do
        results[#results + 1] = engine:get(buf, source)
    end
    engine:finish(buf)
    return results
end

local function complete(req, payload)
    if payload and payload.raw_stdout ~= nil then
        req.worker.options.stdout(nil, payload.raw_stdout)
    elseif payload and payload.exit then
        if payload.stderr and req.worker.options.stderr then
            req.worker.options.stderr(nil, payload.stderr)
        end
        req.worker.on_exit(payload.exit)
    else
        local response = vim.tbl_extend('force', {
            id = req.id,
            ok = true,
            lines = { '图' },
            spans = { { { '图', 'text' } } },
            warnings = {},
        }, payload or {})
        req.worker.options.stdout(nil, vim.json.encode(response) .. '\n')
    end
    vim.wait(30, function()
        return false
    end, 5)
end

local function test(name, run)
    local ok, err = xpcall(run, debug.traceback)
    for _, engine in ipairs(engines) do
        engine:dispose()
    end
    engines = {}
    for _, buf in ipairs(buffers) do
        if vim.api.nvim_buf_is_valid(buf) then
            vim.api.nvim_buf_delete(buf, { force = true })
        end
    end
    buffers = {}
    vim.system = original_system
    package.loaded['render-markdown'] = original_api
    if ok then
        passed = passed + 1
        print('PASS ' .. name)
    else
        failures[#failures + 1] = name .. '\n' .. err
        print('FAIL ' .. name)
    end
end

test('only unindented top-level closed Mermaid fences (case-insensitive) are extracted', function()
    local buf = buffer({
        '# Heading',
        '',
        '```mermaid',
        'graph LR',
        ' A-->B',
        '```',
        '',
        '```Mermaid',
        'graph TD',
        ' C-->D',
        '```',
        '',
        '  ```mermaid',
        '  graph LR',
        '  X-->Y',
        '  ```',
        '',
        '> ```mermaid',
        '> graph LR',
        '> A-->B',
        '> ```',
        '',
        '- item',
        '',
        '  ```mermaid',
        '  graph LR',
        '  A-->B',
        '  ```',
        '',
        '````markdown',
        '```mermaid',
        'graph LR',
        ' N-->M',
        '```',
        '````',
        '',
        '```lua',
        'print(1)',
        '```',
        '',
        '```mermaid',
        'graph LR',
        ' A-->C',
    })
    local extracted = fences_mod.collect(context(buf))
    equal(2, #extracted)
    equal(2, extracted[1].row)
    equal('graph LR\n A-->B', extracted[1].source)
    equal(7, extracted[2].row)
    equal('graph TD\n C-->D', extracted[2].source)
end)

test('duplicate requests and edits outside a diagram reuse conversions', function()
    local engine = mock_engine()
    local buf = buffer({ 'text' })
    request(engine, buf, { 'A', 'A' })
    equal(1, #requests)
    complete(requests[1])
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { 'new text', 'more text' })
    equal('ready', request(engine, buf, { 'A' })[1].status)
    equal(1, #requests)
end)

test('removed fences and detached buffers reject late callbacks', function()
    local engine = mock_engine()
    local buf = buffer()
    request(engine, buf, { 'old' })
    request(engine, buf, { 'new' })
    assert(workers[1].killed)
    complete(requests[1])
    assert(not engine.cache.old)
    vim.api.nvim_buf_delete(buf, { force = true })
    assert(workers[2].killed)
    complete(requests[2])
    assert(not engine.buffers[buf])
    assert(not engine.cache.new)
end)

test('conversion concurrency is bounded and sequential work reuses pooled workers', function()
    local engine = mock_engine({ max_concurrent = 1 })
    local buf = buffer()
    request(engine, buf, { 'A', 'B', 'C' })
    equal(1, #requests)
    equal(1, #workers)
    complete(requests[1])
    equal(2, #requests)
    equal(1, #workers)
    complete(requests[2])
    equal(3, #requests)
    equal(1, #workers)
    complete(requests[3])
    for _, result in ipairs(request(engine, buf, { 'A', 'B', 'C' })) do
        equal('ready', result.status)
    end
    equal(2, vim.tbl_count(engine.cache))
    equal(3, #requests)
    equal(1, #workers)
end)

test('worker timeout and unexpected exit kill and recover cleanly on next conversion', function()
    local engine = mock_engine({ timeout = 40, max_concurrent = 1 })
    local buf = buffer()
    request(engine, buf, { 'slow' })
    equal(1, #workers)
    wait(function()
        return engine.cache.slow ~= nil
    end)
    assert(workers[1].killed)
    equal('error', engine.cache.slow.result.status)
    assert(engine.cache.slow.result.message:find('timed out'), engine.cache.slow.result.message)

    request(engine, buf, { 'crash' })
    equal(2, #workers)
    complete(requests[2], { exit = { code = 1, signal = 0 }, stderr = 'boom' })
    equal('error', engine.cache.crash.result.status)
    assert(engine.cache.crash.result.message:find('boom'), engine.cache.crash.result.message)

    request(engine, buf, { 'healthy' })
    equal(3, #workers)
    complete(requests[3])
    equal('ready', request(engine, buf, { 'healthy' })[1].status)
end)

test('warnings, malformed payloads, and bridge errors are cached failures with snippets', function()
    local cases = {
        {
            payload = { lines = { 'partial' }, spans = { { { 'partial', 'text' } } }, warnings = { 'unknown stmt' } },
            match = 'warnings',
        },
        {
            payload = { lines = { 1 }, warnings = {} },
            match = 'Invalid bridge',
        },
        {
            payload = { lines = { '\27[31m' }, warnings = {} },
            match = 'Invalid bridge',
        },
        {
            payload = { raw_stdout = 'unexpected noise\n' },
            match = 'got: unexpected noise',
        },
        {
            payload = { ok = false, error = 'Unsupported Mermaid diagram' },
            match = 'Unsupported Mermaid',
        },
    }
    for _, case in ipairs(cases) do
        local engine = mock_engine()
        local buf = buffer()
        request(engine, buf, { 'bad' })
        complete(requests[1], case.payload)
        local result = request(engine, buf, { 'bad' })[1]
        equal('error', result.status)
        assert(result.message:find(case.match, 1, true), result.message)
        equal(1, #requests)
    end
end)

test('allow_warnings renders partial output while preserving warnings in info', function()
    local engine = mock_engine({ allow_warnings = true })
    local buf = buffer()
    local state = engine:begin(buf, 80)
    state.report[#state.report + 1] = { row = 4, source = 'warned' }
    engine:get(buf, 'warned')
    engine:finish(buf)
    complete(requests[1], {
        lines = { 'BOX' },
        spans = { { { 'BOX', 'border' } } },
        warnings = { 'dropped statement' },
    })
    local info = engine:info(buf)
    equal('ready', info.diagrams[1].status)
    equal({ 'dropped statement' }, info.diagrams[1].warnings)
    equal(3, info.diagrams[1].width)
    equal(80, info.diagrams[1].available_width)
end)

test('missing executable and bridge are actionable failures without spawning', function()
    for _, opts in ipairs({ { node = '/missing/node' }, { bridge = '/missing/render.mjs' } }) do
        local engine = mock_engine(opts)
        local buf = buffer()
        request(engine, buf, { 'A' })
        local result = request(engine, buf, { 'A' })[1]
        equal('error', result.status)
        assert(result.message:find('not found'))
        equal(0, #workers)
    end
end)

test('content cache evicts least recently used results and shares across buffers', function()
    local engine = mock_engine()
    local first, second = buffer(), buffer()
    request(engine, first, { 'A' })
    complete(requests[1])
    request(engine, first, { 'B' })
    complete(requests[2])
    equal('ready', request(engine, second, { 'A' })[1].status)
    request(engine, first, { 'C' })
    complete(requests[3])
    assert(engine.cache.A)
    assert(not engine.cache.B)
    assert(engine.cache.C)
end)

test('visible viewport fences are prioritized ahead of off-screen fences', function()
    local engine = mock_engine({ max_concurrent = 1 })
    local lines = {}
    for i = 1, 120 do
        lines[i] = 'line ' .. i
    end
    local buf = buffer(lines)
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_win_set_cursor(0, { 110, 0 })
    vim.cmd('normal! zz')

    local state = engine:begin(buf, 80)
    state.report[#state.report + 1] = { row = 1, source = 'top_offscreen' }
    engine:get(buf, 'top_offscreen')
    state.report[#state.report + 1] = { row = 108, source = 'visible_fence' }
    engine:get(buf, 'visible_fence')
    engine:finish(buf)

    equal(1, #requests)
    equal('visible_fence', requests[1].source)
    complete(requests[1])
    equal(2, #requests)
    equal('top_offscreen', requests[2].source)
end)

test('public refresh retries until a handler parse acknowledges the result', function()
    local engine = mock_engine()
    local buf = vim.api.nvim_get_current_buf()
    local render_calls = 0
    package.loaded['render-markdown'] = {
        get = function()
            return true
        end,
        render = function()
            render_calls = render_calls + 1
            if render_calls == 3 then
                request(engine, buf, { 'A' })
            end
        end,
    }
    request(engine, buf, { 'A' })
    complete(requests[1])
    wait(function()
        return render_calls == 3
    end)
    vim.wait(300, function()
        return false
    end, 10)
    equal(3, render_calls)
end)

test('per-buffer api.get(buf) false stops retries without calling render', function()
    local engine = mock_engine()
    local buf = vim.api.nvim_get_current_buf()
    local get_arg, render_calls = nil, 0
    package.loaded['render-markdown'] = {
        get = function(arg)
            get_arg = arg
            return false
        end,
        render = function()
            render_calls = render_calls + 1
        end,
    }
    request(engine, buf, { 'A' })
    complete(requests[1])
    wait(function()
        return engine.buffers[buf].refresh == nil
    end)
    equal(buf, get_arg)
    equal(0, render_calls)
    equal(true, engine.buffers[buf].needs_refresh)
end)

test('non-rendering buffers stop refresh retries without a false conversion error', function()
    local engine = mock_engine()
    local buf = vim.api.nvim_get_current_buf()
    local render_calls = 0
    package.loaded['render-markdown'] = {
        get = function()
            return true
        end,
        render = function()
            render_calls = render_calls + 1
        end,
    }
    request(engine, buf, { 'A' })
    complete(requests[1])
    wait(function()
        return engine.buffers[buf].refresh == nil
    end)
    equal(7, render_calls)
    equal(nil, engine.buffers[buf].refresh_error)
    equal(true, engine.buffers[buf].needs_refresh)
    equal('ready', request(engine, buf, { 'A' })[1].status)
end)

test('retry recovers cached failures, preserves custom options, and disposed renderers reject callbacks', function()
    local node = vim.fn.tempname()
    local spawns = 0
    vim.system = function(...)
        spawns = spawns + 1
        return original_system(...)
    end
    local buf = buffer({ '```mermaid', 'graph LR', ' A[Recovered]-->B[Preview]', '```' })
    vim.api.nvim_set_current_buf(buf)
    package.loaded['render-markdown'] = {
        get = function()
            return true
        end,
        render = function()
            plugin.parse(context(buf))
        end,
    }
    plugin.setup({
        node = node,
        allow_warnings = true,
        highlights = { border = 'Special' },
    })
    plugin.parse(context(buf))
    equal('error', plugin.info(buf).diagrams[1].status)
    equal(0, spawns)
    assert(vim.uv.fs_symlink(vim.fn.exepath('node'), node))
    local ok, err = xpcall(function()
        vim.cmd('MermaidPreviewRetry')
        wait(function()
            return plugin.info(buf).diagrams[1] and plugin.info(buf).diagrams[1].status == 'ready'
        end)
        local cfg = plugin.config()
        equal(true, cfg.allow_warnings)
        equal('Special', cfg.highlights.border)
        local marks = plugin.parse(context(buf))
        equal(1, #marks)
        equal(1, spawns)
        assert(vim.inspect(marks[1].opts.virt_lines):find('Special'), 'Custom highlight was lost on retry')
    end, debug.traceback)
    vim.uv.fs_unlink(node)
    assert(ok, err)

    local engine = mock_engine()
    request(engine, buf, { 'old' })
    engine:dispose()
    assert(workers[1].killed)
    complete(requests[1])
    equal({}, engine.cache)
end)

test(
    'real bridge emits semantic highlights, handles narrow splits, ignores floating windows, and tolerates omitted ctx.last',
    function()
        local spawns = 0
        vim.system = function(...)
            spawns = spawns + 1
            return original_system(...)
        end
        plugin.setup()
        local buf = buffer({ '# Test', '', '```mermaid', 'graph LR', ' A[Server] <--> B[Resource]', '```', '', 'End' })
        vim.api.nvim_set_current_buf(buf)
        local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        local ctx_no_last = { buf = buf, root = context(buf).root }
        equal({}, plugin.parse(ctx_no_last))
        wait(function()
            return plugin.info(buf).diagrams[1].status == 'ready'
        end)
        local marks = plugin.parse(ctx_no_last)
        equal(1, #marks)
        equal(2, marks[1].start_row)
        local inspected = vim.inspect(marks[1].opts.virt_lines)
        assert(inspected:find('Server'))
        assert(inspected:find('RenderMarkdownMermaidBorder'))
        assert(inspected:find('RenderMarkdownMermaidText'))
        assert(inspected:find('RenderMarkdownMermaidEdge'))
        equal(before, vim.api.nvim_buf_get_lines(buf, 0, -1, false))

        -- Floating window displaying the same buffer must not shrink available width.
        local float_win = vim.api.nvim_open_win(buf, false, {
            relative = 'editor',
            row = 1,
            col = 1,
            width = 10,
            height = 5,
        })
        equal(1, #plugin.parse(context(buf)))
        vim.api.nvim_win_close(float_win, true)

        vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'Extra paragraph', '' })
        marks = plugin.parse(context(buf))
        equal(4, marks[1].start_row)
        equal(1, spawns)
        vim.cmd('vsplit')
        local narrow = vim.api.nvim_get_current_win()
        vim.api.nvim_win_set_width(narrow, 12)
        equal({}, plugin.parse(context(buf)))
        local info = plugin.info(buf)
        equal('too_wide', info.diagrams[1].status)
        assert(info.diagrams[1].message:find('exceeds available window width'), info.diagrams[1].message)
        assert(plugin.format_info(info):find('too_wide'), plugin.format_info(info))
        vim.cmd('close')
        equal(1, #plugin.parse(context(buf)))
        equal(1, spawns)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'No diagram' })
        equal({}, plugin.parse(context(buf)))
        equal({}, plugin.info(buf).diagrams)
    end
)

test('healthcheck validates runtime and bridge smoke test without errors', function()
    local errors, oks = {}, {}
    local original_health = vim.health
    vim.health = {
        start = function() end,
        ok = function(msg)
            oks[#oks + 1] = msg
        end,
        info = function() end,
        warn = function() end,
        error = function(msg)
            errors[#errors + 1] = msg
        end,
    }
    package.loaded['render-markdown'] = {
        get = function()
            return true
        end,
        render = function() end,
    }
    local ok, err = pcall(require('render_markdown_mermaid.health').check)
    vim.health = original_health
    assert(ok, err)
    equal({}, errors)
    assert(vim.tbl_contains(oks, 'Prebuilt bridge smoke test passed'), vim.inspect(oks))
end)

if #failures > 0 then
    io.stderr:write(table.concat(failures, '\n\n') .. '\n')
    vim.cmd('cquit 1')
else
    print(('%d Lua tests passed'):format(passed))
    vim.cmd('qa!')
end
