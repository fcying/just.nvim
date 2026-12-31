local M = {}
local util = require("just.util")
local config = require("just.config")

local function preview_requests(preview)
    local cache, pending = {}, nil
    local function cancel_unless(item)
        if pending and pending.item ~= item then
            -- Killing a process does not retract an already queued callback.
            local job = pending.job
            pending = nil
            if job then job:kill(15) end
        end
    end

    local function show(item, render)
        cancel_unless(item)
        if cache[item] then return render(cache[item]) end
        if pending then
            -- Telescope can request the same item again in a new buffer.
            pending.render = render
            return
        end
        local request = { item = item, render = render }
        pending = request
        request.job = preview(item, function(lines)
            if pending ~= request then return end
            pending = nil
            if request.render(lines) then cache[item] = lines end
        end)
    end

    local function close()
        cancel_unless(nil)
        cache = {}
    end
    return show, cancel_unless, close
end

local function selected(on_select, item, action)
    if item and action then return on_select(item, action) end
    return on_select(item)
end

local function telescope_preview(opts, preview)
    local show, cancel_unless, close = preview_requests(preview)
    local utils = require("telescope.previewers.utils")
    -- Filtering to no matches bypasses define_preview.
    opts.on_complete = {
        function(picker)
            local entry = picker:get_selection()
            cancel_unless(entry and entry.value)
        end,
    }
    return require("telescope.previewers").new_buffer_previewer({
        teardown = close,
        define_preview = function(self, entry, status)
            local buf = self.state.bufnr
            show(entry.value, function(lines)
                if not vim.api.nvim_buf_is_valid(buf) or status.picker:get_selection() ~= entry then
                    return
                end
                vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
                utils.highlighter(buf, "just")
                return true
            end)
        end,
    })
end

local function telescope_picker(pickers, items, on_select, title, preview)
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")
    local values = require("telescope.config").values
    local opts = require("telescope.themes").get_dropdown({ prompt_title = title })
    pickers.new(opts, {
        finder = require("telescope.finders").new_table({
            results = items,
            entry_maker = function(item)
                return { value = item, display = item.label, ordinal = item.label }
            end,
        }),
        sorter = values.generic_sorter(),
        previewer = preview ~= nil and telescope_preview(opts, preview),
        attach_mappings = function(bufnr, map)
            -- The prompt is wiped on both confirmation and cancellation.
            local choice, action
            vim.api.nvim_create_autocmd("BufWipeout", {
                buffer = bufnr,
                once = true,
                callback = vim.schedule_wrap(function()
                    selected(on_select, choice, action)
                end),
            })
            local function confirm(name)
                return function()
                    local entry = action_state.get_selected_entry()
                    choice, action = entry and entry.value, name
                    actions.close(bufnr)
                end
            end
            require("telescope.actions.set").select:replace(confirm())
            map({ "i", "n" }, "<C-e>", confirm("edit"), { nowait = true })
            if preview ~= nil then
                -- Telescope installs its longer register mappings *after* ours,
                -- so nowait alone would still leave Ctrl-r waiting for a suffix.
                for _, mappings in ipairs({ require("telescope.mappings").default_mappings, values.mappings }) do
                    for mode, keys in pairs(mappings) do
                        for lhs in pairs(keys) do
                            if lhs:lower():match("^<c%-r>.") then map(mode, lhs, false) end
                        end
                    end
                end
                map({ "i", "n" }, "<C-r>", confirm("defaults"), { nowait = true })
                map({ "i", "n" }, "<C-d>", confirm("dry_run"), { nowait = true })
            else
                map({ "i", "n" }, "<C-o>", confirm("output"), { nowait = true })
            end
            return true
        end,
    }):find()
end

local function snacks_preview(opts, preview)
    local show, cancel_unless, close = preview_requests(preview)
    -- Snacks' select preset hides the preview window.
    opts.layout = { preset = "default" }
    opts.on_change = function(_, item)
        cancel_unless(item and item.item)
    end
    opts.preview = function(ctx)
        ctx.preview:reset()
        show(ctx.item.item, function(lines)
            if ctx.picker.closed or not ctx.preview.win:valid() or ctx.picker:current() ~= ctx.item then
                return
            end
            ctx.preview:set_lines(lines)
            ctx.preview:highlight({ ft = "just" })
            return true
        end)
    end
    return close
end

local function snacks_picker(select, items, opts, on_select, preview)
    local action, close
    local function confirm(name)
        return function(picker)
            -- Let Snacks.select own both closing and the single choice callback.
            if picker.closed then return end
            action = name
            picker:action("confirm")
        end
    end
    local keys = { ["<C-e>"] = { "just_edit", mode = { "i", "n" } } }
    local actions = { just_edit = confirm("edit") }
    opts.snacks = {
        actions = actions,
        win = { input = { keys = keys }, list = { keys = keys } },
    }
    if preview ~= nil then
        -- Snacks.win maps shorter keys last with nowait, ahead of <C-r> chords.
        keys["<C-r>"] = { "just_defaults", mode = { "i", "n" } }
        actions.just_defaults = confirm("defaults")
        keys["<C-d>"] = { "just_dry_run", mode = { "i", "n" } }
        actions.just_dry_run = confirm("dry_run")
        close = snacks_preview(opts.snacks, preview)
    else
        keys["<C-o>"] = { "just_output", mode = { "i", "n" } }
        actions.just_output = confirm("output")
    end
    select(items, opts, function(choice)
        if close then close() end
        selected(on_select, choice, action)
    end)
end

local function label(item)
    return item.label
end

function M.pick_task(items, on_select, title, preview)
    title = title or "Just Tasks"

    local backend = config.config.picker
    if backend == "telescope" then
        local pickers = util.try_require("telescope.pickers")
        if pickers then
            return telescope_picker(pickers, items, on_select, title, preview)
        end
        util.warn("Telescope not available")
    end

    local select = vim.ui.select
    local snacks = package.loaded["snacks.picker"]
    if backend == "snacks" then
        snacks = util.try_require("snacks") and util.try_require("snacks.picker")
        if snacks then
            select = snacks.select
        else
            util.warn("Snacks picker not available")
        end
    end

    local opts = { prompt = title, format_item = label }
    if snacks and select == snacks.select then
        return snacks_picker(select, items, opts, on_select, preview)
    end
    select(items, opts, function(choice)
        on_select(choice)
    end)
end

return M
