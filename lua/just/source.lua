local M = {}

local function lines(path)
    local buf = vim.fn.bufnr(path)
    if buf >= 0 and vim.api.nvim_buf_is_loaded(buf) and vim.api.nvim_buf_get_name(buf) == path then
        return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    end
    local stat = vim.uv.fs_stat(path)
    if not stat or stat.type ~= "file" then return {} end
    local ok, result = pcall(vim.fn.readfile, path)
    return ok and result or {}
end

local function closing_quote(line, delimiter, pos)
    while true do
        local start, stop = line:find(delimiter, pos, true)
        if not start or delimiter:sub(1, 1) ~= '"' then return stop end
        local before = start - 1
        while before >= pos and line:sub(before, before) == "\\" do before = before - 1 end
        if (start - 1 - before) % 2 == 0 then return stop end
        pos = start + 1
    end
end

local function import_path(source, line)
    -- Accept a complete literal only, never a prefix of an expression.
    local _, start, quote = line:find([[^import%s*%??%s*(['"])]])
    if not start then return end
    local stop = closing_quote(line, quote, start + 1)
    if not stop or stop == start + 1 or line:find("^%s*[^%s#]", stop + 1) then return end
    local path = line:sub(start + 1, stop - 1)
    if quote == '"' and path:find("\\", 1, true) then
        local ok, decoded = pcall(vim.json.decode, line:sub(start, stop))
        if not ok or decoded:find("%z") then return end
        path = decoded
    end
    if not path:match("^/") and not path:match("^~/") and not path:match("^%a:[/\\]") then
        path = vim.fs.joinpath(vim.fs.dirname(source), path)
    end
    return vim.fs.normalize(path, { expand_env = false })
end

-- Ignore apparent directives and headers inside multiline strings or backticks.
local function open_string(line, delimiter)
    local pos = 1
    while true do
        if delimiter then
            local stop = closing_quote(line, delimiter, pos)
            if not stop then return delimiter end
            delimiter, pos = nil, stop + 1
        else
            local start, _, char = line:find([[(['"`#])]], pos)
            if not start or char == "#" then return end
            delimiter = line:match("^" .. char:rep(3), start) or char
            pos = start + #delimiter
        end
    end
end

local platforms = { android = true, dragonfly = true, freebsd = true, linux = true, macos = true,
    netbsd = true, openbsd = true, unix = true, windows = true }
local os_name = vim.uv.os_uname().sysname:lower()
local host = ({ darwin = "macos", windows_nt = "windows" })[os_name] or os_name
local family = "unix"
if host == "windows" then family = "windows" end

local function scan(path, name)
    local imports = {}
    local definition, delimiter, enabled
    for i, line in ipairs(lines(path)) do
        if delimiter then
            delimiter = open_string(line, delimiter)
        elseif line:find("^[^%s#]") then
            delimiter = open_string(line)
            if line:sub(1, 1) == "[" then
                for attr in line:gmatch("[%[,]%s*([a-z%-]+)%s*%f[,%]]") do
                    if platforms[attr] then enabled = enabled or attr == host or attr == family end
                end
            else
                if enabled ~= false then
                    local candidate = line:match("^@?%s*([^%s:]+)[%s:]")
                    if candidate == name and line:find(":") and not line:match("^[^:=]*:=") then
                        definition = i
                    elseif not definition and line:find("^import") then
                        imports[#imports + 1] = import_path(path, line)
                    end
                end
                enabled = nil
            end
        end
    end
    return definition, imports
end

-- Just's JSON identifies the owning module, not the file of an imported recipe.
-- Its analyzer visits imports last-first; later definitions win at equal depth.
function M.locate(item)
    local root = item.module.source
    if not root then return nil, "Just did not report a justfile path" end
    local stack = { { path = root, depth = 0 } }
    local seen = { [root] = true }
    local best
    while #stack > 0 do
        local file = table.remove(stack)
        if not best or file.depth <= best.depth then
            local line, imports = scan(file.path, item.recipe.name)
            if line then
                file.line = line
                best = file
            elseif not best or file.depth < best.depth then
                for _, path in ipairs(imports) do
                    if not seen[path] then
                        seen[path] = true
                        stack[#stack + 1] = { path = path, depth = file.depth + 1 }
                    end
                end
            end
        end
    end
    if best then return best.path, best.line end
    return nil, "No definition for " .. item.name .. " in " .. root .. " or its literal imports"
end

return M
