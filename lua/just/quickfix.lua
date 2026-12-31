local M = {}
local config = require("just.config").config
local util = require("just.util")

local function open(task_id)
    if vim.fn.getqflist({ winid = 0 }).winid ~= 0 then return end
    -- :copen leaves Visual and Select mode even if we restore the original window.
    if task_id and vim.api.nvim_get_mode().mode:find("^[vV\22sS\19]") then return end
    local win = vim.api.nvim_get_current_win()
    local ok, err = pcall(vim.cmd, config.qf_height .. "copen")
    if not ok then
        local message = "Cannot open quickfix: " .. err
        if task_id and err:find("E36:", 1, true) then
            -- Repeated automatic splits must not block a restart at a hit-enter prompt.
            vim.fn.setqflist({}, "a", { id = task_id, items = { { text = message } } })
        else
            util.warn(message)
        end
        return
    end
    vim.api.nvim_set_current_win(win)
end

function M.show(id)
    if not id then
        util.info("No Just output in this directory")
        return
    end
    local list = vim.fn.getqflist({ id = id, nr = 0 })
    if list.id ~= id or list.nr == 0 then
        util.warn("This task's output is no longer in quickfix history")
        return
    end
    if vim.fn.getqflist({ id = 0 }).id ~= id then
        vim.cmd("silent " .. list.nr .. "chistory")
    end
    open()
end

function M.start(label, cwd, origin)
    vim.fn.setqflist({}, " ", {
        -- Browsing an older run must not truncate newer lists on the next run.
        nr = "$",
        title = "Just: " .. label,
        items = { { text = "[Just] " .. label }, { text = "[Cwd] " .. cwd } },
    })
    local id = vim.fn.getqflist({ id = 0 }).id
    if origin then
        if config.open_qf_on_start then open(id) end
        if config.qf_auto_scroll then vim.cmd("cbottom") end
    end
    return id
end

local function append(id, update)
    local follow = false
    if config.qf_auto_scroll then
        local qf = vim.fn.getqflist({ id = 0, winid = 0 })
        if qf.id == id and qf.winid ~= 0 then
            local buf = vim.api.nvim_win_get_buf(qf.winid)
            local line = vim.api.nvim_win_get_cursor(qf.winid)[1]
            follow = line == vim.api.nvim_buf_line_count(buf)
        end
    end
    update.id = id
    vim.fn.setqflist({}, "a", update)
    if follow then vim.cmd("cbottom") end
end

-- A real %f creates a buffer even in getqflist({ lines = ... }). Probe with
-- %o (a string field) instead. Context-dependent formats need the real parser.
local function needs_directory(lines, efm)
    if not efm:find("%f", 1, true) then return false end
    if efm:find("%%[or]") or efm:find("%%[+-]?[OPQ]") then return true end
    local probe = efm:gsub("%%[+-]?[DXCZ]", "%%G"):gsub("%%f", "%%o")
    local parsed = vim.fn.getqflist({ lines = lines, efm = probe })
    for _, item in ipairs(parsed.items) do
        if item.valid == 1 or (item.module and item.module ~= "") then return true end
    end
    return false
end

function M.output(id, lines, dir, efm, seed)
    if not dir and needs_directory(lines, efm) then return false end
    -- Feed the real list, not a fresh parser per batch. This keeps multiline
    -- diagnostics and make's directory stack intact across reads.
    if seed and dir and dir ~= vim.fn.getcwd() then
        table.insert(lines, 1, "[Workdir] " .. dir)
        efm = "%D[Workdir] %f," .. efm
    end
    append(id, { lines = lines, efm = efm })
    return true
end

local function error_index()
    local fallback
    for i, item in ipairs(vim.fn.getqflist()) do
        if item.valid == 1 and item.bufnr > 0 then
            local kind = item.type:upper()
            if kind == "E" then return i end
            if not fallback and kind ~= "I" then fallback = i end
        end
    end
    return fallback
end

function M.finish(id, status, message, refresh, origin)
    append(id, { items = { { text = "[Just] " .. message } } })
    local list = vim.fn.getqflist({ id = 0, nr = 0, winid = 0 })
    if not origin or list.id ~= id or vim.api.nvim_get_current_tabpage() ~= origin.tab then return end
    if refresh and list.winid ~= 0 then
        -- Incremental rendering skips previous rows changed by %C and %Z.
        vim.api.nvim_win_call(list.winid, function()
            local view = vim.fn.winsaveview()
            vim.cmd("silent " .. list.nr .. "chistory")
            vim.fn.winrestview(view)
        end)
    end
    if status == "Finished" and config.close_qf_on_success and list.winid ~= 0
        and list.winid ~= vim.api.nvim_get_current_win() then
        vim.cmd("cclose")
    end
    if status ~= "Failed" then return end
    -- Never redirect an in-progress edit, selection or command to another file.
    local can_jump = config.jump_to_error and vim.api.nvim_get_mode().mode == "n"
        and vim.api.nvim_get_current_win() == origin.win and vim.api.nvim_get_current_buf() == origin.buf
        and vim.api.nvim_buf_get_name(0) == origin.path
    if config.open_qf_on_error and not config.open_qf_on_start then open(id) end
    if not can_jump then return end
    local index = error_index()
    if index then
        local ok, err = pcall(vim.cmd, index .. "cc")
        if not ok then util.warn(err) end
    end
end

return M
