local M = {}

-- Just 1.60, src/arguments.rs. In particular -s is --show, -c is
-- --command, and --jobs, --yes and --summary have no short form.
local short = {
    E = "--dotenv-path", F = "--dotenv-filename", V = "--version",
    c = "--command", d = "--working-directory", e = "--edit", f = "--justfile",
    g = "--global-justfile", h = "--help", l = "--list", n = "--dry-run",
    q = "--quiet", s = "--show", u = "--unsorted", v = "--verbose",
}

local kinds = {
    ["--justfile"] = "justfile",
    ["--working-directory"] = "working_directory",
    ["--global-fallback-justfile"] = "global_fallback",
    ["--set"] = "set_key",
    ["--show"] = "show",
}

local function register(kind, names)
    for _, name in ipairs(names) do kinds["--" .. name] = kind end
end

register("flag", {
    "allow-missing", "check", "clear-shell-args", "complete-aliases", "default-list",
    "dry-run", "explain", "global-justfile", "highlight", "include-private",
    "list-submodules", "no-aliases", "no-cache", "no-deps", "no-dotenv", "no-highlight",
    "one", "quiet", "shell-command", "time", "timestamp", "unsorted", "unstable", "verbose", "yes",
})
register("value", {
    "alias-style", "ceiling", "chooser", "color", "command-color", "cygpath", "dotenv-command",
    "dotenv-filename", "dotenv-path", "dump-format", "evaluate-format",
    "group", "indentation", "jobs", "justfile-name", "list-heading", "list-prefix", "shell",
    "shell-arg", "tempdir", "timestamp-format",
})
register("query", {
    "changelog", "completions", "dump", "evaluate", "groups", "help", "list", "man",
    "summary", "usage", "variables", "version",
})
register("command", { "choose", "clean", "command", "edit", "fmt", "fmt-files", "init", "json" })

local names = {}
for name in pairs(kinds) do table.insert(names, name) end
table.sort(names)

-- Accept aliases without suggesting them in completion.
register("flag", { "no-dependencies" })
register("query", { "eval" })
register("command", { "format", "format-files", "initialize", "request" })

function M.options(lead)
    local matches = {}
    for _, name in ipairs(names) do
        if name:sub(1, #lead) == lead then table.insert(matches, name) end
    end
    return matches
end

-- Only these options can affect discovery or parsing of the source. Never
-- copy a slice of argv: even a single short option cluster may contain -c.
local sources = {
    ["--justfile"] = "-f",
    ["--working-directory"] = "-d",
    ["--global-justfile"] = "--global-justfile",
    ["--global-fallback-justfile"] = "--global-fallback-justfile",
    ["--justfile-name"] = "--justfile-name",
    ["--ceiling"] = "--ceiling",
    ["--unstable"] = "--unstable",
}

local function source(parsed, key, value)
    local args = parsed.sources or {}
    parsed.sources = args
    -- Keep a dash-leading path attached so it cannot become a command.
    if value and value:sub(1, 1) == "-" then
        table.insert(args, key .. "=" .. value)
    else
        table.insert(args, sources[key])
        if value then table.insert(args, value) end
    end
end

-- Return a canonical name, an attached value, and the next short flag's
-- offset if still inside a cluster such as -vnfpath.
local function option(word, offset)
    if word:sub(1, 2) == "--" then
        local key, value = word:match("^([^=]+)=(.*)$")
        return key or word, value
    end
    local key = short[word:sub(offset, offset)]
    if offset == #word then return key end
    if kinds[key] == "flag" then return key, nil, offset + 1 end
    local value = word:sub(offset + 1):gsub("^=", "", 1)
    return key, value
end

function M.parse(argv)
    local parsed = { dry_run = false }
    local i, offset = 1, 2
    while i <= #argv do
        local word = argv[i]
        if word == "--" then
            i = i + 1
            break
        end
        if word:sub(1, 1) ~= "-" or word == "-" then break end
        local key, value, next_offset = option(word, offset)
        if next_offset then
            offset = next_offset
        else
            offset = 2
            i = i + 1
        end
        local kind = kinds[key]
        if not kind or (kind == "flag" and value) then
            parsed.pending = "unknown"
            return parsed
        elseif kind == "command" or kind == "query" or kind == "show" then
            parsed.query = kind ~= "command"
            parsed.pending = "command"
            if kind == "show" and not value and not argv[i] then parsed.pending = "show" end
            return parsed
        elseif kind == "flag" then
            if key == "--dry-run" then parsed.dry_run = true end
        else
            if not value then
                value = argv[i]
                i = i + 1
            end
            if not value then
                parsed.pending = kind
                return parsed
            end
            if kind == "set_key" then
                if not argv[i] then
                    parsed.pending = "set_value"
                    return parsed
                end
                i = i + 1
            elseif kind == "justfile" or kind == "working_directory" or kind == "global_fallback" then
                parsed[kind] = value
            end
        end
        if sources[key] then source(parsed, key, value) end
    end

    -- Just's trailing arguments are positional: overrides, an optional
    -- search directory, then the recipe. Never parse recipe flags as ours.
    while argv[i] and argv[i]:find("=", 1, true) do i = i + 1 end
    local name = argv[i]
    if not name then return parsed end
    local dir, tail = name:match("^(.*/)(.*)$")
    if name == "." or name == ".." then dir, tail = name, "" end
    if dir then
        source(parsed, "--working-directory", dir)
        if tail == "" then
            i = i + 1
            name = argv[i]
        else
            name = tail
        end
    end
    if name then parsed.index, parsed.name = i, name end
    return parsed
end

return M
