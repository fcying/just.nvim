local fn, api = vim.fn, vim.api
local repo = fn.getcwd()
local plenary = assert(vim.env.PLENARY_PATH, "Set PLENARY_PATH to the absolute plenary.nvim directory")
vim.opt.runtimepath = { repo, plenary, vim.env.VIMRUNTIME }
vim.o.loadplugins, vim.o.more = false, false
for key in pairs(fn.environ()) do
    if key:match("^JUST_") then vim.env[key] = nil end
end
local just = require("just")
local tmp = assert(vim.uv.fs_mkdtemp(repo .. "/.just-tests-XXXXXX"))
local project, fallback = tmp .. "/project", tmp .. "/fallback"
local exits = {}

local function eq(expected, actual)
    assert(vim.deep_equal(expected, actual), "expected " .. vim.inspect(expected) .. ", got " .. vim.inspect(actual))
end

local function setup(limit)
    just.setup({
        global_justfile = tmp .. "/global.just",
        history_limit = limit,
        open_qf_on_start = false,
        post_run = function(code) table.insert(exits, code) end,
    })
end

local function run(command, ...)
    exits = {}
    vim.cmd(command)
    local expected = { ... }
    assert(vim.wait(5000, function() return #exits >= #expected and not just.status().running end), command)
    eq(expected, exits)
end

local function output(text)
    local lines = vim.tbl_map(function(item) return item.text end, fn.getqflist())
    assert(vim.tbl_contains(lines, text), vim.inspect(lines))
end

local function edit(name, file, line)
    vim.cmd("JustEdit " .. name)
    assert(vim.wait(3000, function()
        return api.nvim_buf_get_name(0) == project .. file and fn.line(".") == line
    end), "JustEdit " .. name)
end

local function start()
    vim.cmd("Just slow 10")
    local status = just.status()
    assert(status.running and status.elapsed >= 0)
    eq("slow", status.task)
    eq({ "10" }, status.args)
    assert(vim.wait(3000, function() return fn.filereadable(project .. "/ready") == 1 end), "slow startup")
    fn.delete(project .. "/ready")
end

local function test()
    vim.env.HOME, vim.env.XDG_CONFIG_HOME, vim.env.JUST_CEILING = tmp, tmp, tmp
    fn.mkdir(project .. "/sub", "p")
    fn.mkdir(fallback .. "/.git", "p")
    fn.writefile({ "global:", "    @echo fallback" }, tmp .. "/global.just")
    fn.writefile({
        "mod tools",
        "alias ok := greet",
        "greet := 'hello'",
        "greet who suffix='there' word=greet:",
        "    @echo '{{word}} {{who}} {{suffix}}'",
        "fail:",
        "    @echo 'src.c:7:3: broken' >&2",
        "    @exit 1",
        "slow seconds:",
        "    @touch ready; exec sleep {{seconds}}",
        "trace:",
        [[    @printf '\033[31msrc.c:9: error: first\033[0m\n'; sleep .08; printf '  detail: second\n'; sleep .08; printf '  end: third\n']],
        "[positional-arguments]",
        "words +args:",
        [[    @printf '[%s]\n' "$@"]],
        "preview:",
        "    @touch preview-ran",
        "warn_first:",
        "    @echo 'src.c:2:1: W: warning'; echo 'src.c:4:1: E: error'; exit 1",
        "import 'more tasks.just'",
    }, project .. "/justfile")
    fn.writefile({
        '[arg("mode", pattern="debug|release")]',
        "build path mode:",
        "    @echo '{{path}} {{mode}}'",
        "import 'sub/imported.just'",
    }, project .. "/tools.just")
    fn.writefile({ "import? 'not-present.just'", "import 'sub/imported.just'" }, project .. "/more tasks.just")
    fn.writefile({ "# Nested", "@nested:", "    echo nested" }, project .. "/sub/imported.just")
    fn.writefile({ "alternate:", "    @echo alternate" }, project .. "/other file.just")
    fn.writefile({ "sample" }, project .. "/sub/example.txt")
    fn.writefile({ "// start", "// warning", "", "// error" }, project .. "/src.c")
    api.nvim_set_current_dir(project .. "/sub")
    setup(10)
    eq({ "ok" }, fn.getcompletion("Just o", "cmdline"))
    eq({ "ok" }, fn.getcompletion("JustEdit o", "cmdline"))
    local args = require("just.args")
    local params = { { name = "label" }, { name = "tag", long = "tag" } }
    eq({ label = "two words", tag = "dev" }, args.previous(params, { "build", "two words", "--tag=dev" }))
    eq(nil, args.previous(params, { "build", "one", "deploy" }))
    eq(nil, args.previous(params, { "build", "one", "--tag", "dev", "--tag", "prod" }))
    eq({ label = "--tag" }, args.previous(params, { "build", "--", "--tag" }))
    eq({ label = "--" }, args.previous({ params[1] }, { "build", "--" }))
    eq(nil, args.previous(params, { "build", "-xy" }))
    eq({ "debug", "release" }, fn.getcompletion([[Just tools::build two\ words ]], "cmdline"))
    eq({ "release" }, fn.getcompletion([[Just --dry-run --no-deps tools::build two\ words re]], "cmdline"))
    eq({ "release" }, fn.getcompletion("Just --set greet hi tools::build x re", "cmdline"))
    eq({ "release" }, fn.getcompletion("Just greet=hi tools::build x re", "cmdline"))
    eq({ "example.txt" }, fn.getcompletion("Just tools::build ex", "cmdline"))
    eq({ "alternate" }, fn.getcompletion([[Just -f ../other\ file.just alt]], "cmdline"))
    eq({ "--dry-run" }, fn.getcompletion("Just --dry", "cmdline"))
    eq({ "nested" }, fn.getcompletion("Just --show nest", "cmdline"))

    -- Native inputlist and input: select greet, enter a name, accept literal and computed defaults.
    fn.feedkeys("2\rAda Lovelace\r\r\r", "nt")
    run("JustSelect", 0)
    output("hello Ada Lovelace there")
    run("Just fail", 1)
    local item = assert(vim.tbl_filter(function(q) return q.valid == 1 end, fn.getqflist())[1])
    eq({ project .. "/src.c", 7, 3 }, { api.nvim_buf_get_name(item.bufnr), item.lnum, item.col })
    eq(-1, fn.bufnr(project .. "/sub/src.c"))
    local failed_id = fn.getqflist({ id = 0 }).id
    fn.setqflist({ { text = "unrelated" } }, " ")
    local unrelated_id = fn.getqflist({ id = 0 }).id
    vim.cmd("JustOutput")
    eq(failed_id, fn.getqflist({ id = 0 }).id)
    eq({ 1 }, exits)
    local qf_win = fn.getqflist({ winid = 0 }).winid
    api.nvim_win_set_height(qf_win, 4)
    api.nvim_win_set_cursor(qf_win, { 1, 0 })
    vim.cmd("JustOutput")
    eq(4, api.nvim_win_get_height(qf_win))
    eq(1, api.nvim_win_get_cursor(qf_win)[1])
    vim.cmd("cclose")
    run("JustLast", 1)
    local newer = fn.getqflist({ id = unrelated_id, items = 0 })
    eq("unrelated", newer.items[1].text)
    eq(failed_id, fn.getqflist({ id = failed_id }).id)
    -- Repeated failure must not push the original selection down to position three.
    fn.feedkeys("2\r", "nt")
    run("JustHistory", 0)
    output("hello Ada Lovelace there")
    run("JustLast", 0)
    output("hello Ada Lovelace there")

    local original_efm = vim.o.errorformat
    -- A malformed compiler format must not prevent job completion or consume later output.
    vim.o.errorformat = "%f:%f:%m"
    run("Just trace", 0)
    output("src.c:9: error: first")
    output("  detail: second")
    output("  end: third")
    local warnings = vim.tbl_filter(function(item)
        return item.text:find("Cannot parse output with errorformat", 1, true) ~= nil
    end, fn.getqflist())
    eq(1, #warnings)
    run("Just fail", 1)
    output("src.c:7:3: broken")
    -- A directory marker with no %f fails after the first row has been parsed.
    local quickfix = require("just.quickfix")
    local list = fn.getqflist({ id = 0, size = 0 })
    local lines = { "before", "enter", "after" }
    local appended, format = quickfix.output(list.id, lines, fn.getcwd(), "%Denter,%m", false)
    eq(true, appended)
    eq(nil, format)
    local rows = fn.getqflist()
    eq(list.size + 4, #rows)
    eq("before", rows[list.size + 2].text)
    eq("enter", rows[list.size + 3].text)
    eq("after", rows[list.size + 4].text)
    output("src.c:7:3: broken")
    vim.o.errorformat = "%E%f:%l: error: %m,%C  detail: %m,%Z  end: %m"
    vim.cmd("copen | wincmd p")
    run("Just trace", 0)
    vim.o.errorformat = original_efm
    local qf_buf = fn.getqflist({ qfbufnr = 0 }).qfbufnr
    local rendered = table.concat(api.nvim_buf_get_lines(qf_buf, 0, -1, false), " ")
    assert(rendered:find("third", 1, true), rendered)
    vim.cmd("cclose")
    local report = assert(vim.tbl_filter(function(q) return q.valid == 1 end, fn.getqflist())[1])
    eq({ project .. "/src.c", 9, "first\nsecond\nthird" },
        { api.nvim_buf_get_name(report.bufnr), report.lnum, report.text })
    eq(-1, fn.bufnr(project .. "/sub/src.c"))

    -- Use Just's own parameter metadata, including non-positional options.
    fn.writefile({
        "variable := 'computed'",
        "[arg('tag', long)]",
        "labels +tag:",
        "    @echo labels={{tag}}",
        "[arg('target', long)]",
        "mixed first=variable second='plain' target:",
        "    @echo {{first}}-{{second}}-{{target}}",
        "[arg('confirm', long, value='yes')]",
        "guard confirm:",
        "    @echo {{confirm}}",
        "[arg('mode', long)]",
        "dash label mode='debug':",
        "    @echo {{label}}-{{mode}}",
    }, project .. "/options.just")
    local recipes = assert(require("just.justfile").read(fn.getcwd(), nil, nil, { sources = { "-f", "../options.just" } })).recipes
    local function form(name, keys, previous, action)
        local result
        fn.feedkeys(keys, "nt")
        args.collect(name, recipes[name].parameters, previous or {}, function(argv) result = argv end, action)
        return result
    end
    local tags = { "labels", "--tag", "one", "--tag", "two words" }
    eq(tags, form("labels", [[one "two words"]] .. "\r"))
    eq(tags, form("labels", "\r", args.previous(recipes.labels.parameters, tags), "edit"))
    eq({ "mixed", "--target", "host" }, form("mixed", "\rhost\r"))
    eq(nil, form("guard", "1\r"))
    eq({ "guard", "--confirm" }, form("guard", "2\r"))
    eq({ "dash", "--mode", "debug", "--", "--mode" }, form("dash", "--mode\r\r"))

    local params = { { name = "args", kind = "plus" } }
    local words = { "words", "two words", "quoted'word", "", [[a\b]], 'a"b' }
    local previous = args.previous(params, words)
    local collected
    fn.feedkeys("\r", "nt")
    args.collect("words", params, previous, function(argv) collected = argv end, "edit")
    eq(words, collected)
    fn.feedkeys("\r" .. [[one "two words" 'three words' four\ five ""]] .. "\r", "nt")
    args.collect("words", params, {}, function(argv) collected = argv end)
    eq({ "words", "one", "two words", "three words", "four five", "" }, collected)
    params[1].kind = "star"
    fn.feedkeys("\r", "nt")
    args.collect("words", params, {}, function(argv) collected = argv end)
    eq({ "words" }, collected)
    -- Correct just the mistyped suffix, retaining the valid digits on retry.
    fn.feedkeys("12x\r" .. api.nvim_replace_termcodes("<BS>3<CR>", true, false, true), "nt")
    args.collect("count", { { name = "jobs", pattern = "[0-9]+" } }, {}, function(argv) collected = argv end)
    eq({ "count", "123" }, collected)
    params[1].pattern = "debug|release"
    local function variadic_index() return { words = { recipe = { parameters = params } } } end
    eq({ "release" }, args.complete(variadic_index, "r", "Just words debug r", #"Just words debug r"))

    vim.cmd("enew")
    local qf_config = require("just.config").config
    qf_config.jump_to_error = true
    vim.o.errorformat = "%f:%l:%c: %t: %m"
    run("Just warn_first", 1)
    eq(project .. "/src.c", api.nvim_buf_get_name(0))
    eq(4, fn.line("."))
    qf_config.open_qf_on_error = true
    vim.cmd("normal! gg0v2l")
    run("Just warn_first", 1)
    eq("v", fn.mode())
    eq(3, fn.col("."))
    eq(0, fn.getqflist({ winid = 0 }).winid)
    vim.cmd("normal! \27")
    vim.cmd("JustOutput")
    assert(fn.getqflist({ winid = 0 }).winid ~= 0, "missing failed task output")
    vim.cmd("cclose")
    qf_config.open_qf_on_error = false
    qf_config.jump_to_error = false
    vim.o.errorformat = original_efm
    vim.cmd("enew")
    local file_param = { { name = "FILEPATH" } }
    local old_file = { FILEPATH = "previous.c" }
    fn.feedkeys("new.c\r", "nt")
    args.collect("run", file_param, old_file, function(argv) collected = argv end)
    eq({ "run", "new.c" }, collected)
    fn.feedkeys("\r", "nt")
    args.collect("run", file_param, old_file, function(argv) collected = argv end, "edit")
    eq({ "run", "previous.c" }, collected)

    edit("greet", "/justfile", 4)
    edit("tools::build", "/tools.just", 2)
    edit("ok", "/justfile", 4)
    api.nvim_buf_set_lines(0, 0, 0, false, { "# unsaved change" })
    edit("greet", "/justfile", 5)
    eq(true, vim.bo.modified)
    eq("# unsaved change", api.nvim_buf_get_lines(0, 0, 1, false)[1])
    vim.cmd("silent edit!")
    edit("nested", "/sub/imported.just", 2)
    edit("tools::nested", "/sub/imported.just", 2)
    run("Just --set greet hello ok again", 0)
    run("Just --dry-run preview", 0)
    eq(0, fn.filereadable(project .. "/preview-ran"))
    run("Just --list", 0)
    run("Just -s greet", 0)
    run("Just --summary", 0)
    run("JustLast", 0)
    output("hello again there")
    vim.cmd("Just --no-deps greet=hello slow 10")
    eq("slow", just.status().task)
    eq({ "10" }, just.status().args)
    run("JustStop!", 130)
    fn.delete(project .. "/ready")
    start()
    run("JustStop", 130)
    start()
    run([[Just! ok new\ name]], 130, 0)
    output("hello new name there")

    start()
    local hooks = require("just.config").config
    local post_run = hooks.post_run
    hooks.post_run = function(code)
        post_run(code)
        if code == 130 then error("interrupted hook") end
    end
    run("Just! ok recovered", 130, 0)
    hooks.post_run = post_run
    output("hello recovered there")

    start()
    exits = {}
    local cfg = require("just.config").config
    cfg.open_qf_on_start = true
    cfg.jump_to_error = true
    vim.cmd("Just! fail")
    vim.cmd("tabnew")
    local other = api.nvim_get_current_buf()
    assert(vim.wait(3000, function() return #exits == 2 end))
    eq({ 130, 1 }, exits)
    eq(other, api.nvim_get_current_buf())
    eq(0, fn.getqflist({ winid = 0 }).winid)
    vim.cmd("tabclose")
    cfg.open_qf_on_start = false
    cfg.jump_to_error = false

    -- A newer command supersedes an in-flight edit even in the same window.
    vim.cmd("JustEdit tools::build")
    run("Just ok fresh", 0)
    eq(project .. "/sub/imported.just", api.nvim_buf_get_name(0))
    vim.cmd("JustEdit tools::build")
    vim.cmd("split")
    local same_buffer = api.nvim_get_current_buf()
    assert(not vim.wait(120, function() return api.nvim_get_current_buf() ~= same_buffer end, 10))
    vim.cmd("close")
    vim.cmd("JustEdit tools::build")
    api.nvim_set_current_dir(fallback)
    eq({ "global" }, fn.getcompletion("Just g", "cmdline"))
    local override = [[Just --global-fallback-justfile ../project/other\ file.just ]]
    eq({ "alternate" }, fn.getcompletion(override .. "alt", "cmdline"))
    run(override .. "alternate", 0)
    output("alternate")
    run("JustLast", 0)
    output("alternate")
    run("Just global", 0)
    output("fallback")
    eq(project .. "/sub/imported.just", api.nvim_buf_get_name(0))

    fn.writefile({ "diagnose:", "    @echo 'source.c:1:1: bad'; exit 1" }, tmp .. "/global.just")
    fn.writefile({ "// explicit" }, tmp .. "/source.c")
    fn.writefile({ "// fallback" }, fallback .. "/source.c")
    local function check_diagnostic(command, dir)
        run(command, 1)
        local row = assert(vim.tbl_filter(function(q) return q.valid == 1 end, fn.getqflist())[1])
        eq(dir .. "/source.c", api.nvim_buf_get_name(row.bufnr))
    end
    check_diagnostic("Just diagnose", fallback)
    check_diagnostic("Just -f ../global.just diagnose", tmp)

    -- A new local recipe must not inherit the fallback recipe's last answer.
    setup(0)
    setup(10)
    local settings = require("just.config").config
    settings.remember_args = true
    fn.writefile({ "build label:", "    @echo global-{{label}}" }, tmp .. "/global.just")
    fn.feedkeys("1\rprevious\r", "nt")
    run("JustSelect", 0)
    output("global-previous")
    run("JustLast", 0)
    fn.writefile({ "build label:", "    @echo local-{{label}}", "other:", "    @echo local-other" }, fallback .. "/justfile")
    fn.feedkeys("1\rnew\r", "nt")
    run("JustSelect", 0)
    output("local-new")
    fn.feedkeys("1\r\r", "nt")
    run("JustSelect", 0)
    output("local-new")
    run("Just -f ./justfile other", 0)
    fn.feedkeys("1\r", "nt")
    run("JustSelect", 0)
    output("local-other")
    fn.delete(fallback .. "/justfile")
    fn.writefile({ "global:", "    @echo fallback" }, tmp .. "/global.just")
    setup(0)
    run("Just global", 0)
    local global_id = fn.getqflist({ id = 0 }).id
    fn.setqflist({ { text = "another list" } }, " ")
    vim.cmd("JustOutput")
    eq(global_id, fn.getqflist({ id = 0 }).id)
    vim.cmd("cclose")
    vim.cmd("JustLast")
    assert(not just.status().running, "history disabled: JustLast started a task")
    fn.feedkeys("1\r", "nt")
    vim.cmd("JustHistory")
    assert(not just.status().running, "history disabled: JustHistory started a task")
    eq(string.byte("1"), fn.getchar(0)) -- No picker consumed the input.

    vim.cmd("edit justfile")
    api.nvim_buf_set_lines(0, 0, -1, false, { "# unsaved" })
    vim.cmd("JustCreateTemplate")
    eq(0, fn.filereadable("justfile"))
    eq(true, vim.bo.modified)
    eq("# unsaved", fn.getline(1))
    vim.cmd("bwipeout!")
    vim.cmd("edit justfile.bak")
    api.nvim_buf_set_lines(0, 0, -1, false, { "# unrelated edits" })
    vim.cmd("JustCreateTemplate")
    eq(1, fn.filereadable("justfile"))
    eq(true, vim.bo.modified)
    eq("# unrelated edits", fn.getline(1))
    vim.cmd("bwipeout!")
    vim.cmd("edit justfile")
    local template = settings.justfile_template
    settings.justfile_template = "updated:\n    @echo updated\n"
    -- Non-interactive confirmation must never authorize an overwrite.
    vim.cmd("JustCreateTemplate")
    eq(template, table.concat(fn.readfile("justfile", "b"), "\n"))
    eq(false, vim.bo.modified)
end

local ok, err = xpcall(test, debug.traceback)
if just.status().running then
    vim.cmd("JustStop!")
    vim.wait(3000, function() return not just.status().running end)
end
api.nvim_set_current_dir(repo)
local removed = fn.delete(tmp, "rf")
assert(ok, err)
eq(0, removed)
print("just.nvim: tests passed")
