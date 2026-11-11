local M = {}
local query

-- No Mermaid parser is needed: Markdown supplies the fence and its content.
function M.collect(ctx)
    -- Injected Markdown roots start inside an outer code block, not at buffer start.
    local row, col = ctx.root:range()
    if row ~= 0 or col ~= 0 then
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
            if language == 'mermaid' and #delimiters == 2 then
                local first, col = delimiters[1]:range()
                local last, last_col = delimiters[2]:range()
                if col == 0 and last_col == 0 then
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

function M.width(buf)
    local width = vim.o.columns
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
        if vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage() then
            local info = vim.fn.getwininfo(win)[1]
            width = math.min(width, vim.api.nvim_win_get_width(win) - info.textoff)
        end
    end
    return math.max(0, width)
end

return M
