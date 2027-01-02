local M = {}
local config = require("just.config").config

function M.args(args, invocation)
    if not config.global_justfile or (invocation and invocation.global_fallback) then return args end
    local path = vim.fn.fnamemodify(config.global_justfile, ":p")
    return vim.list_extend({ "--global-fallback-justfile", path }, args)
end

local function command(args, invocation)
    local cmd = M.args(args, invocation)
    table.insert(cmd, 1, "just")
    return cmd
end

-- Track only live asynchronous processes. Cancel scheduled callbacks as well
-- as subprocesses when Neovim exits.
local processes = {}

local function spawn(cmd, opts, callback)
    local process
    process = vim.system(cmd, opts, vim.schedule_wrap(function(result)
        if not processes[process] then return end
        processes[process] = nil
        callback(result)
    end))
    processes[process] = true
    return process
end

function M.shutdown()
    for process in pairs(processes) do
        processes[process] = nil
        if not process:is_closing() then process:kill(9) end
    end
end

local function decode(result)
    if result.code ~= 0 then return nil, vim.trim(result.stderr) end
    local ok, data = pcall(vim.json.decode, result.stdout, { luanil = { object = true } })
    if not ok then return nil, "Cannot read Just recipe metadata: " .. data end
    return data
end

-- Command-line completion is synchronous. A slow justfile must not trap Tab.
local completion_timeout_ms = 350
function M.read(cwd, callback, timeout, invocation)
    local cmd = command({}, invocation)
    if invocation and invocation.sources then vim.list_extend(cmd, invocation.sources) end
    vim.list_extend(cmd, { "--dump", "--dump-format", "json" })
    local opts = { cwd = cwd, text = true, timeout = timeout }
    if not callback then
        local result = vim.system(cmd, opts):wait(completion_timeout_ms)
        -- Neovim 0.10 may return nil if cleanup outlasts the second wait.
        if not result then return end
        return decode(result)
    end
    return spawn(cmd, opts, function(result)
        callback(decode(result))
    end)
end

function M.edit(cwd, callback)
    -- Just invokes VISUAL with an absolute filename before parsing the file.
    local echo = vim.fn.exepath("echo")
    if echo == "" then
        return M.read(cwd, function(data, err)
            if not data then return callback(nil, err) end
            callback(data.source, "Just did not report a justfile path")
        end)
    end
    local opts = { cwd = cwd, text = true, env = { VISUAL = echo } }
    return spawn(command({ "--edit" }), opts, function(result)
        if result.code ~= 0 then return callback(nil, vim.trim(result.stderr)) end
        callback((result.stdout:gsub("\n$", "")))
    end)
end

function M.preview(cwd, name, callback)
    local cmd = command({ "--show", name })
    return spawn(cmd, { cwd = cwd, text = true }, function(result)
        local output = result.stdout
        if result.code ~= 0 then output = result.stderr end
        callback(vim.split(output:gsub("\n$", ""), "\n", { plain = true }))
    end)
end

local function label(item)
    local text = item.name
    if item.aliases then
        table.sort(item.aliases)
        text = text .. " (" .. table.concat(item.aliases, ", ") .. ")"
    end
    local recipe = item.recipe
    for _, attr in ipairs(recipe.attributes) do
        if type(attr) == "table" and attr.group then
            text = text .. " [" .. attr.group .. "]"
        end
    end
    for _, param in ipairs(recipe.parameters) do
        local marker = ""
        if param.kind == "star" then marker = "*" end
        if param.kind == "plus" then marker = "+" end
        text = text .. " " .. marker .. param.name
        if type(param.default) == "string" then
            text = text .. "=" .. vim.inspect(param.default)
        end
    end
    if recipe.doc then text = text .. "  # " .. recipe.doc:gsub("\n", " ") end
    return text
end

local function collect(module, prefix, index, items)
    for name, recipe in pairs(module.recipes) do
        if not recipe.private then
            local item = { name = prefix .. name, recipe = recipe, module = module }
            index[item.name] = item
            if items then table.insert(items, item) end
        end
    end
    for name, child in pairs(module.modules or {}) do
        if not child.private and not vim.startswith(name, "_") then
            collect(child, prefix .. name .. "::", index, items)
        end
    end
    for name, alias in pairs(module.aliases or {}) do
        local target = index[prefix .. alias.target] or index[alias.target]
        if target and not vim.startswith(name, "_") and not vim.tbl_contains(alias.attributes, "private") then
            index[prefix .. name] = target
            if items then
                target.aliases = target.aliases or {}
                table.insert(target.aliases, prefix .. name)
            end
        end
    end
end

function M.index(data, items)
    local index = {}
    collect(data, "", index, items)
    if items then
        for _, item in ipairs(items) do item.label = label(item) end
    end
    return index
end

local function join(dir, path)
    if vim.startswith(path, "/") or path:match("^%a:[/\\]") then return path end
    return vim.fs.normalize(vim.fs.joinpath(dir, path))
end

local function base_dir(module, cwd, invocation)
    if not module.source then return cwd end
    -- An explicit -f runs beside the file even if it is also the fallback.
    if invocation and invocation.justfile then return vim.fs.dirname(module.source) end
    local global = config.global_justfile or vim.env.JUST_GLOBAL_FALLBACK_JUSTFILE
    if invocation and invocation.global_fallback then global = invocation.global_fallback end
    if global and join(cwd, vim.fs.normalize(global)) == module.source then
        -- Global fallback runs at the VCS root, not next to the global file.
        local markers = { ".git", ".hg", ".svn", ".bzr", "_darcs" }
        local root = vim.fs.find(markers, { upward = true, path = cwd, stop = vim.env.JUST_CEILING })[1]
        if root then return vim.fs.dirname(root) end
        return cwd
    end
    return vim.fs.dirname(module.source)
end

function M.directory(module, recipe, cwd, invocation)
    local settings = module.settings
    local no_cd = settings.no_cd
    local subdir
    if recipe then
        for _, attr in ipairs(recipe.attributes) do
            if attr == "no-cd" then no_cd = true end
            if type(attr) == "table" then
                subdir = attr["working-directory"] or subdir
            end
        end
    end
    if no_cd and not subdir then return cwd end
    local dir
    if invocation and invocation.working_directory then
        dir = join(cwd, invocation.working_directory)
    else
        dir = base_dir(module, cwd, invocation)
    end
    if settings.working_directory then dir = join(dir, settings.working_directory) end
    -- Do not evaluate arbitrary Just expressions in the editor.
    if type(subdir) == "string" then dir = join(dir, subdir) end
    return dir
end

function M.run_directory(data, invocation, cwd)
    local name = invocation.name
    local module = data
    name = name or module.first
    if not name then return M.directory(module, nil, cwd, invocation) end
    local path = vim.split(name, "::", { plain = true })
    for i = 1, #path - 1 do
        local child = module.modules[path[i]]
        if not child then return M.directory(module, nil, cwd, invocation) end
        module = child
    end
    local key = path[#path]
    local alias = module.aliases and module.aliases[key]
    if alias then key = alias.target end
    return M.directory(module, module.recipes[key], cwd, invocation)
end

return M
