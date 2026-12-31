local M = {}
local notify

local function popup(msg, level, title)
    notify(msg, level or vim.log.levels.INFO, { title = title or "Just" })
end
function M.info(msg) popup(msg, vim.log.levels.INFO, "Just") end

function M.warn(msg) popup(msg, vim.log.levels.WARN, "Just") end

function M.err(msg) popup(msg, vim.log.levels.ERROR, "Just") end

function M.try_require(module)
    local ok, lib = pcall(require, module)
    if ok then return lib end
end

function M.setup()
    local mod = M.try_require("notify")
    if mod then
        notify = mod
    else
        notify = vim.notify
    end
end

return M
