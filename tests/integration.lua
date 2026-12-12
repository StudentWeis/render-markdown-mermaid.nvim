vim.opt.runtimepath:prepend(vim.fn.getcwd())
for path in (vim.env.NVIM_TEST_RTP or ''):gmatch('[^:]+') do
    vim.opt.runtimepath:append(path)
end

local function run()
    local mermaid = require('render_markdown_mermaid')
    local markdown = require('render-markdown')
    local node_spawns, system = 0, vim.system
    vim.system = function(...)
        node_spawns = node_spawns + 1
        return system(...)
    end
    mermaid.setup()
    -- Run the async path separately with a long debounce. Other interactions
    -- use zero to avoid testing upstream's native toggle throttling instead.
    local debounce = tonumber(vim.env.NVIM_TEST_DEBOUNCE or '0')
    markdown.setup({
        debounce = debounce,
        render_modes = true,
        anti_conceal = { enabled = false },
        custom_handlers = {
            markdown = {
                extends = true,
                parse = function(ctx)
                    local marks = mermaid.parse(ctx)
                    -- Represents another custom handler sharing the single slot.
                    marks[#marks + 1] = {
                        conceal = false,
                        start_row = 0,
                        start_col = 0,
                        opts = { virt_text = { { ' COMPOSED', 'Comment' } } },
                    }
                    return marks
                end,
            },
        },
    })
    vim.cmd('runtime plugin/render-markdown.lua')
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buf)
    vim.bo[buf].filetype = 'markdown'
    local source = {
        '# Architecture',
        '',
        '```mermaid',
        'sequenceDiagram',
        ' participant A as 用户',
        ' participant B as 服务',
        ' A->>B: 请求',
        ' B-->>A: 返回',
        '```',
        '',
        '| Column | Value |',
        '| --- | --- |',
        '| A | B |',
        '',
        'End',
    }
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, source)
    local ns = vim.api.nvim_get_namespaces()['render-markdown.nvim']
    local function marks(target)
        return vim.api.nvim_buf_get_extmarks(target or buf, ns, 0, -1, { details = true })
    end
    local function preview(target, needle)
        for _, mark in ipairs(marks(target)) do
            if mark[4].virt_lines and vim.inspect(mark[4].virt_lines):find(needle or '用户') then
                return mark
            end
        end
    end
    local function wait(predicate, message)
        assert(vim.wait(6000, predicate, 10), message)
    end
    markdown.render({ buf = buf })
    wait(function()
        return preview() ~= nil
    end, 'Asynchronous preview was not applied through render-markdown')
    assert(preview()[2] == 2)
    local rendered_virt = vim.inspect(preview()[4].virt_lines)
    assert(rendered_virt:find('RenderMarkdownMermaidBorder'), 'Semantic border highlight missing')
    assert(rendered_virt:find('RenderMarkdownMermaidText'), 'Semantic text highlight missing')
    assert(vim.inspect(marks()):find('COMPOSED'), 'Composed custom handler was lost')
    assert(#marks() > 2, 'Builtin Markdown marks were lost')
    assert(vim.deep_equal(source, vim.api.nvim_buf_get_lines(buf, 0, -1, false)), 'Source changed')
    assert(node_spawns == 1, 'Duplicate Node worker spawns')

    if debounce > 0 then
        print('PASS real render-markdown: async completion with debounce=' .. debounce)
        return
    end

    -- Turn off while no further edit is needed, then turn on from cached content.
    markdown.disable()
    wait(function()
        return #marks() == 0
    end, 'Marks survived global disable')
    markdown.enable()
    wait(function()
        return preview() ~= nil
    end, 'Preview did not return after enable')
    assert(node_spawns == 1)

    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'New paragraph', '' })
    markdown.render({ buf = buf })
    wait(function()
        return preview() and preview()[2] == 4
    end, 'Preview did not move with source')
    assert(node_spawns == 1, 'Editing unrelated prose invalidated conversion cache')

    -- Per-buffer disabling must not be undone by a late asynchronous refresh.
    -- Also verifies worker reuse: second diagram does not spawn a second Node process.
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '```mermaid', 'graph LR', ' A[New]-->B[Diagram]', '```' })
    markdown.render({ buf = buf })
    markdown.buf_disable()
    wait(function()
        return #marks() == 0
    end, 'Marks survived buffer disable')
    wait(function()
        return mermaid.info(buf).diagrams[1] and mermaid.info(buf).diagrams[1].status == 'ready'
    end, 'Background diagram did not finish converting')
    vim.wait(400, function()
        return false
    end, 10)
    assert(#marks() == 0, 'Late completion reenabled a disabled buffer')
    assert(node_spawns == 1, 'Pooled Node worker was not reused')
    markdown.buf_enable()
    wait(function()
        return preview(buf, 'Diagram') ~= nil
    end, 'New diagram did not return after buffer enable')

    -- Returning to a buffer that finished converting while hidden recovers the preview.
    local other = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '```mermaid', 'graph LR', ' H[Hidden]-->R[Recovered]', '```' })
    markdown.render({ buf = buf })
    vim.api.nvim_set_current_buf(other)
    assert(preview(buf, 'Recovered') == nil, 'Preview should not exist before async worker finishes')
    wait(function()
        return mermaid.info(buf).diagrams[1] and mermaid.info(buf).diagrams[1].status == 'ready'
    end, 'Hidden buffer diagram did not finish converting')
    vim.wait(100, function()
        return false
    end, 10)
    assert(preview(buf, 'Recovered') == nil, 'Hidden buffer should not render while not displayed')
    vim.api.nvim_set_current_buf(buf)
    wait(function()
        return preview(buf, 'Recovered') ~= nil
    end, 'Preview did not recover after returning to hidden buffer')
    vim.api.nvim_buf_delete(other, { force = true })

    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '# No diagram', '', 'Only text' })
    markdown.render({ buf = buf })
    wait(function()
        for _, mark in ipairs(marks()) do
            if mark[4].virt_lines then
                return false
            end
        end
        return #mermaid.info(buf).diagrams == 0
    end, 'Preview survived fence deletion')
    vim.api.nvim_buf_delete(buf, { force = true })
    print(
        'PASS real render-markdown: async, debounce, worker reuse, highlights, hidden recovery, toggles, cache, deletion'
    )
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    io.stderr:write(err .. '\n')
    vim.cmd('cquit 1')
end
vim.cmd('qa!')
