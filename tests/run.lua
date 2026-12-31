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
    }, project .. "/justfile")
    fn.writefile({
        '[arg("mode", pattern="debug|release")]',
        "build path mode:",
        "    @echo '{{path}} {{mode}}'",
    }, project .. "/tools.just")
    fn.writefile({}, project .. "/src.c")
    api.nvim_set_current_dir(project .. "/sub")
    setup(10)
    eq({ "ok" }, fn.getcompletion("Just o", "cmdline"))
    eq({ "ok" }, fn.getcompletion("JustEdit o", "cmdline"))
    local args = require("just.args")
    local params = { { name = "label" }, { name = "tag", long = "tag" } }
    eq({ label = "two words", tag = "dev" }, args.previous(params, { "build", "two words", "--tag=dev" }))
    eq(nil, args.previous(params, { "build", "one", "deploy" }))
    eq(nil, args.previous(params, { "build", "one", "--tag", "dev", "--tag", "prod" }))
    eq({ "debug", "release" }, fn.getcompletion([[Just tools::build two\ words ]], "cmdline"))

    -- Native inputlist and input: select greet, enter a name, accept literal and computed defaults.
    fn.feedkeys("2\rAda Lovelace\r\r\r", "nt")
    run("JustSelect", 0)
    output("hello Ada Lovelace there")
    run("Just fail", 1)
    local item = assert(vim.tbl_filter(function(q) return q.valid == 1 end, fn.getqflist())[1])
    eq({ project .. "/src.c", 7, 3 }, { api.nvim_buf_get_name(item.bufnr), item.lnum, item.col })
    run("JustLast", 1)
    -- Repeated failure must not push the original selection down to position three.
    fn.feedkeys("2\r", "nt")
    run("JustHistory", 0)
    output("hello Ada Lovelace there")
    run("JustLast", 0)
    output("hello Ada Lovelace there")

    edit("greet", "/justfile", 4)
    edit("tools::build", "/tools.just", 2)
    edit("ok", "/justfile", 4)
    start()
    run("JustStop", 130)
    start()
    run([[Just! ok new\ name]], 130, 0)
    output("hello new name there")

    vim.cmd("JustEdit tools::build")
    api.nvim_set_current_dir(fallback)
    eq({ "global" }, fn.getcompletion("Just g", "cmdline"))
    run("Just global", 0)
    output("fallback")
    eq(project .. "/justfile", api.nvim_buf_get_name(0))

    setup(0)
    run("Just global", 0)
    vim.cmd("JustLast")
    assert(not just.status().running, "history disabled: JustLast started a task")
    fn.feedkeys("1\r", "nt")
    vim.cmd("JustHistory")
    assert(not just.status().running, "history disabled: JustHistory started a task")
    eq(string.byte("1"), fn.getchar(0)) -- No picker consumed the input.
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
