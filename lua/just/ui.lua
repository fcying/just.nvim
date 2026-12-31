local M = {}
local util = require("just.util")
local config = require("just.config")

-- Killing a process does not retract a callback already queued on the main loop.
local function preview_requests(preview)
    local generation, job = 0, nil
    local function cancel()
        generation = generation + 1
        if job then
            job:kill(15)
            job = nil
        end
    end

    local function show(item, render)
        cancel()
        local request = generation
        job = preview(item, function(lines)
            if request == generation then
                job = nil
                render(lines)
            end
        end)
    end
    return show, cancel
end

local function telescope_preview(preview)
    local show, cancel = preview_requests(preview)
    local utils = require("telescope.previewers.utils")
    return require("telescope.previewers").new_buffer_previewer({
        teardown = cancel,
        define_preview = function(self, entry, status)
            local buf = self.state.bufnr
            show(entry.value, function(lines)
                if not vim.api.nvim_buf_is_valid(buf) or status.picker:get_selection() ~= entry then
                    return
                end
                vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
                utils.highlighter(buf, "just")
            end)
        end,
    })
end

local function telescope_picker(pickers, items, on_select, title, preview)
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")
    local opts = require("telescope.themes").get_dropdown({ prompt_title = title })
    pickers.new(opts, {
        finder = require("telescope.finders").new_table({
            results = items,
            entry_maker = function(item)
                return { value = item, display = item.label, ordinal = item.label }
            end,
        }),
        sorter = require("telescope.config").values.generic_sorter(),
        previewer = preview and telescope_preview(preview),
        attach_mappings = function(bufnr)
            -- The prompt is wiped on both confirmation and cancellation.
            local choice
            vim.api.nvim_create_autocmd("BufWipeout", {
                buffer = bufnr,
                once = true,
                callback = vim.schedule_wrap(function()
                    on_select(choice)
                end),
            })
            require("telescope.actions.set").select:replace(function()
                local entry = action_state.get_selected_entry()
                choice = entry and entry.value
                actions.close(bufnr)
            end)
            return true
        end,
    }):find()
end

local function snacks_preview(preview)
    local show, cancel = preview_requests(preview)
    local function render(ctx)
        ctx.preview:reset()
        show(ctx.item.item, function(lines)
            if ctx.picker.closed or not ctx.preview.win:valid() or ctx.picker:current() ~= ctx.item then
                return
            end
            ctx.preview:set_lines(lines)
            ctx.preview:highlight({ ft = "just" })
        end)
    end
    -- Snacks' select preset hides the preview window.
    return { layout = { preset = "default" }, preview = render }, cancel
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
    local cancel
    if preview and snacks and select == snacks.select then
        opts.snacks, cancel = snacks_preview(preview)
    end
    select(items, opts, function(choice)
        if cancel then
            cancel()
        end
        on_select(choice)
    end)
end

return M
