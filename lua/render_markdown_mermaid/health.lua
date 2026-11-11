local M = {}

function M.check()
    vim.health.start('render-markdown-mermaid.nvim')
    if vim.fn.has('nvim-0.11.5') == 1 then
        vim.health.ok('Neovim >= 0.11.5')
    else
        vim.health.error('Neovim >= 0.11.5 is required')
        return
    end
    local config = require('render_markdown_mermaid').config()
    if vim.fn.filereadable(config.bridge) == 1 then
        vim.health.ok('Prebuilt bridge found')
    else
        vim.health.error('Prebuilt bridge is missing', { 'Reinstall the complete plugin, including dist/' })
    end
    if vim.fn.executable(config.node) ~= 1 then
        vim.health.error('Node executable not found: ' .. config.node)
    else
        local ok, result = pcall(function()
            return vim.system({ config.node, '--version' }, { text = true, timeout = 2000 }):wait()
        end)
        local major = ok and result.code == 0 and tonumber((result.stdout or ''):match('^v(%d+)'))
        if major and major >= 22 then
            vim.health.ok('Node ' .. vim.trim(result.stdout))
        else
            vim.health.error('Node >= 22 is required; executable failed, timed out, or is too old')
        end
    end
    local ok, api = pcall(require, 'render-markdown')
    if ok and type(api.render) == 'function' and type(api.get) == 'function' then
        vim.health.ok('render-markdown public render/get API found')
    else
        vim.health.error('render-markdown.nvim >= 8.14.0 is required')
    end
    local parser = pcall(vim.treesitter.query.parse, 'markdown', '(fenced_code_block) @fence')
    if parser then
        vim.health.ok('Markdown Tree-sitter parser found')
    else
        vim.health.error(
            'Markdown Tree-sitter parser is missing',
            { 'Install the markdown parser with your parser manager' }
        )
    end
end

return M
