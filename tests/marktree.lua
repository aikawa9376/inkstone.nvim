return function(test, equal, buffer)
    if vim.fn.has('nvim-0.13') == 0 then return end

    test('virtual lines survive native conceal replacement and edits', function()
        local api = vim.api
        local lines = {}
        for i = 1, 600 do lines[i] = string.rep('a', 40) end
        local buf = buffer(lines)
        vim.wo.wrap, vim.wo.conceallevel, vim.wo.concealcursor = true, 2, 'nvic'
        local ns = api.nvim_create_namespace('inkstone-marktree-borders')
        local conceals = api.nvim_create_namespace('inkstone-marktree-conceals')
        local decorator = require('inkstone.lib.decorator').new(buf)
        local Extmark = require('inkstone.lib.extmark')
        local marks = {}
        for row = 0, #lines - 1 do
            marks[#marks + 1] = Extmark.new({ conceal = false, start_row = row, start_col = 0,
                opts = { virt_lines = { { { 'border', 'Normal' } } } } })
            for col = 0, 9 do
                api.nvim_buf_set_extmark(buf, conceals, row, col, { end_col = col + 1, conceal = '' })
            end
        end
        -- Model the native Tree-sitter provider's persistent mark replacement.
        -- On affected Neovim builds, doing this from decor_virt_lines() crashes
        -- the process: pcall cannot catch the invalidated C marktree iterator.
        local checked = {}
        api.nvim_set_decoration_provider(conceals, {
            _on_conceal_line = function(_, _, b, row)
                if b ~= buf or checked[row] then return end
                checked[row] = true
                api.nvim_buf_clear_namespace(buf, conceals, row, row + 1)
                for col = 0, 9 do
                    api.nvim_buf_set_extmark(buf, conceals, row, col, { end_col = col + 1, conceal = '' })
                end
            end,
        })
        decorator:set(marks)
        local function display()
            decorator:display(ns, function() return false end)
            for row = #lines - 2, 2, -2 do
                local height = api.nvim_win_text_height(0, { start_row = row, end_row = row })
                equal(height.fill, 1)
                equal(height.all, 2)
            end
            equal(#api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}), #lines)
        end
        display()
        equal(vim.tbl_count(checked), #lines)
        local ids = api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
        display()
        equal(api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}), ids)
        checked = {}
        api.nvim_buf_set_lines(buf, 10, 11, false, { lines[11] })
        equal(#api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}), 0)
        display()
        equal(api.nvim_buf_get_lines(buf, 0, -1, false), lines)
        api.nvim_set_decoration_provider(conceals, {})
        decorator:dispose()
        api.nvim_buf_delete(buf, { force = true })
    end)

    test('native Tree-sitter conceal is prepared before virtual rows and renewed after invalidation', function()
        local api = vim.api
        local lines = { 'BEFORE', '', '**bold** [link](https://example.org)', '',
            '**hidden** [link](https://example.org)', '', 'AFTER' }
        local buf = buffer(lines)
        local parser = vim.treesitter.get_parser(buf, 'markdown')
        local native = vim.treesitter.highlighter
        local highlighter = native.new(parser, { queries = {
            markdown_inline = '((emphasis_delimiter) @conceal (#set! conceal ""))',
        } })
        parser:parse(true)
        local ns = api.nvim_create_namespace('inkstone-marktree-native')
        local decorator = require('inkstone.lib.decorator').new(buf)
        local Extmark = require('inkstone.lib.extmark')
        local border = Extmark.new({ conceal = false, start_row = 2, start_col = 0,
            opts = { virt_lines = { { { 'border', 'Normal' } } } } })
        -- Also cover generated virtual output, including the EOB sentinel.
        decorator:set({ border,
            Extmark.new({ conceal = true, start_row = 3, start_col = 0,
                opts = { end_row = 3, conceal_lines = '' }, replace = { { { 'replacement', 'Normal' } } } }),
            Extmark.new({ conceal = true, start_row = 6, start_col = 0,
                opts = { end_row = 6, conceal_lines = '' }, replace = { { { 'last', 'Normal' } } } }),
        })
        vim.wo.conceallevel, vim.wo.wrap = 0, false
        vim.wo.foldmethod = 'manual'
        vim.cmd('5,6fold')
        local function display()
            decorator:display(ns, function() return false end)
            assert(border:shown())
            equal(#decorator.generated, 2)
            assert(decorator.generated[1]:shown() and decorator.generated[2]:shown())
            -- Warming must work despite conceallevel=0, nowrap and a closed fold.
            equal(highlighter._conceal_checked[2], true)
            equal(highlighter._conceal_checked[4], true)
        end
        display()
        parser:invalidate(true)
        assert(not border:shown())
        assert(not decorator.generated[1]:shown() and not decorator.generated[2]:shown())
        display()
        vim.wo.conceallevel, vim.wo.wrap = 2, true
        vim.cmd('normal! zE')
        decorator:display(ns, function() return false end)
        local height = api.nvim_win_text_height(0, { start_row = 2, end_row = 6 })
        equal(height.fill, 2) -- The EOB sentinel lies beyond end_row.
        equal(api.nvim_buf_get_lines(buf, 0, -1, false), lines)
        decorator:dispose()
        -- Disposed parser/buffer observers must leave subsequent edits alone.
        parser:invalidate(true)
        api.nvim_buf_set_lines(buf, 0, 1, false, { 'edited' })
        highlighter:destroy()
        api.nvim_buf_delete(buf, { force = true })
    end)
end
