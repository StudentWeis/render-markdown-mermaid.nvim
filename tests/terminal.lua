vim.opt.runtimepath:prepend(vim.fn.getcwd())
for path in (vim.env.NVIM_TEST_RTP or ''):gmatch('[^:]+') do
    vim.opt.runtimepath:append(path)
end
vim.o.swapfile = false
vim.o.shadafile = 'NONE'
vim.o.laststatus = 0
vim.o.showmode = false
vim.o.termguicolors = true
local mermaid = require('render_markdown_mermaid')
local markdown = require('render-markdown')
mermaid.setup()
markdown.setup({
    debounce = 0,
    anti_conceal = { enabled = false },
    custom_handlers = { markdown = { extends = true, parse = mermaid.parse } },
})
vim.cmd('runtime plugin/render-markdown.lua')

vim.api.nvim_create_autocmd('VimEnter', {
    once = true,
    callback = function()
        local buf = vim.api.nvim_get_current_buf()
        local source = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        local function screen()
            vim.cmd('redraw!')
            local rows = {}
            for row = 1, vim.o.lines - 1 do
                local cells = {}
                for col = 1, vim.o.columns do
                    cells[#cells + 1] = vim.fn.screenstring(row, col)
                end
                rows[#rows + 1] = table.concat(cells)
            end
            return table.concat(rows, '\n')
        end
        local report = {}
        local function finish()
            report.source_unchanged = vim.deep_equal(source, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
            vim.fn.writefile({ vim.json.encode(report) }, vim.env.MERMAID_SCREEN_REPORT)
            vim.cmd('qa!')
        end
        -- Wait on the actual screen rather than guessing Node conversion time.
        local attempts = 0
        local function capture_preview()
            attempts = attempts + 1
            local current = screen()
            if not current:find('┌───┴──┐') and attempts < 60 then
                vim.defer_fn(capture_preview, 100)
                return
            end
            report.preview = current
            markdown.disable()
            vim.defer_fn(function()
                report.disabled = screen()
                markdown.enable()
                vim.defer_fn(function()
                    report.reenabled = screen()
                    vim.cmd('startinsert')
                    vim.defer_fn(function()
                        report.insert = screen()
                        finish()
                    end, 200)
                end, 200)
            end, 200)
        end
        vim.defer_fn(capture_preview, 100)
    end,
})
