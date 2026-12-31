local M = {}

local keyword_map = {
    FILEPATH = "%:p", FILENAME = "%:t", FILEDIR = "%:p:h", FILEEXT = "%:e",
    FILENOEXT = "%:t:r", RELPATH = "%", RELDIR = "%:h",
}

local function keyword(name)
    if keyword_map[name] then return vim.fn.expand(keyword_map[name]) end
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

local function argument_at(params, words, previous)
    local positionals, options = {}, {}
    for _, param in ipairs(params) do
        if param.long then options["--" .. param.long] = param end
        if param.short then options["-" .. param.short] = param end
        if not param.long and not param.short then table.insert(positionals, param) end
    end
    local index, pending = 1, nil
    local tail, tail_name
    for i = 2, #words do
        local word = words[i]
        local opt = options[word]
        local key, value = word:match("^(%-[^=]+)=(.*)$")
        local param
        if pending then
            param, value = pending, word
            pending = nil
        elseif word == "--" then
            if previous then return nil, false end
            options = {}
        elseif opt then
            if flag(opt) then
                param, value = opt, "Yes"
            else
                pending = opt
            end
        elseif options[key] then
            param = options[key]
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

function M.previous(params, args)
    local previous = {}
    local _, editable = argument_at(params, args, previous)
    if editable then return previous end
end

function M.complete(index, lead, line, pos)
    local prefix = line:sub(1, pos - #lead)
    local rest = prefix:match("%f[%a]Just!?%s+(.*)$")
    if not rest then
        rest = prefix:match("%f[%a]JustEdit%s+$")
        if not rest then return {} end
        rest = ""
    end
    -- Escaped spaces in fargs do not start a new positional argument.
    rest = rest:gsub("\\\\", "_"):gsub("\\%s", "_")
    local words = vim.split(rest, "%s+", { trimempty = true })
    local matches = {}
    if #words == 0 then
        for name in pairs(index) do
            if vim.startswith(name, lead) then table.insert(matches, name) end
        end
    else
        local item = index[words[1]]
        if not item then return matches end
        local param = argument_at(item.recipe.parameters, words)
        if not param then return matches end
        for _, value in ipairs(choices_for(pattern_for(param)) or {}) do
            if vim.startswith(value, lead) then table.insert(matches, value) end
        end
    end
    table.sort(matches)
    return matches
end

function M.collect(name, parameters, previous, done, action)
    local args, values = { name }, {}
    local function next_arg(index, retry, input)
        local param = parameters[index]
        if not param then
            done(args, values)
            return
        end
        local option
        if param.long then
            option = "--" .. param.long
        elseif param.short then
            option = "-" .. param.short
        end
        -- Omit optional arguments entirely so Just evaluates dynamic defaults.
        if action == "defaults" and (param.default ~= nil or param.kind == "star") then
            next_arg(index + 1)
            return
        end
        local prompt = ("Just: %s [%d/%d] %s"):format(name, index, #parameters, option or param.name)
        local remembered = previous[param.name]
        local pattern = pattern_for(param)
        if param.help then prompt = prompt .. " (" .. param.help .. ")" end
        if option and flag(param) then
            local flags = { "No", "Yes" }
            if remembered == "Yes" then flags = { "Yes", "No" } end
            vim.ui.select(flags, { prompt = prompt }, function(choice)
                if not choice then return end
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
                if #words == 0 and param.kind == "plus" and param.default == nil then
                    next_arg(index, "at least one value required")
                    return
                end
                values[param.name] = value
                vim.list_extend(args, words)
                next_arg(index + 1)
                return
            end
            if value == "" and type(param.default) == "table" then
                if option then
                    next_arg(index + 1)
                else
                    done(args, values)
                end
                return
            end
            if value == "" and param.default == nil then
                next_arg(index, "required")
                return
            end
            if (pattern == "[0-9]+" or pattern == "\\d+") and not value:match("^%d+$") then
                next_arg(index, "digits only")
                return
            end
            values[param.name] = value
            if option then table.insert(args, option) end
            table.insert(args, value)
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

        local expanded = keyword(param.name)
        if action ~= "edit" and not retry and expanded and expanded ~= "" then
            accept(expanded)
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
        local initial = remembered or ""
        if retry then
            prompt = prompt .. " [" .. retry .. "]"
        elseif type(param.default) == "string" then
            initial = remembered or param.default
        elseif param.default ~= nil then
            prompt = prompt .. " [empty: use Just defaults]"
        end
        vim.ui.input({ prompt = prompt .. ": ", default = initial }, accept)
    end
    next_arg(1)
end

return M
