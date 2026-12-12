if vim.g.loaded_render_markdown_mermaid then
    return
end
vim.g.loaded_render_markdown_mermaid = true

vim.api.nvim_create_user_command('MermaidPreviewInfo', function()
    local plugin = require('render_markdown_mermaid')
    vim.notify(plugin.format_info(plugin.info()), vim.log.levels.INFO, { title = 'Mermaid preview' })
end, { desc = 'Show Mermaid conversion and fallback status' })

vim.api.nvim_create_user_command('MermaidPreviewRetry', function()
    require('render_markdown_mermaid').retry()
end, { desc = 'Clear Mermaid cache and retry conversions' })
