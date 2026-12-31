local M = {}

function M.status()
    local task = package.loaded["just.task"]
    if not task then return { running = false } end
    return task.status()
end

function M.setup(opts)
    require("just.config").setup(opts)
    require("just.util").setup()

    local task = require("just.task")
    vim.api.nvim_create_user_command("Just", task.run_task, {
        nargs = "*",
        bang = true,
        complete = task.complete,
        desc = "Run a just task",
    })
    vim.api.nvim_create_user_command("JustSelect", task.run_select_task, {
        nargs = 0,
        bang = true,
        desc = "Open task picker"
    })
    vim.api.nvim_create_user_command("JustEdit", task.edit_justfile, {
        nargs = 0,
        desc = "Edit the active justfile"
    })
    vim.api.nvim_create_user_command("JustHistory", task.run_history, {
        nargs = 0,
        desc = "Repeat a recent task in this directory"
    })
    vim.api.nvim_create_user_command("JustLast", task.run_last_task, {
        nargs = 0,
        bang = true,
        desc = "Repeat the last task in this directory"
    })
    vim.api.nvim_create_user_command("JustStop", task.stop_current_task, {
        nargs = 0,
        desc = "Stops current task"
    })
    vim.api.nvim_create_user_command("JustCreateTemplate", task.add_task_template, {
        nargs = 0,
        desc = "Creates template for just"
    })
end

return M
