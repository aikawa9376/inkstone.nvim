-- Neovim 0.13's decor_virt_lines() may keep a marktree iterator alive while
-- conceal providers replace persistent extmarks. Prepare those providers before
-- installing our virtual lines, and withdraw the lines when conceal goes stale.
local M = {}
M.__index = M

function M.new(buf, refresh)
    return setmetatable({ buf = buf, refresh = refresh, marks = {}, ready = {} }, M)
end

function M:invalidate()
    self.ready = {}
    local changed = false
    for _, mark in ipairs(self.marks) do
        if mark:shown() then
            mark:hide(self.ns, self.buf)
            changed = true
        end
    end
    if changed and not self.preparing and not self.pending then
        self.pending = true
        vim.schedule(function()
            self.pending = false
            if not self.disposed then self.refresh() end
        end)
    end
end

function M:watch(parser)
    if not self.watching then
        self.watching = vim.api.nvim_buf_attach(self.buf, false, {
            on_lines = function()
                if self.disposed then return true end
                self:invalidate()
            end,
            on_reload = function()
                if self.disposed then return true end
                self:invalidate()
            end,
            on_detach = function() self.watching, self.marks, self.ready = nil, {}, {} end,
        })
    end
    if not parser or self.parser == parser then return end
    self.parser = parser
    local function invalidate()
        if not self.disposed and self.parser == parser then self:invalidate() end
    end
    -- Parsing can invalidate conceal without a buffer edit, including newly
    -- discovered injections. The callbacks follow future child trees as well.
    parser:register_cbs({ on_changedtree = invalidate,
        on_child_added = invalidate, on_child_removed = invalidate }, true)
end

function M:prepare(ns, visible)
    if vim.fn.has('nvim-0.13') == 0 then return end
    local marks, rows, ranges = {}, {}, {}
    local line_count = vim.api.nvim_buf_line_count(self.buf)
    for _, mark in ipairs(visible) do
        local description = mark:get()
        if description.opts.virt_lines and #description.opts.virt_lines > 0 then
            marks[#marks + 1] = mark
            local row = description.start_row
            -- Replacement output may anchor at the end-of-buffer sentinel.
            if row < line_count and not rows[row] then
                rows[row] = true
                ranges[#ranges + 1] = { row, row + 1 }
            end
        end
    end
    if #marks == 0 then self.marks = {}; return end
    self.ns = ns
    local highlighter = vim.treesitter.highlighter.active[self.buf]
    local ok, parser = pcall(vim.treesitter.get_parser, self.buf)
    self:watch(ok and parser or nil)
    if self.highlighter ~= highlighter then
        self:invalidate()
        self.highlighter = highlighter
    end
    local missing = false
    for row in pairs(rows) do if not self.ready[row] then missing = true; break end end
    if missing then
        self.preparing = true
        -- Remove all our existing virtual lines before any provider can mutate
        -- the tree. Keep unrelated highlights, inline padding and source text.
        self:invalidate()
        table.sort(ranges, function(a, b) return a[1] < b[1] end)
        if highlighter then highlighter.tree:parse(ranges) end
        for _, win in ipairs(require('inkstone.lib.env').buf.wins(self.buf)) do
            for _, range in ipairs(ranges) do
                local row = range[1]
                -- Prepare TS even on folded/revealed rows or at conceallevel=0,
                -- so opening a fold or changing an option cannot defer the
                -- first persistent conceal replacement until virtual-line draw.
                local conceal = vim.treesitter.highlighter._on_conceal
                if highlighter and type(conceal) == 'function' then conceal('conceal', win, self.buf, row) end
                vim.api.nvim_win_text_height(win, { start_row = row, end_row = row })
            end
        end
        for row in pairs(rows) do self.ready[row] = true end
        self.preparing = false
    end
    self.marks = marks
end

function M:dispose()
    self.disposed = true
    self.marks, self.ready = {}, {}
end

return M
