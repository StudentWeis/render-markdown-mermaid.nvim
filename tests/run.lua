vim.opt.runtimepath:prepend(vim.fn.getcwd())
for path in (vim.env.NVIM_TEST_RTP or ''):gmatch('[^:]+') do
    vim.opt.runtimepath:append(path)
end

local Renderer = require('render_markdown_mermaid.renderer')
local plugin = require('render_markdown_mermaid')
local failures, passed = {}, 0
local original_system = vim.system
local original_api = package.loaded['render-markdown']
local buffers, engines = {}, {}
local jobs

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
    jobs = {}
    vim.system = function(command, options, callback)
        local job = { command = command, source = options.stdin, callback = callback }
        function job:kill()
            self.killed = true
        end
        jobs[#jobs + 1] = job
        return job
    end
    local engine = Renderer.new(vim.tbl_extend('force', {
        node = vim.v.progpath,
        bridge = vim.fn.getcwd() .. '/dist/render.mjs',
        timeout = 2000,
        cache_size = 2,
        max_concurrent = 2,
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

local function complete(job, result)
    job.callback(result or { code = 0, signal = 0, stdout = '{"lines":["图"],"warnings":[]}', stderr = '' })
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

test('only top-level closed Mermaid fences are extracted', function()
    local buf = buffer({
        '# Heading',
        '',
        '```mermaid',
        'graph LR',
        ' A-->B',
        '```',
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
        '```lua',
        'print(1)',
        '```',
        '',
        '```mermaid',
        'graph LR',
        ' A-->C',
    })
    local fences = require('render_markdown_mermaid.fences').collect(context(buf))
    equal(1, #fences)
    equal(2, fences[1].row)
    equal('graph LR\n A-->B', fences[1].source)
end)

test('duplicate requests and edits outside a diagram reuse conversions', function()
    local engine = mock_engine()
    local buf = buffer({ 'text' })
    request(engine, buf, { 'A', 'A' })
    equal(1, #jobs)
    complete(jobs[1])
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { 'new text', 'more text' })
    equal('ready', request(engine, buf, { 'A' })[1].status)
    equal(1, #jobs)
end)

test('removed fences and detached buffers reject late callbacks', function()
    local engine = mock_engine()
    local buf = buffer()
    request(engine, buf, { 'old' })
    request(engine, buf, { 'new' })
    assert(jobs[1].killed)
    complete(jobs[1])
    assert(not engine.cache.old)
    vim.api.nvim_buf_delete(buf, { force = true })
    assert(jobs[2].killed)
    complete(jobs[2])
    assert(not engine.buffers[buf])
    assert(not engine.cache.new)
end)

test('conversion concurrency is bounded and queued work starts after completion', function()
    local engine = mock_engine({ max_concurrent = 1 })
    local buf = buffer()
    request(engine, buf, { 'A', 'B', 'C' })
    equal(1, #jobs)
    complete(jobs[1])
    equal(2, #jobs)
    complete(jobs[2])
    equal(3, #jobs)
    complete(jobs[3])
    for _, result in ipairs(request(engine, buf, { 'A', 'B', 'C' })) do
        equal('ready', result.status)
    end
    equal(2, vim.tbl_count(engine.cache))
    equal(3, #jobs)
end)

test('warnings, timeouts and malformed responses are cached failures', function()
    local cases = {
        {
            result = { code = 0, stdout = '{"lines":["partial"],"warnings":["unknown statement"]}' },
            match = 'warnings',
        },
        { result = { code = 124, stderr = '' }, match = 'timed out' },
        { result = { code = 0, stdout = '{"lines":[1],"warnings":[]}' }, match = 'Invalid bridge' },
        { result = { code = 0, stdout = '{"lines":["\\u001b[31m"],"warnings":[]}' }, match = 'Invalid bridge' },
    }
    for _, case in ipairs(cases) do
        local engine = mock_engine()
        local buf = buffer()
        request(engine, buf, { 'bad' })
        complete(jobs[1], case.result)
        local result = request(engine, buf, { 'bad' })[1]
        equal('error', result.status)
        assert(result.message:find(case.match), result.message)
        equal(1, #jobs)
    end
end)

test('missing executable and bridge are actionable failures without spawning', function()
    for _, opts in ipairs({ { node = '/missing/node' }, { bridge = '/missing/render.mjs' } }) do
        local engine = mock_engine(opts)
        local buf = buffer()
        request(engine, buf, { 'A' })
        local result = request(engine, buf, { 'A' })[1]
        equal('error', result.status)
        assert(result.message:find('not found'))
        equal(0, #jobs)
    end
end)

test('content cache evicts least recently used results and shares across buffers', function()
    local engine = mock_engine()
    local first, second = buffer(), buffer()
    request(engine, first, { 'A' })
    complete(jobs[1])
    request(engine, first, { 'B' })
    complete(jobs[2])
    equal('ready', request(engine, second, { 'A' })[1].status)
    request(engine, first, { 'C' })
    complete(jobs[3])
    assert(engine.cache.A)
    assert(not engine.cache.B)
    assert(engine.cache.C)
end)

test('public refresh retries until a handler parse acknowledges the result', function()
    local engine = mock_engine()
    local buf = vim.api.nvim_get_current_buf()
    local requests = 0
    package.loaded['render-markdown'] = {
        get = function()
            return true
        end,
        render = function()
            requests = requests + 1
            if requests == 3 then
                request(engine, buf, { 'A' })
            end
        end,
    }
    request(engine, buf, { 'A' })
    complete(jobs[1])
    wait(function()
        return requests == 3
    end)
    vim.wait(300, function()
        return false
    end, 10)
    equal(3, requests)
end)

test('non-rendering buffers stop refresh retries without a false conversion error', function()
    local engine = mock_engine()
    local buf = vim.api.nvim_get_current_buf()
    local requests = 0
    package.loaded['render-markdown'] = {
        get = function()
            return true
        end,
        render = function()
            requests = requests + 1
        end,
    }
    request(engine, buf, { 'A' })
    complete(jobs[1])
    wait(function()
        return engine.buffers[buf].refresh == nil
    end)
    equal(7, requests)
    equal(nil, engine.buffers[buf].refresh_error)
    equal('ready', request(engine, buf, { 'A' })[1].status)
end)

test('retry recovers cached failures and disposed renderers reject callbacks', function()
    local node = vim.fn.tempname()
    local calls = 0
    vim.system = function(...)
        calls = calls + 1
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
    plugin.setup({ node = node })
    plugin.parse(context(buf))
    equal('error', plugin.info(buf).diagrams[1].status)
    equal(0, calls)
    assert(vim.uv.fs_symlink(vim.fn.exepath('node'), node))
    local ok, err = xpcall(function()
        vim.cmd('MermaidPreviewRetry')
        wait(function()
            return plugin.info(buf).diagrams[1] and plugin.info(buf).diagrams[1].status == 'ready'
        end)
        equal(1, #plugin.parse(context(buf)))
        equal(1, calls)
    end, debug.traceback)
    vim.uv.fs_unlink(node)
    assert(ok, err)

    local engine = mock_engine()
    request(engine, buf, { 'old' })
    engine:dispose()
    assert(jobs[1].killed)
    complete(jobs[1])
    equal({}, engine.cache)
end)

test('real bridge moves cached previews with fences and handles narrow splits', function()
    local calls = 0
    vim.system = function(...)
        calls = calls + 1
        return original_system(...)
    end
    plugin.setup()
    local buf = buffer({ '# Test', '', '```mermaid', 'graph LR', ' A[Server] <--> B[Resource]', '```', '', 'End' })
    vim.api.nvim_set_current_buf(buf)
    local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    equal({}, plugin.parse(context(buf)))
    wait(function()
        return plugin.info(buf).diagrams[1].status == 'ready'
    end)
    local marks = plugin.parse(context(buf))
    equal(1, #marks)
    equal(2, marks[1].start_row)
    assert(vim.inspect(marks[1].opts.virt_lines):find('Server'))
    equal(before, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'Extra paragraph', '' })
    marks = plugin.parse(context(buf))
    equal(4, marks[1].start_row)
    equal(1, calls)
    vim.cmd('vsplit')
    local narrow = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_width(narrow, 12)
    equal({}, plugin.parse(context(buf)))
    equal('too_wide', plugin.info(buf).diagrams[1].status)
    vim.cmd('close')
    equal(1, #plugin.parse(context(buf)))
    equal(1, calls)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'No diagram' })
    equal({}, plugin.parse(context(buf)))
    equal({}, plugin.info(buf).diagrams)
end)

if #failures > 0 then
    io.stderr:write(table.concat(failures, '\n\n') .. '\n')
    vim.cmd('cquit 1')
else
    print(('%d Lua tests passed'):format(passed))
    vim.cmd('qa!')
end
