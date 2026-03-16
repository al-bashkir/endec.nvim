local detect = require("endec.detect")
local config = require("endec.config")
local utils = require("endec.utils")

local M = {}

local ns = vim.api.nvim_create_namespace("endec_hover")
local au_group = nil

--- Tracks the currently displayed hover extmark and its associated block range.
local state = {
    extmark_id = nil,
    bufnr = nil,
    start_row = nil, -- 1-indexed
    end_row = nil, -- 1-indexed
}

--- Define default highlight groups (with `default = true` so users can override).
local function setup_highlights()
    vim.api.nvim_set_hl(0, "EndecHoverHeader", { default = true, link = "NonText" })
    vim.api.nvim_set_hl(0, "EndecHoverText", { default = true, link = "Comment" })
end

--- Clear the active hover extmark and reset state.
local function clear()
    if state.extmark_id ~= nil and state.bufnr ~= nil then
        pcall(vim.api.nvim_buf_del_extmark, state.bufnr, ns, state.extmark_id)
    end

    state.extmark_id = nil
    state.bufnr = nil
    state.start_row = nil
    state.end_row = nil
end

--- Check if the cursor is still within the currently displayed block.
---
--- @param bufnr integer
--- @param cursor_row integer 1-indexed
--- @return boolean
local function is_within_active_block(bufnr, cursor_row)
    return state.bufnr == bufnr
        and state.start_row ~= nil
        and cursor_row >= state.start_row
        and cursor_row <= state.end_row
end

--- Check if a buffer should be skipped (non-normal buffer types).
---
--- @param bufnr integer
--- @return boolean
local function should_skip_buffer(bufnr)
    local buftype = vim.api.nvim_get_option_value("buftype", { buf = bufnr })
    return buftype ~= ""
end

--- Format decoded text into virt_lines array for extmark display.
---
--- @param title string encoding title (e.g. "Base64")
--- @param decoded string decoded text content
--- @param max_lines integer maximum content lines to show
--- @param max_width integer maximum line width before truncation
--- @return table[] virt_lines array of { {text, hl_group} } chunks
local function format_virt_lines(title, decoded, max_lines, max_width)
    local lines = utils.split_lines(decoded)
    local virt_lines = {}

    -- Header line: ── Decoded (Base64) ──────
    local header_text = "── Decoded (" .. title .. ") "
    local fill_len = max_width - vim.fn.strdisplaywidth(header_text)
    if fill_len > 0 then
        header_text = header_text .. string.rep("─", fill_len)
    end
    table.insert(virt_lines, { { header_text, config.hover.header_highlight } })

    -- Content lines (truncated to max_lines)
    local show_count = math.min(#lines, max_lines)
    for i = 1, show_count do
        local line = lines[i]
        if vim.fn.strdisplaywidth(line) > max_width then
            -- Byte-level truncation, not ideal for multi-byte but safe
            while vim.fn.strdisplaywidth(line) > max_width - 3 and #line > 0 do
                line = line:sub(1, #line - 1)
            end
            line = line .. "..."
        end
        table.insert(virt_lines, { { line, config.hover.highlight } })
    end

    -- Truncation indicator
    if #lines > max_lines then
        local remaining = #lines - max_lines
        local footer = "... (" .. remaining .. " more line" .. (remaining > 1 and "s" or "") .. ")"
        table.insert(virt_lines, { { footer, config.hover.header_highlight } })
    end

    return virt_lines
end

--- Detect and display decoded hover above the encoded block at cursor.
---
--- @param bufnr integer
--- @param cursor_row integer 1-indexed
--- @param cursor_col integer 0-indexed
local function show(bufnr, cursor_row, cursor_col)
    -- Don't re-detect if cursor is still within the active block
    if is_within_active_block(bufnr, cursor_row) then
        return
    end

    clear()

    if should_skip_buffer(bufnr) then
        return
    end

    local result = detect.detect_at_cursor(
        bufnr,
        cursor_row,
        cursor_col,
        config.hover.encodings,
        config.hover.min_length
    )

    if result == nil then
        return
    end

    -- Calculate display width (approximate text area)
    local win_width = vim.api.nvim_win_get_width(0)
    local virt_lines = format_virt_lines(result.title, result.decoded, config.hover.max_lines, win_width - 2)

    -- Place extmark at the block's first line with virt_lines_above
    local extmark_row = result.start_row - 1 -- convert to 0-indexed
    state.extmark_id = vim.api.nvim_buf_set_extmark(bufnr, ns, extmark_row, 0, {
        virt_lines = virt_lines,
        virt_lines_above = true,
    })
    state.bufnr = bufnr
    state.start_row = result.start_row
    state.end_row = result.end_row
end

--- CursorHold handler: detect and show hover.
local function on_cursor_hold()
    local bufnr = vim.api.nvim_get_current_buf()
    local cursor = vim.api.nvim_win_get_cursor(0)
    show(bufnr, cursor[1], cursor[2])
end

--- CursorMoved handler: clear hover if cursor left the active block.
local function on_cursor_moved()
    if state.extmark_id == nil then
        return
    end

    local bufnr = vim.api.nvim_get_current_buf()
    local cursor = vim.api.nvim_win_get_cursor(0)

    if not is_within_active_block(bufnr, cursor[1]) then
        clear()
    end
end

--- Enable hover functionality by registering autocommands.
M.enable = function()
    setup_highlights()

    au_group = vim.api.nvim_create_augroup("endec_hover", { clear = true })

    vim.api.nvim_create_autocmd("CursorHold", {
        group = au_group,
        callback = on_cursor_hold,
    })

    vim.api.nvim_create_autocmd("CursorMoved", {
        group = au_group,
        callback = on_cursor_moved,
    })

    vim.api.nvim_create_autocmd({ "InsertEnter", "BufLeave" }, {
        group = au_group,
        callback = function()
            clear()
        end,
    })

    vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
        group = au_group,
        callback = function()
            clear()
        end,
    })

    -- Re-create highlight groups on colorscheme change
    vim.api.nvim_create_autocmd("ColorScheme", {
        group = au_group,
        callback = setup_highlights,
    })
end

--- Disable hover functionality and clean up all resources.
M.disable = function()
    clear()
    if au_group ~= nil then
        vim.api.nvim_create_augroup("endec_hover", { clear = true })
        au_group = nil
    end
end

--- Toggle hover functionality on/off.
---
--- @return boolean new enabled state
M.toggle = function()
    if au_group ~= nil then
        M.disable()
        return false
    else
        M.enable()
        return true
    end
end

--- Check if hover is currently enabled.
---
--- @return boolean
M.is_enabled = function()
    return au_group ~= nil
end

-- Expose internals for testing
M._ns = ns
M._state = state
M._clear = clear
M._format_virt_lines = format_virt_lines

return M
