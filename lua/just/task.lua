local M = {}
local config = require("just.config").config
local util = require("just.util")
local justfile = require("just.justfile")
local arguments = require("just.args")
local quickfix = require("just.quickfix")

local async_worker = nil
local history = {}
local last_output = {}

function M.show_output()
    quickfix.show(last_output[vim.fn.getcwd()])
end

local function check_just()
    if vim.fn.executable("just") == 0 then
        util.err("Just executable not found on PATH")
        return false
    end
    return true
end

local pending_ui
local exiting = false

function M.setup()
    if config.history_limit <= 0 then
        history = {}
        return
    end
    for _, entries in pairs(history) do
        while #entries > config.history_limit do table.remove(entries) end
    end
end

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

local function open_recipe(item)
    local path = item.module.source
    if not path then
        util.err("Just did not report a justfile path")
        return
    end
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    local name = item.recipe.name
    for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
        local candidate = line:match("^@?([^%s:]+)[%s:]")
        if candidate == name and not line:match("^[^%s:]+%s*:=") then
            vim.api.nvim_win_set_cursor(0, { i, 0 })
            vim.cmd("normal! zvzz")
            return
        end
    end
    util.warn("No definition for " .. item.name .. " in " .. path)
end

function M.edit_justfile(opts)
    local available = check_just()
    if not available then return end
    local cwd = vim.fn.getcwd()
    local buf = vim.api.nvim_get_current_buf()
    local name = opts and opts.args
    if name and name ~= "" then
        justfile.read(cwd, ui_request(cwd, buf, function(data)
            local item = justfile.index(data)[name]
            if not item then
                util.warn("Unknown recipe: " .. name)
                return
            end
            open_recipe(item)
        end))
        return
    end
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
    if config.history_limit <= 0 then return end
    local entries = history[cwd] or {}
    history[cwd] = entries
    for i, old in ipairs(entries) do
        if vim.deep_equal(old.args, entry.args) then
            table.remove(entries, i)
            break
        end
    end
    table.insert(entries, 1, entry)
    if #entries > config.history_limit then
        table.remove(entries)
    end
end

local function report_busy()
    util.warn(("Running %s. Use :Just! or :JustSelect! to replace it."):format(async_worker.label))
end

local function signal_worker(worker, signal)
    local job = worker.job
    if job.is_shutdown or worker.exit then return true end
    -- On Unix the detached job leads its own process group, including recipe shells.
    local pid = job.pid
    if job.detached then pid = -pid end
    local result, err, name = vim.loop.kill(pid, signal)
    if not result and name ~= "ESRCH" then
        util.err("Failed to stop task: " .. err)
        return false
    end
    return true
end

local function cancel_escalation(worker)
    local timer = worker.escalation
    worker.escalation = nil
    if timer and not timer:is_closing() then timer:close() end
end

local function release_worker(worker)
    async_worker = nil
    if worker.timer and not worker.timer:is_closing() then worker.timer:close() end
    cancel_escalation(worker)
end

function M.shutdown()
    exiting = true
    pending_ui = nil
    justfile.shutdown()
    local worker = async_worker
    if not worker then return end
    worker.restart = nil
    signal_worker(worker, "sigkill")
    release_worker(worker)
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
    local seed = true
    local refresh = false
    local efm = vim.o.errorformat
    local pending = {}
    local function flush()
        if async_worker ~= worker or #pending == 0 or worker.lookup then return end
        local lines = pending
        local appended = quickfix.output(qf_id, lines, workdir, efm, seed)
        if not appended then
            -- Preserve ordering while we resolve the first file diagnostic.
            worker.lookup = justfile.read(cwd, function(data)
                if async_worker ~= worker then return end
                worker.lookup = nil
                workdir = cwd
                if data then workdir = justfile.run_directory(data, args[1], cwd) end
                if worker.exit then
                    worker.exit()
                else
                    flush()
                end
            end, 1000)
            return
        end
        if not seed and efm:find("%%[+-]?[CZ]") then refresh = true end
        if workdir then seed = false end
        pending = {}
        if handle then
            local message = lines[#lines]
            if vim.fn.strchars(message) > config.message_limit then
                message = vim.fn.strcharpart(message, 0, config.message_limit) .. "..."
            end
            handle.message = message
        end
    end

    local function on_output(_, data)
        if not data or exiting then return end
        if config.strip_ansi and data:find("\27", 1, true) then
            -- Strip OSC strings (including hyperlink targets) and CSI formatting.
            data = data:gsub("\27%][^\7\27]*\7", ""):gsub("\27%][^\7\27]*\27\\", "")
            data = data:gsub("\27%[[0-?]*[ -/]*[@-~]", "")
        end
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
        worker.timer = vim.defer_fn(tick, 1000)
    end

    local function finish(code, signal)
        if async_worker ~= worker then return end
        if worker.stopped then
            workdir = workdir or cwd
            worker.lookup = nil
        end
        flush()
        if worker.lookup then
            worker.exit = function() finish(code, signal) end
            return
        end
        release_worker(worker)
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
        quickfix.finish(qf_id, status, elapsed_str, refresh)
        if config.post_run then
            local ok, err = pcall(config.post_run, code)
            if not ok then util.err(err) end
        end
        if worker.restart and not exiting then worker.restart() end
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
        release_worker(worker)
        if handle then handle:finish() end
        util.err("Failed to start job: " .. msg)
        return
    end
    remember(cwd, entry)
    if handle then worker.timer = vim.defer_fn(tick, 1000) end
    qf_id = quickfix.start(task_args, cwd)
    entry.qf_id = qf_id
    last_output[cwd] = qf_id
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
    require("just.ui").pick_task(items, function(item, action)
        if not item or exiting then return end
        if action == "edit" then
            open_recipe(item)
            return
        end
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
        end, action)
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

local function stop_worker(restart, force)
    local worker = async_worker
    if not worker then
        util.warn("No running task to stop.")
        return
    end
    if not worker.stopped or force then
        local signal = "sigterm"
        if force then signal = "sigkill" end
        local sent = signal_worker(worker, signal)
        if not sent then return end
        worker.stopped = true
    end
    worker.restart = restart
    if not restart then
        cancel_escalation(worker)
    elseif not worker.escalation then
        local timer
        timer = vim.defer_fn(function()
            if async_worker == worker and worker.escalation == timer then
                worker.escalation = nil
                signal_worker(worker, "sigkill")
            end
        end, 1000)
        worker.escalation = timer
    end
end

function M.stop_current_task(opts)
    stop_worker(nil, opts and opts.bang)
end

local function save_buffers(buf)
    if config.save_before_run == "all" then
        vim.cmd("silent wall")
    elseif config.save_before_run == "current" and vim.bo[buf].buftype == "" and vim.bo[buf].modified then
        vim.api.nvim_buf_call(buf, function() vim.cmd("silent update") end)
    end
end

function M.run_task(request)
    if exiting then return end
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
    require("just.ui").pick_task(items, function(item, action)
        if not item or exiting then return end
        local entry = item.entry
        if action == "output" then
            quickfix.show(entry.qf_id)
            return
        end
        if action == "edit" then
            justfile.read(cwd, ui_request(cwd, buf, function(data)
                local recipe = justfile.index(data)[entry.args[1]]
                if not recipe then
                    util.warn("Select a named recipe to edit arguments")
                    return
                end
                local params = recipe.recipe.parameters
                local previous = arguments.previous(params, entry.args)
                if not previous then
                    util.warn("Cannot edit this invocation without losing arguments. Use Enter to rerun it unchanged.")
                    return
                end
                arguments.collect(entry.args[1], params, previous, function(args, values)
                    M.run_task({
                        fargs = args, values = values, cwd = cwd, buf = buf,
                        workdir = justfile.directory(recipe.module, recipe.recipe, cwd),
                    })
                end, "edit")
            end))
            return
        end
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
