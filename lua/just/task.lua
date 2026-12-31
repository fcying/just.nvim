local M = {}
local config = require("just.config").config
local util = require("just.util")
local justfile = require("just.justfile")
local arguments = require("just.args")
local quickfix = require("just.quickfix")

local async_worker = nil
local history = {}

local function check_just()
    if vim.fn.executable("just") == 0 then
        util.err("Just executable not found on PATH")
        return false
    end
    return true
end

local pending_ui

-- Ignore results if the user has since changed context or opened another picker.
local function ui_request(cwd, buf, callback)
    local token = {}
    pending_ui = token
    return function(result, err)
        if pending_ui ~= token then return end
        pending_ui = nil
        if vim.fn.getcwd() ~= cwd or vim.api.nvim_get_current_buf() ~= buf then return end
        if not result then
            util.err(err)
            return
        end
        callback(result)
    end
end

function M.edit_justfile()
    local available = check_just()
    if not available then return end
    local cwd = vim.fn.getcwd()
    local buf = vim.api.nvim_get_current_buf()
    justfile.edit(cwd, ui_request(cwd, buf, function(path)
        vim.cmd("edit " .. vim.fn.fnameescape(path))
    end))
end

function M.status()
    if not async_worker then return { running = false } end
    local worker = async_worker
    return {
        running = true,
        task = worker.args[1] or "(default)",
        args = vim.list_slice(worker.args, 2),
        elapsed = (vim.loop.hrtime() - worker.start_time) / 1e9,
    }
end

local function task_label(args)
    if #args == 0 then return "(default)" end
    local parts = {}
    for i, arg in ipairs(args) do
        if arg == "" or arg:find('[%s"]') then
            parts[i] = vim.inspect(arg)
        else
            parts[i] = arg
        end
    end
    return table.concat(parts, " ")
end

local function remember(cwd, entry)
    local entries = history[cwd] or {}
    history[cwd] = entries
    for i, old in ipairs(entries) do
        if vim.deep_equal(old.args, entry.args) then
            table.remove(entries, i)
            break
        end
    end
    table.insert(entries, 1, entry)
    if #entries > math.max(1, config.history_limit) then
        table.remove(entries)
    end
end

local function report_busy()
    util.warn(("Running %s. Use :Just! or :JustSelect! to replace it."):format(async_worker.label))
end

local function task_async_runner(request)
    if async_worker then
        report_busy()
        return
    end
    local cwd = vim.fn.getcwd()
    if cwd ~= request.cwd then
        util.warn("Directory changed, run the task again")
        return
    end
    local args = request.fargs
    local task_args = task_label(args)
    local handle = nil
    local fidget = util.try_require("fidget")
    if fidget then
        handle = fidget.progress.handle.create({
            title = task_args,
            message = "Starting",
            lsp_client = { name = "Just" },
            percentage = 0,
        })
    end

    local worker = { label = task_args, args = args, start_time = vim.loop.hrtime() }
    local entry = { args = args, label = task_args, values = request.values, status = "Running" }
    local qf_id
    local workdir = request.workdir
    local efm = vim.o.errorformat
    local pending = {}
    local function flush()
        if not workdir or #pending == 0 then return end
        local lines = pending
        pending = {}
        quickfix.output(qf_id, lines, workdir, efm)
        if handle then
            local message = lines[#lines]
            if vim.fn.strchars(message) > config.message_limit then
                message = vim.fn.strcharpart(message, 0, config.message_limit) .. "..."
            end
            handle.message = message
        end
    end

    local function on_output(_, data)
        if not data then return end
        table.insert(pending, (data:gsub("%z", "")))
        if #pending == 1 then
            vim.schedule(flush)
        end
    end

    local function elapsed()
        return (vim.loop.hrtime() - worker.start_time) / 1e9
    end
    local function tick()
        if async_worker ~= worker then return end
        handle.title = ("%s (%.0fs)"):format(task_args, elapsed())
        vim.defer_fn(tick, 1000)
    end

    local function finish(code, signal)
        if not workdir and #pending > 0 and not worker.stopped then
            worker.exit = function() finish(code, signal) end
            return
        end
        workdir = workdir or cwd
        flush()
        async_worker = nil
        local status = "Finished"
        if worker.stopped then
            status = "Stopped"
            code = 130
        elseif signal and signal ~= 0 then
            status = "Failed"
            code = 128 + signal
        elseif code ~= 0 then
            status = "Failed"
        end
        entry.status = status
        entry.elapsed = elapsed()
        if status == "Failed" then
            entry.status = ("Failed (exit code: %d)"):format(code)
        end
        local elapsed_str = ("%s in %.2fs"):format(entry.status, entry.elapsed)
        if handle then
            handle.message = elapsed_str
            handle:finish()
        end
        quickfix.finish(qf_id, status, elapsed_str)
        if config.post_run then
            local ok, err = pcall(config.post_run, code)
            if not ok then util.err(err) end
        end
        if worker.restart then
            worker.restart()
        end
    end

    worker.job = require("plenary.job"):new({
        command = "just",
        args = justfile.args(args),
        cwd = cwd,
        env = vim.fn.environ(),
        detached = vim.fn.has("win32") == 0,
        enable_recording = false,
        on_stdout = on_output,
        on_stderr = on_output,
        on_exit = function(_, code, signal)
            vim.schedule(function() finish(code, signal) end)
        end,
    })

    async_worker = worker
    local ok, msg = pcall(function() worker.job:start() end)
    if not ok then
        async_worker = nil
        if handle then handle:finish() end
        util.err("Failed to start job: " .. msg)
        return
    end
    remember(cwd, entry)
    if handle then vim.defer_fn(tick, 1000) end
    qf_id = quickfix.start(task_args, cwd)
    if not workdir then
        -- Directory hints must not block output or keep a completed job alive indefinitely.
        local directory_timeout_ms = 1000
        justfile.read(cwd, function(data)
            if async_worker ~= worker then return end
            workdir = cwd
            if data then workdir = justfile.run_directory(data, args[1], cwd) end
            if worker.exit then
                worker.exit()
            else
                flush()
            end
        end, directory_timeout_ms)
    end
end

function M.complete(lead, line, pos)
    if vim.fn.executable("just") == 0 then return {} end
    local data = justfile.read(vim.fn.getcwd())
    if not data then return {} end
    return arguments.complete(justfile.index(data), lead, line, pos)
end

local function pick_recipe(data, cwd, buf, replace_target)
    local items = {}
    local index = justfile.index(data, items)
    if #items == 0 then
        util.info("No public Just recipes")
        return
    end
    local recent = {}
    for i, entry in ipairs(history[cwd] or {}) do
        local item = index[entry.args[1]]
        if item and not recent[item] then
            recent[item] = { rank = i, values = entry.values }
        end
    end
    table.sort(items, function(a, b)
        if config.recent_first and (recent[a] or recent[b]) then
            if not recent[a] then return false end
            if not recent[b] then return true end
            return recent[a].rank < recent[b].rank
        end
        return a.name < b.name
    end)
    require("just.ui").pick_task(items, function(item)
        if not item then return end
        local previous = {}
        if config.remember_args and recent[item] then
            previous = recent[item].values or {}
        end
        arguments.collect(item.name, item.recipe.parameters, previous, function(args, values)
            -- The user may have started another task while this picker was open.
            local replace = replace_target ~= nil and replace_target == async_worker
            M.run_task({
                fargs = args, bang = replace, cwd = cwd, buf = buf, values = values,
                workdir = justfile.directory(item.module, item.recipe, cwd),
            })
        end)
    end, "Just Tasks", function(item, callback)
        return justfile.preview(cwd, item.name, callback)
    end)
end

function M.run_select_task(opts)
    opts = opts or {}
    if async_worker and not opts.bang then
        report_busy()
        return
    end
    local cwd = vim.fn.getcwd()
    local buf = vim.api.nvim_get_current_buf()
    local available = check_just()
    if not available then return end
    local replace_target = async_worker
    justfile.read(cwd, ui_request(cwd, buf, function(data)
        pick_recipe(data, cwd, buf, replace_target)
    end))
end

local function stop_worker(restart)
    local worker = async_worker
    if not worker then
        util.warn("No running task to stop.")
        return
    end
    if not worker.stopped and not worker.exit then
        local job = worker.job
        -- On Unix the detached job leads its own process group, including recipe shells.
        local pid = job.pid
        if job.detached then
            pid = -pid
        end
        local result, err, name = vim.loop.kill(pid, "sigterm")
        if not result and name ~= "ESRCH" then
            util.err("Failed to stop task: " .. err)
            return
        end
        worker.stopped = true
    end
    worker.restart = restart
end

function M.stop_current_task()
    stop_worker()
end

local function save_buffers(buf)
    if config.save_before_run == "all" then
        vim.cmd("silent wall")
    elseif config.save_before_run == "current" and vim.bo[buf].buftype == "" and vim.bo[buf].modified then
        vim.api.nvim_buf_call(buf, function() vim.cmd("silent update") end)
    end
end

function M.run_task(request)
    if async_worker and not request.bang then
        report_busy()
        return
    end
    request.cwd = request.cwd or vim.fn.getcwd()
    if request.cwd ~= vim.fn.getcwd() then
        util.warn("Directory changed, run the task again")
        return
    end
    local ok, err = pcall(save_buffers, request.buf or vim.api.nvim_get_current_buf())
    if not ok then
        util.err("Cannot save before running: " .. err)
        return
    end
    local available = check_just()
    if not available then return end
    if async_worker and request.bang then
        stop_worker(function() task_async_runner(request) end)
    else
        task_async_runner(request)
    end
end

function M.run_last_task(args)
    local entries = history[vim.fn.getcwd()]
    if not entries then
        util.warn("No previous task in this directory")
        return
    end
    local last = entries[1]
    M.run_task({ bang = args.bang, fargs = last.args, values = last.values })
end

function M.run_history()
    if async_worker then
        report_busy()
        return
    end
    local cwd = vim.fn.getcwd()
    local buf = vim.api.nvim_get_current_buf()
    local entries = history[cwd]
    if not entries then
        util.info("No previous task in this directory")
        return
    end
    local items = {}
    for _, entry in ipairs(entries) do
        local label = ("%s    %s    %.2fs"):format(entry.label, entry.status, entry.elapsed)
        table.insert(items, { label = label, entry = entry })
    end
    require("just.ui").pick_task(items, function(item)
        if not item then return end
        local entry = item.entry
        M.run_task({ fargs = entry.args, values = entry.values, cwd = cwd, buf = buf })
    end, "Just History")
end

---@param opts? { path?: string }
function M.add_task_template(opts)
    opts = opts or {}
    local filename = opts.path or (vim.fn.getcwd() .. "/" .. config.justfile_name)

    if vim.fn.filereadable(filename) == 1 then
        local choice = vim.fn.confirm(
            string.format("A justfile already exists at:\n%s\nOverwrite it?", filename),
            "&Yes\n&No",
            2
        )
        if choice ~= 1 then
            util.info("Cancelled creating justfile.")
            return
        end
    end

    local f, msg = io.open(filename, "w")
    if not f then
        util.err(string.format("Failed to create justfile: %s", msg))
        return
    end

    f:write(config.justfile_template)
    f:close()

    util.info(string.format("Template justfile created at %s", filename))
    return filename
end

return M
