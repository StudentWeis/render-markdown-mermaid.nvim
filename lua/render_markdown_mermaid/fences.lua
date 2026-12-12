local M = {}
local query

---@param ctx { buf: integer, root: TSNode }
---@return boolean
local function is_top_level_markdown(ctx)
    local row, col = ctx.root:range()
    if row == 0 and col == 0 then
        return true
    end
    local ok, parser = pcall(vim.treesitter.get_parser, ctx.buf)
    if not ok or not parser or parser:lang() == 'markdown' then
        return false
    end
    local target_r1, target_c1, target_r2, target_c2 = ctx.root:range()
    local matched = false
    local function walk(ltree, has_markdown_ancestor)
        local is_md = ltree:lang() == 'markdown'
        if is_md then
            for _, tree in ipairs(ltree:trees()) do
                local r1, c1, r2, c2 = tree:root():range()
                if r1 == target_r1 and c1 == target_c1 and r2 == target_r2 and c2 == target_c2 then
                    matched = not has_markdown_ancestor
                    return true
                end
            end
        end
        for _, child in pairs(ltree:children()) do
            if walk(child, has_markdown_ancestor or is_md) then
                return true
            end
        end
        return false
    end
    walk(parser, false)
    return matched
end

-- No Mermaid parser is needed: Markdown supplies the fence and its content.
---@param ctx { buf: integer, root: TSNode }
---@return { row: integer, source: string }[]
function M.collect(ctx)
    if not is_top_level_markdown(ctx) then
        return {}
    end
    query = query or vim.treesitter.query.parse('markdown', '(fenced_code_block) @fence')
    local result = {}
    for _, node in query:iter_captures(ctx.root, ctx.buf) do
        local parent = node:parent()
        if parent and parent:type() == 'section' then
            repeat
                parent = parent:parent()
            until not parent or parent:type() ~= 'section'
        end
        if parent and parent:type() == 'document' then
            local delimiters, language = {}, nil
            for child in node:iter_children() do
                if child:type() == 'fenced_code_block_delimiter' then
                    delimiters[#delimiters + 1] = child
                elseif child:type() == 'info_string' then
                    language = vim.treesitter.get_node_text(child, ctx.buf):match('^%S+')
                end
            end
            if language and language:lower() == 'mermaid' and #delimiters == 2 then
                local first, col = delimiters[1]:range()
                local last, last_col = delimiters[2]:range()
                local open_text = vim.treesitter.get_node_text(delimiters[1], ctx.buf)
                local close_text = vim.treesitter.get_node_text(delimiters[2], ctx.buf)
                if col == 0 and last_col == 0 and not open_text:find('^%s') and not close_text:find('^%s') then
                    local source = table.concat(vim.api.nvim_buf_get_lines(ctx.buf, first + 1, last, false), '\n')
                    if source:find('%S') then
                        result[#result + 1] = { row = first, source = source }
                    end
                end
            end
        end
    end
    return result
end

---@param buf integer
---@return integer
function M.width(buf)
    local width = vim.o.columns
    local tab = vim.api.nvim_get_current_tabpage()
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        if vim.api.nvim_win_get_tabpage(win) == tab and vim.api.nvim_win_get_config(win).relative == '' then
            local info = vim.fn.getwininfo(win)[1]
            if info then
                width = math.min(width, vim.api.nvim_win_get_width(win) - info.textoff)
            end
        end
    end
    return math.max(0, width)
end

---@param buf integer
---@return integer[][]
function M.visible_ranges(buf)
    local ranges = {}
    local tab = vim.api.nvim_get_current_tabpage()
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        if vim.api.nvim_win_get_tabpage(win) == tab and vim.api.nvim_win_get_config(win).relative == '' then
            local top = vim.fn.line('w0', win) - 1
            local bottom = vim.fn.line('w$', win) - 1
            if top >= 0 and bottom >= top then
                ranges[#ranges + 1] = { top, bottom }
            end
        end
    end
    return ranges
end

return M
