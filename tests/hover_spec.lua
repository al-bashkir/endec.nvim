local hover = require("endec.hover")
local config = require("endec.config")

describe("hover", function()
    before_each(function()
        vim.cmd("enew!")
        -- Ensure hover config is set up
        config.setup({})
    end)

    after_each(function()
        hover.disable()
        vim.cmd("bdelete!")
    end)

    describe("format_virt_lines", function()
        local fmt = hover._format_virt_lines

        it("formats single-line decoded text", function()
            local lines = fmt("Base64", "Hello World", 10, 80)

            -- First line is the header
            assert.equals(2, #lines) -- header + 1 content line
            assert.truthy(lines[1][1][1]:match("Base64"))
            assert.equals("Hello World", lines[2][1][1])
        end)

        it("formats multi-line decoded text", function()
            local lines = fmt("Base64", "line1\nline2\nline3", 10, 80)

            assert.equals(4, #lines) -- header + 3 content lines
            assert.equals("line1", lines[2][1][1])
            assert.equals("line2", lines[3][1][1])
            assert.equals("line3", lines[4][1][1])
        end)

        it("truncates to max_lines", function()
            local text = "a\nb\nc\nd\ne\nf"
            local lines = fmt("Base64", text, 3, 80)

            -- header + 3 content lines + 1 truncation indicator = 5
            assert.equals(5, #lines)
            assert.equals("a", lines[2][1][1])
            assert.equals("b", lines[3][1][1])
            assert.equals("c", lines[4][1][1])
            assert.truthy(lines[5][1][1]:match("3 more lines"))
        end)

        it("truncation indicator uses singular form for 1 line", function()
            local text = "a\nb\nc"
            local lines = fmt("Base64", text, 2, 80)

            assert.truthy(lines[4][1][1]:match("1 more line[^s]"))
        end)

        it("uses correct highlight groups", function()
            local lines = fmt("Base64", "test", 10, 80)

            assert.equals(config.hover.header_highlight, lines[1][1][2])
            assert.equals(config.hover.highlight, lines[2][1][2])
        end)

        it("fills header with separator chars", function()
            local lines = fmt("Base64", "test", 10, 80)
            local header = lines[1][1][1]

            -- Header should contain the title and separator dashes
            assert.truthy(header:match("Decoded %(Base64%)"))
            assert.truthy(header:match("─"))
        end)
    end)

    describe("enable/disable/toggle", function()
        it("starts disabled", function()
            assert.is_false(hover.is_enabled())
        end)

        it("can be enabled", function()
            hover.enable()
            assert.is_true(hover.is_enabled())
        end)

        it("can be disabled", function()
            hover.enable()
            hover.disable()
            assert.is_false(hover.is_enabled())
        end)

        it("toggle flips state", function()
            assert.is_false(hover.is_enabled())

            local result = hover.toggle()
            assert.is_true(result)
            assert.is_true(hover.is_enabled())

            result = hover.toggle()
            assert.is_false(result)
            assert.is_false(hover.is_enabled())
        end)
    end)

    describe("clear", function()
        it("clears state when no extmark exists", function()
            -- Should not error when clearing with no active state
            hover._clear()
            assert.is_nil(hover._state.extmark_id)
            assert.is_nil(hover._state.bufnr)
        end)
    end)
end)
