local detect = require("endec.detect")

describe("detect", function()
    describe("matches_line_pattern", function()
        local matches = detect._matches_line_pattern

        it("matches standard base64 lines", function()
            local pattern = detect._enc_defs.base64.line_pattern
            assert.is_true(matches("SGVsbG8gV29ybGQ=", pattern))
            assert.is_true(matches("Zm9vYmFy", pattern))
            assert.is_true(matches("Zg==", pattern))
            assert.is_true(matches("Zm8=", pattern))
            assert.is_true(matches("ABCD+/ef", pattern))
        end)

        it("matches base64 lines with surrounding whitespace", function()
            local pattern = detect._enc_defs.base64.line_pattern
            assert.is_true(matches("  SGVsbG8gV29ybGQ=  ", pattern))
            assert.is_true(matches("\tZm9vYmFy\t", pattern))
        end)

        it("rejects non-base64 lines", function()
            local pattern = detect._enc_defs.base64.line_pattern
            assert.is_false(matches("", pattern))
            assert.is_false(matches("   ", pattern))
            assert.is_false(matches("Hello World!", pattern))
            assert.is_false(matches("data: SGVsbG8=", pattern))
            assert.is_false(matches("foo@bar", pattern))
        end)

        it("matches base64url lines", function()
            local pattern = detect._enc_defs.base64url.line_pattern
            assert.is_true(matches("PD8_Pz8-Zm8", pattern))
            assert.is_true(matches("abc-def_ghi", pattern))
        end)

        it("rejects invalid base64url lines", function()
            local pattern = detect._enc_defs.base64url.line_pattern
            assert.is_false(matches("abc+def/ghi", pattern))
            assert.is_false(matches("", pattern))
        end)
    end)

    describe("has_url_encoding", function()
        local has = detect._has_url_encoding

        it("detects percent-encoded sequences", function()
            assert.is_true(has("hello%20world"))
            assert.is_true(has("%3Dbar"))
            assert.is_true(has("foo%2F%40"))
        end)

        it("rejects strings without encoding", function()
            assert.is_false(has("hello world"))
            assert.is_false(has("foobar"))
            assert.is_false(has("%GG")) -- invalid hex
            assert.is_false(has("100%"))
        end)
    end)

    describe("is_mostly_printable", function()
        local printable = detect._is_mostly_printable

        it("accepts printable ASCII text", function()
            assert.is_true(printable("Hello, World!"))
            assert.is_true(printable("line1\nline2\nline3"))
            assert.is_true(printable("tabs\there"))
        end)

        it("accepts UTF-8 text", function()
            assert.is_true(printable("Привет мир"))
            assert.is_true(printable("日本語テスト"))
        end)

        it("rejects mostly binary content", function()
            assert.is_false(printable("\0\1\2\3\4\5\6\7"))
            assert.is_false(printable(string.rep("\0", 10)))
        end)

        it("rejects empty string", function()
            assert.is_false(printable(""))
        end)

        it("accepts text with some control chars if mostly printable", function()
            -- 10 printable + 1 control = ~91% printable -> passes 80% threshold
            assert.is_true(printable("0123456789\1"))
        end)
    end)

    describe("extract_token", function()
        local extract = detect._extract_token

        it("extracts word under cursor", function()
            assert.equals("SGVsbG8=", extract("data: SGVsbG8=", 6))
        end)

        it("strips surrounding quotes", function()
            assert.equals("SGVsbG8=", extract('"SGVsbG8="', 1))
            assert.equals("SGVsbG8=", extract("'SGVsbG8='", 1))
        end)

        it("extracts from middle of token", function()
            assert.equals("SGVsbG8gV29ybGQ=", extract("SGVsbG8gV29ybGQ=", 5))
        end)

        it("returns empty for cursor beyond line", function()
            assert.equals("", extract("hello", 10))
        end)
    end)

    describe("expand_block", function()
        local expand = detect._expand_block

        before_each(function()
            -- Set up a test buffer
            vim.cmd("enew!")
        end)

        after_each(function()
            vim.cmd("bdelete!")
        end)

        it("expands a single-line block", function()
            vim.api.nvim_buf_set_lines(0, 0, -1, false, {
                "not base64",
                "SGVsbG8gV29ybGQ=",
                "also not base64",
            })

            local pattern = detect._enc_defs.base64.line_pattern
            local start_row, end_row, lines = expand(0, 2, pattern)

            assert.equals(2, start_row)
            assert.equals(2, end_row)
            assert.same({ "SGVsbG8gV29ybGQ=" }, lines)
        end)

        it("expands a multi-line block", function()
            vim.api.nvim_buf_set_lines(0, 0, -1, false, {
                "-- header --",
                "SGVsbG8g",
                "V29ybGQ=",
                "-- footer --",
            })

            local pattern = detect._enc_defs.base64.line_pattern
            local start_row, end_row, lines = expand(0, 2, pattern)

            assert.equals(2, start_row)
            assert.equals(3, end_row)
            assert.same({ "SGVsbG8g", "V29ybGQ=" }, lines)
        end)

        it("expands from middle of block", function()
            vim.api.nvim_buf_set_lines(0, 0, -1, false, {
                "AAAA",
                "BBBB",
                "CCCC",
            })

            local pattern = detect._enc_defs.base64.line_pattern
            local start_row, end_row, lines = expand(0, 2, pattern)

            assert.equals(1, start_row)
            assert.equals(3, end_row)
            assert.same({ "AAAA", "BBBB", "CCCC" }, lines)
        end)
    end)

    describe("detect_at_cursor", function()
        before_each(function()
            vim.cmd("enew!")
        end)

        after_each(function()
            vim.cmd("bdelete!")
        end)

        it("detects base64 on a full line", function()
            vim.api.nvim_buf_set_lines(0, 0, -1, false, { "SGVsbG8gV29ybGQ=" })

            local result = detect.detect_at_cursor(0, 1, 0, { "base64", "base64url", "url" }, 4)

            assert.is_not_nil(result)
            assert.equals("base64", result.encoding)
            assert.equals("Base64", result.title)
            assert.equals("Hello World", result.decoded)
            assert.equals(1, result.start_row)
            assert.equals(1, result.end_row)
        end)

        it("detects base64 in multi-line block", function()
            vim.api.nvim_buf_set_lines(0, 0, -1, false, {
                "-- header --",
                "SGVsbG8g",
                "V29ybGQ=",
                "-- footer --",
            })

            local result = detect.detect_at_cursor(0, 2, 0, { "base64" }, 4)

            assert.is_not_nil(result)
            assert.equals("Hello World", result.decoded)
            assert.equals(2, result.start_row)
            assert.equals(3, result.end_row)
        end)

        it("detects base64 token in mixed line", function()
            vim.api.nvim_buf_set_lines(0, 0, -1, false, { "data: SGVsbG8gV29ybGQ=" })

            -- Cursor on the base64 part (col 6, 0-indexed)
            local result = detect.detect_at_cursor(0, 1, 6, { "base64" }, 4)

            assert.is_not_nil(result)
            assert.equals("Hello World", result.decoded)
        end)

        it("detects base64url", function()
            vim.api.nvim_buf_set_lines(0, 0, -1, false, { "PD8_Pz8-Zm8" })

            local result = detect.detect_at_cursor(0, 1, 0, { "base64url" }, 4)

            assert.is_not_nil(result)
            assert.equals("base64url", result.encoding)
            assert.equals("<????>fo", result.decoded)
        end)

        it("detects URL encoding", function()
            vim.api.nvim_buf_set_lines(0, 0, -1, false, { "hello%20world%21" })

            local result = detect.detect_at_cursor(0, 1, 0, { "url" }, 4)

            assert.is_not_nil(result)
            assert.equals("url", result.encoding)
            assert.equals("hello world!", result.decoded)
        end)

        it("returns nil for non-encoded text", function()
            vim.api.nvim_buf_set_lines(0, 0, -1, false, { "just plain text here" })

            local result = detect.detect_at_cursor(0, 1, 0, { "base64", "base64url", "url" }, 4)

            assert.is_nil(result)
        end)

        it("returns nil for empty line", function()
            vim.api.nvim_buf_set_lines(0, 0, -1, false, { "" })

            local result = detect.detect_at_cursor(0, 1, 0, { "base64" }, 4)

            assert.is_nil(result)
        end)

        it("respects min_length", function()
            -- "Zg==" decodes to "f" (single char), but encoded string is only 4 chars
            vim.api.nvim_buf_set_lines(0, 0, -1, false, { "Zg==" })

            -- min_length = 8: should skip
            local result = detect.detect_at_cursor(0, 1, 0, { "base64" }, 8)
            assert.is_nil(result)

            -- min_length = 4: should detect
            result = detect.detect_at_cursor(0, 1, 0, { "base64" }, 4)
            assert.is_not_nil(result)
        end)

        it("respects encoding order (first match wins)", function()
            -- This string is valid as both base64 and base64url
            vim.api.nvim_buf_set_lines(0, 0, -1, false, { "SGVsbG8gV29ybGQ=" })

            -- base64 first
            local result = detect.detect_at_cursor(0, 1, 0, { "base64", "base64url" }, 4)
            assert.equals("base64", result.encoding)

            -- base64url first
            result = detect.detect_at_cursor(0, 1, 0, { "base64url", "base64" }, 4)
            assert.equals("base64url", result.encoding)
        end)

        it("skips URL encoding when decoded equals input", function()
            -- No percent-encoded sequences, so URL decode would return the same string
            vim.api.nvim_buf_set_lines(0, 0, -1, false, { "nothingencoded" })

            local result = detect.detect_at_cursor(0, 1, 0, { "url" }, 4)

            assert.is_nil(result)
        end)
    end)
end)
