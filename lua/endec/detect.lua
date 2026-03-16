local base64 = require("endec.base64")
local url = require("endec.url")

local M = {}

--- Encoding definitions for detection.
--- Each entry defines patterns for line-level matching and character-level
--- token extraction, plus the decode function to verify candidates.
local enc_defs = {
    base64 = {
        title = "Base64",
        -- Full-line pattern: one or more base64 chars, optionally followed by 0-2 padding '='
        line_pattern = "^[A-Za-z0-9+/]+=?=?$",
        -- Single character pattern for extracting tokens from mixed-content lines
        char_pattern = "[A-Za-z0-9+/=]",
        decode = base64.decode,
    },
    base64url = {
        title = "Base64URL",
        -- URL-safe variant: '_' replaces '/', '-' replaces '+'
        line_pattern = "^[A-Za-z0-9_%-]+=?=?$",
        char_pattern = "[A-Za-z0-9_%-=]",
        decode = base64.decode_url_safe,
    },
    url = {
        title = "URL",
        -- URL encoding has no meaningful full-line pattern;
        -- detection relies on finding %XX sequences in a token.
        line_pattern = nil,
        char_pattern = "[^%s]",
        decode = url.decode,
    },
}

--- Check if a trimmed line matches the given full-line pattern.
---
--- @param line string
--- @param pattern string
--- @return boolean
local function matches_line_pattern(line, pattern)
    local trimmed = line:match("^%s*(.-)%s*$")
    if #trimmed == 0 then
        return false
    end
    return trimmed:match(pattern) ~= nil
end

--- Check if text contains at least one valid URL-encoded sequence (%XX).
---
--- @param text string
--- @return boolean
local function has_url_encoding(text)
    return text:match("%%[0-9A-Fa-f][0-9A-Fa-f]") ~= nil
end

--- Check if decoded text is mostly printable.
--- Filters out false-positive detections where normal words happen to be valid
--- base64 but decode to binary garbage. Performs basic UTF-8 sequence validation
--- so that isolated high bytes (e.g. 0x8E) are not counted as printable.
---
--- @param text string
--- @return boolean
local function is_mostly_printable(text)
    local total = #text
    if total == 0 then
        return false
    end

    local printable = 0
    local i = 1
    while i <= total do
        local byte = text:byte(i)

        if (byte >= 32 and byte <= 126) then
            -- Printable ASCII
            printable = printable + 1
            i = i + 1
        elseif byte == 9 or byte == 10 or byte == 13 then
            -- Common whitespace (tab, LF, CR)
            printable = printable + 1
            i = i + 1
        elseif byte >= 0xC2 and byte <= 0xF4 then
            -- Potential UTF-8 lead byte — validate the full sequence
            local seq_len
            if byte <= 0xDF then
                seq_len = 2
            elseif byte <= 0xEF then
                seq_len = 3
            elseif byte <= 0xF4 then
                seq_len = 4
            else
                seq_len = 1
            end

            local valid = i + seq_len - 1 <= total
            if valid then
                for j = 1, seq_len - 1 do
                    local cont = text:byte(i + j)
                    if cont < 0x80 or cont > 0xBF then
                        valid = false
                        break
                    end
                end
            end

            if valid then
                printable = printable + seq_len
                i = i + seq_len
            else
                -- Broken sequence: skip one byte
                i = i + 1
            end
        else
            -- Control character, overlong lead byte, or bare continuation byte
            i = i + 1
        end
    end

    return (printable / total) >= 0.8
end

--- Expand from a starting row in both directions to find contiguous lines
--- that all match the given pattern. Returns the block boundaries and content.
---
--- @param bufnr integer
--- @param row integer 1-indexed starting row
--- @param pattern string Lua pattern for line matching
--- @return integer, integer, string[] start_row (1-indexed), end_row (1-indexed), lines
local function expand_block(bufnr, row, pattern)
    local line_count = vim.api.nvim_buf_line_count(bufnr)
    local start_row = row
    local end_row = row

    -- Expand upward
    while start_row > 1 do
        local line = vim.api.nvim_buf_get_lines(bufnr, start_row - 2, start_row - 1, false)[1]
        if not matches_line_pattern(line, pattern) then
            break
        end
        start_row = start_row - 1
    end

    -- Expand downward
    while end_row < line_count do
        local line = vim.api.nvim_buf_get_lines(bufnr, end_row, end_row + 1, false)[1]
        if not matches_line_pattern(line, pattern) then
            break
        end
        end_row = end_row + 1
    end

    local lines = vim.api.nvim_buf_get_lines(bufnr, start_row - 1, end_row, false)
    return start_row, end_row, lines
end

--- Extract a contiguous token of matching characters around the cursor column.
---
--- @param line string
--- @param col integer 0-indexed cursor column
--- @param char_pattern string Lua pattern matching a single valid character
--- @return string token
local function extract_token(line, col)
    -- Convert to 1-indexed
    local pos = col + 1

    if pos > #line then
        return ""
    end

    -- Find the WORD boundaries (non-whitespace sequence) around cursor
    local start_col = pos
    while start_col > 1 do
        local c = line:sub(start_col - 1, start_col - 1)
        if c:match("%s") then
            break
        end
        start_col = start_col - 1
    end

    local end_col = pos
    while end_col < #line do
        local c = line:sub(end_col + 1, end_col + 1)
        if c:match("%s") then
            break
        end
        end_col = end_col + 1
    end

    local word = line:sub(start_col, end_col)

    -- Strip common surrounding delimiters (quotes, brackets, etc.)
    word = word:match("^[\"'`%[%(]*(.-)[\"%s'`%]%)]*$") or word

    return word
end

--- Try a single encoding against the cursor position.
--- First attempts full-line block detection, then falls back to token extraction.
---
--- @param bufnr integer
--- @param cursor_row integer 1-indexed
--- @param cursor_col integer 0-indexed
--- @param cursor_line string
--- @param enc_name string
--- @param min_length integer
--- @return table|nil
local function try_encoding(bufnr, cursor_row, cursor_col, cursor_line, enc_name, min_length)
    local def = enc_defs[enc_name]
    if def == nil then
        return nil
    end

    -- Strategy 1: Full-line match with multi-line block expansion
    -- Only applicable for encodings with a line_pattern (base64, base64url)
    if def.line_pattern ~= nil and matches_line_pattern(cursor_line, def.line_pattern) then
        local start_row, end_row, lines = expand_block(bufnr, cursor_row, def.line_pattern)
        local combined = string.gsub(table.concat(lines), "%s+", "")

        if #combined >= min_length then
            local decoded, err = def.decode(combined)
            if err == nil and #decoded > 0 and is_mostly_printable(decoded) then
                return {
                    encoding = enc_name,
                    title = def.title,
                    decoded = decoded,
                    start_row = start_row,
                    end_row = end_row,
                }
            end
        end
    end

    -- Strategy 2: Token extraction from cursor position
    local token = extract_token(cursor_line, cursor_col)
    if #token < min_length then
        return nil
    end

    -- For URL encoding, the token must contain at least one %XX sequence
    if enc_name == "url" then
        if not has_url_encoding(token) then
            return nil
        end
    end

    local decoded, err = def.decode(token)
    if err ~= nil or #decoded == 0 then
        return nil
    end

    -- For URL encoding, decoded result must differ from input (otherwise nothing was encoded)
    if enc_name == "url" and decoded == token then
        return nil
    end

    if not is_mostly_printable(decoded) then
        return nil
    end

    return {
        encoding = enc_name,
        title = def.title,
        decoded = decoded,
        start_row = cursor_row,
        end_row = cursor_row,
    }
end

--- Detect an encoded string at the cursor position.
--- Tries each encoding in order; the first successful decode wins.
---
--- @param bufnr integer
--- @param cursor_row integer 1-indexed row
--- @param cursor_col integer 0-indexed column
--- @param encoding_order string[] e.g., {"base64", "base64url", "url"}
--- @param min_length integer minimum encoded string length to consider
--- @return table|nil { encoding, title, decoded, start_row, end_row }
M.detect_at_cursor = function(bufnr, cursor_row, cursor_col, encoding_order, min_length)
    local cursor_line = vim.api.nvim_buf_get_lines(bufnr, cursor_row - 1, cursor_row, false)[1]
    if not cursor_line or #cursor_line == 0 then
        return nil
    end

    for _, enc_name in ipairs(encoding_order) do
        local result = try_encoding(bufnr, cursor_row, cursor_col, cursor_line, enc_name, min_length)
        if result ~= nil then
            return result
        end
    end

    return nil
end

-- Expose internals for testing
M._enc_defs = enc_defs
M._matches_line_pattern = matches_line_pattern
M._has_url_encoding = has_url_encoding
M._is_mostly_printable = is_mostly_printable
M._expand_block = expand_block
M._extract_token = extract_token

return M
