local M = {}
local engine
local Renderer = require('render_markdown_mermaid.renderer')
local fences = require('render_markdown_mermaid.fences')
local root = vim.fs.normalize(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)) .. '/../..')
local defaults = {
    node = 'node',
    timeout = 2000,
    cache_size = 128,
    max_concurrent = 2,
}
local options

function M.setup(opts)
    if vim.fn.has('nvim-0.11.5') ~= 1 then
        error('render-markdown-mermaid requires Neovim >= 0.11.5')
    end
    opts = opts or {}
    for key in pairs(opts) do
        if defaults[key] == nil then
            error('Unknown render-markdown-mermaid option: ' .. tostring(key))
        end
    end
    local config = vim.tbl_extend('force', defaults, opts)
    if type(config.node) ~= 'string' or config.node == '' then
        error('node must be a non-empty executable name or path')
    end
    for _, key in ipairs({ 'timeout', 'cache_size', 'max_concurrent' }) do
        if type(config[key]) ~= 'number' or config[key] < 1 or config[key] % 1 ~= 0 then
            error(key .. ' must be a positive integer')
        end
    end
    if engine then
        engine:dispose()
    end
    config.bridge = root .. '/dist/render.mjs'
    options = config
    engine = Renderer.new(config)
    vim.api.nvim_create_user_command('MermaidPreviewInfo', function()
        vim.notify(vim.inspect(M.info()), vim.log.levels.INFO, { title = 'Mermaid preview' })
    end, { desc = 'Show Mermaid conversion and fallback status', force = true })
    vim.api.nvim_create_user_command('MermaidPreviewRetry', function()
        M.retry()
    end, { desc = 'Clear Mermaid cache and retry conversions', force = true })
end

function M.config()
    if not engine then
        M.setup()
    end
    return vim.deepcopy(options)
end

function M.parse(ctx)
    if not engine then
        M.setup()
    end
    local state = engine:begin(ctx.buf)
    local marks = {}
    local width = fences.width(ctx.buf)
    for _, fence in ipairs(fences.collect(ctx)) do
        state.report[#state.report + 1] = fence
        local result = engine:get(ctx.buf, fence.source)
        if result.status == 'ready' then
            local lines, fits = {}, true
            for _, line in ipairs(result.lines) do
                if vim.fn.strdisplaywidth(line) > width then
                    fits = false
                    break
                end
                lines[#lines + 1] = { { line, 'Normal' } }
            end
            if fits then
                marks[#marks + 1] = {
                    conceal = false,
                    start_row = fence.row,
                    start_col = 0,
                    opts = { virt_lines = lines, virt_lines_above = true },
                }
            end
        end
    end
    if ctx.last then
        engine:finish(ctx.buf)
    end
    return marks
end

function M.info(buf)
    if not engine then
        M.setup()
    end
    return engine:info(buf or vim.api.nvim_get_current_buf())
end

-- Global cache reset is explicit, so failed results never cause retry loops.
function M.retry()
    local buffers = engine and vim.tbl_keys(engine.buffers) or {}
    M.setup(options and {
        node = options.node,
        timeout = options.timeout,
        cache_size = options.cache_size,
        max_concurrent = options.max_concurrent,
    } or nil)
    for _, buf in ipairs(buffers) do
        if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf) then
            engine:refresh(buf, engine:state(buf))
        end
    end
end

return M
