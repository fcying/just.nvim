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
    local list = vim.fn.getqflist({ id = 0, winid = 0, size = 0 })
    local follow = false
    if config.qf_auto_scroll and list.id == id and list.winid ~= 0 then
        local buf = vim.api.nvim_win_get_buf(list.winid)
        local line = vim.api.nvim_win_get_cursor(list.winid)[1]
        follow = line == vim.api.nvim_buf_line_count(buf)
    end
    update.id = id
    if update.lines then
        if list.id ~= id then
            list = vim.fn.getqflist({ id = id, size = 0 })
            if list.id ~= id then return end
        end
        local ok, result = pcall(vim.fn.setqflist, {}, "a", update)
        if not ok or result ~= 0 then
            -- A late format error (e.g. %D without a directory) can leave part
            -- of this batch in the list. Keep only earlier batches before replay.
            local saved = vim.fn.getqflist({ id = id, items = 0, idx = 0 })
            if #saved.items > list.size then
                for i = #saved.items, list.size + 1, -1 do saved.items[i] = nil end
                saved.idx = math.min(saved.idx, list.size)
                vim.fn.setqflist({}, "r", saved)
            end
            return tostring(result)
        end
    else
        vim.fn.setqflist({}, "a", update)
    end
    if follow then vim.cmd("cbottom") end
end

-- A real %f creates a buffer even in getqflist({ lines = ... }). Probe with
-- %o (a string field) instead. Context-dependent formats need the real parser.
local function needs_directory(lines, efm)
    if not efm:find("%f", 1, true) then return false end
    if efm:find("%%[or]") or efm:find("%%[+-]?[OPQ]") then return true end
    local probe = efm:gsub("%%[+-]?[DXCZ]", "%%G"):gsub("%%f", "%%o")
    local ok, parsed = pcall(vim.fn.getqflist, { lines = lines, efm = probe })
    -- A rejected probe does not imply that the original format is invalid.
    if not ok then return true end
    for _, item in ipairs(parsed.items) do
        if item.valid == 1 or (item.module and item.module ~= "") then return true end
    end
    return false
end

function M.output(id, lines, dir, efm, seed)
    local err
    if efm then
        if not dir and needs_directory(lines, efm) then return false end
        -- Keep multiline diagnostics and make's directory stack across reads.
        local format = efm
        if seed and dir and dir ~= vim.fn.getcwd() then
            table.insert(lines, 1, "[Workdir] " .. dir)
            format = "%D[Workdir] %f," .. efm
        end
        err = append(id, { lines = lines, efm = format })
        if not err then return true, efm end
    end

    -- Report the parser failure once, then bypass errorformat for this run only.
    local items = {}
    if err then
        table.insert(items, { text = "[Just] Cannot parse output with errorformat: " .. err })
    end
    for _, line in ipairs(lines) do table.insert(items, { text = line }) end
    append(id, { items = items })
    return true, nil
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
