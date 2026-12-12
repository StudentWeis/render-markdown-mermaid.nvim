local M = {}

function M.check()
    vim.health.start('render-markdown-mermaid.nvim')
    if vim.fn.has('nvim-0.11.5') == 1 then
        vim.health.ok('Neovim >= 0.11.5')
    else
        vim.health.error('Neovim >= 0.11.5 is required')
        return
    end
    local plugin = require('render_markdown_mermaid')
    local config = plugin.config()
    local bridge_ok = vim.fn.filereadable(config.bridge) == 1
    if bridge_ok then
        vim.health.ok('Prebuilt bridge found')
    else
        vim.health.error('Prebuilt bridge is missing', { 'Reinstall the complete plugin, including dist/' })
    end
    local node_ok = false
    if vim.fn.executable(config.node) ~= 1 then
        vim.health.error('Node executable not found: ' .. config.node)
    else
        local ok, result = pcall(function()
            return vim.system({ config.node, '--version' }, { text = true, timeout = 2000 }):wait()
        end)
        if not ok then
            vim.health.error('Failed to run Node executable: ' .. tostring(result))
        elseif result.code == 124 then
            vim.health.error('Node version check timed out after 2000 ms: ' .. config.node)
        elseif result.code ~= 0 then
            local detail = vim.trim(result.stderr or '')
            local reason = detail ~= '' and detail or ('exit code ' .. tostring(result.code))
            vim.health.error('Node executable failed (' .. reason .. '): ' .. config.node)
        else
            local version = vim.trim(result.stdout or '')
            local major = tonumber(version:match('^v(%d+)'))
            if major and major >= 22 then
                node_ok = true
                vim.health.ok('Node ' .. version)
            else
                vim.health.error(
                    ('Node >= 22 is required (found %s)'):format(version ~= '' and version or 'unknown version')
                )
            end
        end
    end
    if node_ok and bridge_ok then
        local ok, result = pcall(function()
            return vim.system(
                { config.node, config.bridge },
                { stdin = 'graph LR\nA-->B', text = true, timeout = 2000 }
            )
                :wait()
        end)
        local parsed_ok, payload = false, nil
        if ok and result.code == 0 then
            parsed_ok, payload = pcall(vim.json.decode, result.stdout or '')
        end
        if
            ok
            and result.code == 0
            and parsed_ok
            and type(payload) == 'table'
            and type(payload.lines) == 'table'
            and #payload.lines > 0
        then
            vim.health.ok('Prebuilt bridge smoke test passed')
        else
            local reason
            if not ok then
                reason = tostring(result)
            elseif result.code == 124 then
                reason = 'timed out after 2000 ms'
            elseif result.code ~= 0 then
                local stderr = vim.trim(result.stderr or '')
                reason = stderr ~= '' and stderr or ('exit code ' .. tostring(result.code))
            else
                reason = 'returned invalid JSON output'
            end
            vim.health.error('Prebuilt bridge smoke test failed: ' .. reason)
        end
    end
    local ok, api = pcall(require, 'render-markdown')
    if ok and type(api.render) == 'function' and type(api.get) == 'function' then
        vim.health.ok('render-markdown public render/get API found')
    else
        vim.health.error('render-markdown.nvim >= 8.14.0 is required')
    end
    if not plugin.is_setup() then
        vim.health.info(
            'setup() has not been called yet; ensure render-markdown custom_handlers.markdown calls require("render_markdown_mermaid").parse'
        )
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
