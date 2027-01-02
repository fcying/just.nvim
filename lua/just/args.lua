local M = {}
local cli = require("just.cli")

local path_kinds = { file = "file", filename = "file", filepath = "file", path = "file", dir = "dir", directory = "dir" }

local keyword_map = {
    FILEPATH = "%:p", FILENAME = "%:t", FILEDIR = "%:p:h", FILEEXT = "%:e",
    FILENOEXT = "%:t:r", RELPATH = "%", RELDIR = "%:h",
}

local function keyword(name)
    if keyword_map[name] then
        if vim.bo.buftype ~= "" or vim.api.nvim_buf_get_name(0) == "" then return end
        return vim.fn.expand(keyword_map[name])
    end
    if name == "CWD" then return vim.fn.getcwd() end
    if name == "TIME" then return os.date("%H:%M:%S") end
    if name == "DATE" then return os.date("%d/%m/%Y") end
    if name == "USDATE" then return os.date("%m/%d/%Y") end
    if name == "USERNAME" then return os.getenv("USER") or "unknown" end
    if name == "OS" then return vim.loop.os_uname().sysname end
    if name == "PCNAME" then return vim.loop.os_uname().nodename end
end

local function pattern_for(param)
    if type(param.pattern) == "table" then return param.pattern[1] end
    return param.pattern
end

-- Leave general regular expressions to Just.
local function choices_for(pattern)
    if not pattern or not pattern:find("|", 1, true) then return end
    local choices = vim.split(pattern, "|", { plain = true })
    for _, value in ipairs(choices) do
        if not value:match("^[%w_%-]+$") then return end
    end
    return choices
end

local function flag(param)
    return param.flag or param.value ~= nil
end

local function variadic(param)
    return param.kind == "star" or param.kind == "plus"
end

-- Tokenize only variadic prompt input. No shell evaluation or expansion.
local function split_words(input)
    local words, token = {}, {}
    local quote, started
    local i = 1
    while i <= #input do
        local char = input:sub(i, i)
        if char == "\\" and quote ~= "'" then
            local following = input:sub(i + 1, i + 1)
            if following:match([=[[\%s"']]=]) then
                char = following
                i = i + 1
            end
            table.insert(token, char)
            started = true
        elseif quote then
            if char == quote then
                quote = nil
            else
                table.insert(token, char)
            end
        elseif char == "'" or char == '"' then
            quote = char
            started = true
        elseif char:match("%s") then
            if started then
                table.insert(words, table.concat(token))
                token, started = {}, false
            end
        else
            table.insert(token, char)
            started = true
        end
        i = i + 1
    end
    if quote then return nil, "unclosed quote" end
    if started then table.insert(words, table.concat(token)) end
    return words
end

local function quote_word(word)
    if word ~= "" and not word:find([=[[\%s"']]=]) then return word end
    return '"' .. word:gsub('([\\"])', '\\%1') .. '"'
end

local function argument_at(params, words, previous, recipe_index)
    local positionals, options = {}, {}
    for _, param in ipairs(params) do
        if param.long then options["--" .. param.long] = param end
        if param.short then options["-" .. param.short] = param end
        if not param.long and not param.short then table.insert(positionals, param) end
    end
    local index, pending = 1, nil
    local tail, tail_name
    for i = (recipe_index or 1) + 1, #words do
        local word = words[i]
        local opt = options[word]
        local key, value = word:match("^(%-[^=]+)=(.*)$")
        local param
        if pending then
            param, value = pending, word
            pending = nil
        elseif word == "--" and next(options) then
            options = {}
        elseif opt then
            if flag(opt) then
                param, value = opt, "Yes"
            else
                pending = opt
            end
        elseif options[key] then
            param = options[key]
        elseif next(options) and word:match("^%-.") then
            -- A short-option cluster cannot safely be edited as a positional value.
            return nil, false
        else
            param, value = positionals[index], word
            if not param then return nil, false end
            if not variadic(param) then index = index + 1 end
        end
        if previous and param and variadic(param) then
            tail = tail or {}
            tail_name = param.name
            table.insert(tail, quote_word(value))
        elseif previous and param then
            -- The form has one input per parameter; never collapse repeated options.
            if previous[param.name] ~= nil then return nil, false end
            previous[param.name] = value
        end
    end
    if tail then previous[tail_name] = table.concat(tail, " ") end
    return pending or positionals[index], pending == nil
end

function M.previous(params, args, recipe_index)
    local previous = {}
    local _, editable = argument_at(params, args, previous, recipe_index)
    if editable then return previous end
end

local function complete_path(lead, kind)
    local paths = vim.fn.getcompletion(lead:gsub("\\([ \t])", "%1"), kind)
    for i, path in ipairs(paths) do
        paths[i] = path:gsub("([ \t])", "\\%1")
    end
    return paths
end

function M.complete(get_index, lead, line, pos)
    local prefix = line:sub(1, pos - #lead)
    local rest = prefix:match("%f[%a]Just!?%s+(.*)$")
    if not rest then
        if not prefix:match("%f[%a]JustEdit%s+$") then return {} end
        rest = ""
    end
    -- Match fargs escaping while keeping explicit justfile paths intact.
    local words = vim.split(rest:gsub("\\\\", "\1"):gsub("\\%s", "\2"), "%s+", { trimempty = true })
    for i, word in ipairs(words) do
        words[i] = word:gsub("\1", "\\"):gsub("\2", " ")
    end
    local invocation = cli.parse(words)
    local pending = invocation.pending
    if pending == "justfile" or pending == "global_fallback" then return complete_path(lead, "file") end
    if pending == "working_directory" then return complete_path(lead, "dir") end
    if pending and pending ~= "show" then return {} end
    if not invocation.index and not pending and vim.startswith(lead, "-") then
        return cli.options(lead)
    end
    local index = get_index(invocation)
    local matches = {}
    if not invocation.index then
        for name in pairs(index) do
            if vim.startswith(name, lead) then table.insert(matches, name) end
        end
    else
        local item = index[invocation.name]
        if not item then return matches end
        local param = argument_at(item.recipe.parameters, words, nil, invocation.index)
        if not param then return matches end
        local choices = choices_for(pattern_for(param))
        local kind = path_kinds[param.name:lower()]
        if not choices and kind then return complete_path(lead, kind) end
        for _, value in ipairs(choices or {}) do
            if vim.startswith(value, lead) then table.insert(matches, value) end
        end
    end
    table.sort(matches)
    return matches
end

function M.collect(name, parameters, previous, done, action)
    local args, values = { name }, {}
    local expanded = {}
    local has_options, omit_positionals = false, false
    for _, param in ipairs(parameters) do
        if param.long or param.short then has_options = true end
        -- Resolve buffer-dependent keywords before an input window takes focus.
        if action ~= "edit" then expanded[param.name] = keyword(param.name) end
    end

    -- Keep dash-leading positionals behind the recipe's option terminator.
    -- Just treats "--" as a literal argument when a recipe has no options.
    local tail
    local function add_value(option, value)
        if option then
            table.insert(args, option)
            table.insert(args, value)
        else
            if has_options and not tail and value:match("^%-.") then tail = { "--" } end
            table.insert(tail or args, value)
        end
    end

    local function next_arg(index, retry, input)
        local param = parameters[index]
        if not param then
            if tail then vim.list_extend(args, tail) end
            done(args, values)
            return
        end
        local option
        if param.long then
            option = "--" .. param.long
        elseif param.short then
            option = "-" .. param.short
        end
        -- Omitting a computed positional default still allows later named options.
        local optional = param.default ~= nil or param.flag or (param.kind == "star" and (param.min or 0) == 0)
        if (omit_positionals and not option) or (action == "defaults" and optional) then
            next_arg(index + 1)
            return
        end
        local prompt = ("Just: %s [%d/%d] %s"):format(name, index, #parameters, option or param.name)
        local remembered = previous[param.name]
        -- A missing file keyword must not silently target a previous file.
        if keyword_map[param.name] and action ~= "edit" then remembered = nil end
        local pattern = pattern_for(param)
        if param.help then prompt = prompt .. " (" .. param.help .. ")" end
        if option and flag(param) then
            if not optional then prompt = prompt .. " [required, No cancels]" end
            local flags = { "No", "Yes" }
            if remembered == "Yes" then flags = { "Yes", "No" } end
            vim.ui.select(flags, { prompt = prompt }, function(choice)
                if not choice or (choice == "No" and not optional) then return end
                values[param.name] = choice
                if choice == "Yes" then table.insert(args, option) end
                next_arg(index + 1)
            end)
            return
        end

        local function accept(value)
            if value == nil then return end
            if variadic(param) then
                local words, err = split_words(value)
                if not words then
                    next_arg(index, err, value)
                    return
                end
                if #words == 0 and not optional then
                    next_arg(index, "at least one value required")
                    return
                end
                values[param.name] = value
                for _, word in ipairs(words) do add_value(option, word) end
                next_arg(index + 1)
                return
            end
            if value == "" and type(param.default) == "table" then
                if not option then omit_positionals = true end
                next_arg(index + 1)
                return
            end
            if value == "" and param.default == nil then
                next_arg(index, "required")
                return
            end
            if (pattern == "[0-9]+" or pattern == "\\d+") and not value:match("^%d+$") then
                next_arg(index, "digits only", value)
                return
            end
            values[param.name] = value
            add_value(option, value)
            next_arg(index + 1)
        end

        if variadic(param) then
            local marker = "*"
            if param.kind == "plus" then marker = "+" end
            prompt = prompt .. " (" .. marker .. ", space-separated)"
            if retry then prompt = prompt .. " [" .. retry .. "]" end
            vim.ui.input({ prompt = prompt .. ": ", default = input or remembered or "" }, accept)
            return
        end

        local value = expanded[param.name]
        if not retry and value and value ~= "" then
            accept(value)
            return
        end
        local choices = choices_for(pattern)
        if choices then
            local first = param.default
            if remembered and vim.tbl_contains(choices, remembered) then first = remembered end
            for i, choice in ipairs(choices) do
                if choice == first then
                    table.remove(choices, i)
                    table.insert(choices, 1, choice)
                    break
                end
            end
            vim.ui.select(choices, {
                prompt = prompt,
                format_item = function(choice)
                    if choice == param.default then return choice .. " (default)" end
                    if choice == remembered then return choice .. " (last)" end
                    return choice
                end,
            }, accept)
            return
        end
        local initial = input or remembered or ""
        if retry then
            prompt = prompt .. " [" .. retry .. "]"
        elseif type(param.default) == "string" then
            initial = remembered or param.default
        elseif param.default ~= nil then
            prompt = prompt .. " [empty: use Just defaults]"
        end
        vim.ui.input({
            prompt = prompt .. ": ", default = initial, completion = path_kinds[param.name:lower()],
        }, accept)
    end
    next_arg(1)
end

return M
