local M = {}
local config = require("just.config").config
local util = require("just.util")

local function open()
    local win = vim.api.nvim_get_current_win()
    vim.cmd(config.qf_height .. "copen")
    vim.api.nvim_set_current_win(win)
end

function M.start(label, cwd)
    vim.fn.setqflist({}, " ", {
        title = "Just: " .. label,
        items = { { text = "[Just] " .. label }, { text = "[Cwd] " .. cwd } },
    })
    local id = vim.fn.getqflist({ id = 0 }).id
    if config.open_qf_on_start then open() end
    if config.qf_auto_scroll then vim.cmd("cbottom") end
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

-- Without a known directory, reuse parsed non-file output immediately. Only
-- file diagnostics require recipe metadata and a directory-aware reparse.
function M.output(id, lines, dir, efm)
    if not dir then
        local parsed = vim.fn.getqflist({ lines = lines, efm = efm })
        for _, item in ipairs(parsed.items) do
            if item.bufnr ~= 0 then return false end
        end
        append(id, { items = parsed.items })
        return true
    end
    if dir == vim.fn.getcwd() then
        append(id, { lines = lines, efm = efm })
        return true
    end
    -- Seed the quickfix parser's directory stack without changing any window's cwd.
    table.insert(lines, 1, "JustDirectory " .. dir)
    local parsed = vim.fn.getqflist({ lines = lines, efm = "%DJustDirectory %f," .. efm })
    table.remove(parsed.items, 1)
    append(id, { items = parsed.items })
    return true
end

function M.finish(id, status, message)
    append(id, { items = { { text = "[Just] " .. message } } })
    if vim.fn.getqflist({ id = 0 }).id ~= id then return end
    if status == "Finished" and config.close_qf_on_success then vim.cmd("cclose") end
    if status ~= "Failed" then return end
    if config.open_qf_on_error and not config.open_qf_on_start then open() end
    if config.jump_to_error then
        for i, item in ipairs(vim.fn.getqflist()) do
            if item.valid == 1 and item.type ~= "I" then
                local ok, err = pcall(vim.cmd, i .. "cc")
                if not ok then util.warn(err) end
                break
            end
        end
    end
end

return M
