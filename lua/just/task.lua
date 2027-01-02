local M = {}
local config = require("just.config").config
local util = require("just.util")
local justfile = require("just.justfile")
local arguments = require("just.args")
local quickfix = require("just.quickfix")
local cli = require("just.cli")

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

local function cancel_ui()
    local ctx = pending_ui
    pending_ui = nil
    if ctx and ctx.process and not ctx.process:is_closing() then
        ctx.process:kill(9)
    end
end

local function context()
    cancel_ui()
    local ctx = {
        cwd = vim.fn.getcwd(),
        buf = vim.api.nvim_get_current_buf(),
        win = vim.api.nvim_get_current_win(),
        path = vim.api.nvim_buf_get_name(0),
    }
    pending_ui = ctx
    return ctx
end

local function current(ctx)
    return pending_ui == ctx and vim.api.nvim_get_current_win() == ctx.win
        and vim.api.nvim_get_current_buf() == ctx.buf and vim.fn.getcwd() == ctx.cwd
        and vim.api.nvim_buf_get_name(0) == ctx.path
end

local function ui_request(ctx, callback)
    return function(result, err)
        ctx.process = nil
        if not current(ctx) then return end
        if not result then
            util.err(err)
            return
        end
        callback(result)
    end
end

local function update_file(buf)
    if vim.bo[buf].buftype == "" and vim.bo[buf].modified then
        vim.api.nvim_buf_call(buf, function() vim.cmd("silent update") end)
    end
end

local function update_justfile(buf)
    if not vim.bo[buf].modified then return end
    local path = vim.api.nvim_buf_get_name(buf)
    if path == "" then return end
    local name = vim.fs.basename(path)
    local global = config.global_justfile
    if vim.bo[buf].filetype == "just" or name:lower():match("^%.?justfile$")
        or name:match("%.just$") or name == config.justfile_name
        or (global and path == vim.fn.fnamemodify(global, ":p")) then
        update_file(buf)
    end
end

local function save_buffers(buf, metadata_only)
    if config.save_before_run == "all" then
        if metadata_only then
            for _, id in ipairs(vim.api.nvim_list_bufs()) do
                if vim.api.nvim_buf_is_loaded(id) and vim.bo[id].buflisted then update_justfile(id) end
            end
        else
            vim.cmd("silent wall")
        end
    elseif config.save_before_run == "current" then
        if metadata_only then
            update_justfile(buf)
        else
            update_file(buf)
        end
    end
end

local function read_recipes(ctx, callback, invocation)
    local ok, err = pcall(save_buffers, ctx.buf, true)
    if not ok then
        util.err("Cannot save justfile: " .. err)
        return
    end
    if not current(ctx) then return end
    ctx.process = justfile.read(ctx.cwd, ui_request(ctx, callback), nil, invocation)
end

local function edit_file(path, line)
    -- Re-editing the active file can discard its view or fail on unsaved changes.
    if vim.api.nvim_buf_get_name(0) ~= vim.fn.fnamemodify(path, ":p") then
        local ok, err = pcall(vim.cmd, "edit " .. vim.fn.fnameescape(path))
        if not ok then
            if err:find("E37:", 1, true) then
                util.warn("Save the current buffer before opening " .. path)
            else
                util.warn(err)
            end
            return
        end
    end
    if line then
        vim.api.nvim_win_set_cursor(0, { line, 0 })
        vim.cmd("normal! zvzz")
    end
end

local function open_recipe(item)
    local path, line = require("just.source").locate(item)
    if not path then
        util.warn(line)
        return
    end
    edit_file(path, line)
end

function M.edit_justfile(opts)
    local available = check_just()
    if not available then return end
    local ctx = context()
    local name = opts and opts.args
    if name and name ~= "" then
        read_recipes(ctx, function(data)
            local item = justfile.index(data)[name]
            if not item then
                util.warn("Unknown recipe: " .. name)
                return
            end
            open_recipe(item)
        end)
        return
    end
    ctx.process = justfile.edit(ctx.cwd, ui_request(ctx, function(path)
        edit_file(path)
    end))
end

function M.status()
    if not async_worker then return { running = false } end
    local worker = async_worker
    local invocation = worker.invocation
    local name = invocation.name or "(default)"
    local args = {}
    if invocation.pending then name = "(command)" end
    if invocation.index then args = vim.list_slice(worker.args, invocation.index + 1) end
    return {
        running = true,
        task = name,
        args = args,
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
    -- Plenary can still be draining pipes after the process group has exited.
    if name == "ESRCH" then return true end
    if not result then
        util.err("Failed to stop task: " .. err)
        return false
    end
    worker.stopped = true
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

    local invocation = request.invocation
    local worker = { label = task_args, args = args, invocation = invocation, start_time = vim.loop.hrtime() }
    local entry = {
        args = args, label = task_args, status = "Running", invocation = invocation,
        values = request.values, source = request.source,
    }
    local qf_id
    -- A queued replacement can start after the user has switched windows.
    local origin = request.origin
    if vim.api.nvim_get_current_win() ~= origin.win or vim.api.nvim_get_current_buf() ~= origin.buf
        or vim.api.nvim_buf_get_name(0) ~= origin.path then
        origin = nil
    end
    local workdir = request.workdir
    local seed = true
    local refresh = false
    local efm = vim.o.errorformat
    local pending = {}
    local function flush()
        if async_worker ~= worker or #pending == 0 or worker.lookup then return end
        local lines = pending
        local appended, format = quickfix.output(qf_id, lines, workdir, efm, seed)
        if not appended then
            -- Preserve ordering while we resolve the first file diagnostic.
            worker.lookup = justfile.read(cwd, function(data)
                if async_worker ~= worker then return end
                worker.lookup = nil
                workdir = cwd
                if data then workdir = justfile.run_directory(data, invocation, cwd) end
                if worker.exit then
                    worker.exit()
                else
                    flush()
                end
            end, 1000, invocation)
            return
        end
        efm = format
        if efm and not seed and efm:find("%%[+-]?[CZ]") then refresh = true end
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
        quickfix.finish(qf_id, status, elapsed_str, refresh, origin)
        if config.post_run then
            local ok, err = pcall(config.post_run, code)
            if not ok then util.warn("post_run failed: " .. tostring(err)) end
        end
        if worker.restart and not exiting then worker.restart() end
    end

    worker.job = require("plenary.job"):new({
        command = "just",
        args = justfile.args(args, invocation),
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
    if not request.preview_only then remember(cwd, entry) end
    if handle then worker.timer = vim.defer_fn(tick, 1000) end
    qf_id = quickfix.start(task_args, cwd, origin)
    entry.qf_id = qf_id
    last_output[cwd] = qf_id
end

function M.complete(lead, line, pos)
    if vim.fn.executable("just") == 0 then return {} end
    return arguments.complete(function(invocation)
        local data = justfile.read(vim.fn.getcwd(), nil, nil, invocation)
        if not data then return {} end
        return justfile.index(data)
    end, lead, line, pos)
end

local function same_source(entry, item)
    if entry.source then return entry.source == item.module.source end
    local file = entry.invocation.justfile
    if not file then return true end
    return vim.fn.fnamemodify(file, ":p") == item.module.source
end

local function pick_recipe(data, ctx, replace_target)
    local cwd = ctx.cwd
    local items = {}
    local index = justfile.index(data, items)
    if #items == 0 then
        util.info("No public Just recipes")
        return
    end
    local recent = {}
    for i, entry in ipairs(history[cwd] or {}) do
        local item = index[entry.invocation.name]
        -- A fallback file or an explicit -f can define a different recipe with this name.
        if item and not recent[item] and same_source(entry, item) then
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
        if not item or not current(ctx) then return end
        if action == "edit" then
            open_recipe(item)
            return
        end
        local previous = {}
        if config.remember_args and recent[item] then
            previous = recent[item].values or {}
        end
        arguments.collect(item.name, item.recipe.parameters, previous, function(args, values)
            if not current(ctx) then return end
            if action == "dry_run" then table.insert(args, 1, "--dry-run") end
            -- The user may have started another task while this picker was open.
            local replace = replace_target ~= nil and replace_target == async_worker
            M.run_task({
                fargs = args, bang = replace, cwd = cwd, buf = ctx.buf, values = values,
                source = item.module.source, workdir = justfile.directory(item.module, item.recipe, cwd),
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
    local available = check_just()
    if not available then return end
    local ctx = context()
    local replace_target = async_worker
    read_recipes(ctx, function(data)
        pick_recipe(data, ctx, replace_target)
    end)
end

local function stop_worker(restart, force)
    local worker = async_worker
    if not worker then
        util.warn("No running task to stop.")
        return
    end
    if worker.stopped and not restart and not force and not worker.restart and not worker.job.is_shutdown then
        util.warn("Stop already requested. Use :JustStop! if the task does not exit.")
        return
    end
    if not worker.stopped or force then
        local signal = "sigterm"
        if force then signal = "sigkill" end
        local ok = signal_worker(worker, signal)
        if not ok then return end
    end
    worker.restart = restart
    if not restart then
        cancel_escalation(worker)
    elseif worker.stopped and not worker.escalation then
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
    local buf = request.buf or vim.api.nvim_get_current_buf()
    request.origin = {
        tab = vim.api.nvim_get_current_tabpage(),
        win = vim.api.nvim_get_current_win(),
        buf = buf,
        path = vim.api.nvim_buf_get_name(buf),
    }
    request.invocation = cli.parse(request.fargs)
    request.preview_only = request.invocation.dry_run or request.invocation.query
    local ok, err = pcall(save_buffers, request.origin.buf, request.preview_only)
    if not ok then
        util.err("Cannot save before running: " .. err)
        return
    end
    local available = check_just()
    if not available then return end
    cancel_ui()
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
    M.run_task({ bang = args.bang, fargs = last.args, values = last.values, source = last.source })
end

function M.run_history()
    if async_worker then
        report_busy()
        return
    end
    local ctx = context()
    local cwd = ctx.cwd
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
        if not item or not current(ctx) then return end
        local entry = item.entry
        if action == "output" then
            quickfix.show(entry.qf_id)
            return
        end
        if action == "edit" then
            local invocation = entry.invocation
            read_recipes(ctx, function(data)
                local recipe = justfile.index(data)[invocation.name]
                if not recipe then
                    util.warn("Select a named recipe to edit arguments")
                    return
                end
                if entry.source and not same_source(entry, recipe) then
                    util.warn("The recipe now belongs to a different justfile. Use :JustSelect to enter fresh arguments.")
                    return
                end
                local params = recipe.recipe.parameters
                local previous = arguments.previous(params, entry.args, invocation.index)
                if not previous then
                    util.warn("Cannot edit this invocation without losing arguments. Use Enter to rerun it unchanged.")
                    return
                end
                arguments.collect(invocation.name, params, previous, function(args, values)
                    if not current(ctx) then return end
                    local prefix = vim.list_slice(entry.args, 1, invocation.index - 1)
                    args[1] = entry.args[invocation.index]
                    M.run_task({
                        fargs = vim.list_extend(prefix, args), values = values, cwd = cwd, buf = ctx.buf,
                        source = recipe.module.source,
                        workdir = justfile.directory(recipe.module, recipe.recipe, cwd, invocation),
                    })
                end, "edit")
            end, invocation)
            return
        end
        M.run_task({ fargs = entry.args, values = entry.values, source = entry.source, cwd = cwd, buf = ctx.buf })
    end, "Just History")
end

local function write_template(filename, stat)
    local uv = vim.uv
    local fd, path
    if stat then
        -- Complete the replacement before touching the existing justfile.
        fd, path = uv.fs_mkstemp(filename .. ".XXXXXX")
    else
        local err
        fd, err = uv.fs_open(filename, "wx", tonumber("644", 8))
        if not fd then return nil, err end
        path = filename
    end
    if not fd then return nil, path end
    local text = config.justfile_template
    local bytes, err = uv.fs_write(fd, text, 0)
    local closed, close_err = uv.fs_close(fd)
    if bytes ~= #text or not closed then
        uv.fs_unlink(path)
        return nil, err or close_err or "incomplete write"
    end
    if not stat then return true end
    local ok, reason = uv.fs_chmod(path, stat.mode % 512)
    if ok then ok, reason = uv.fs_rename(path, filename) end
    if not ok then uv.fs_unlink(path) end
    return ok, reason
end

---@param opts? { path?: string }
function M.add_task_template(opts)
    opts = opts or {}
    local filename = opts.path or (vim.fn.getcwd() .. "/" .. config.justfile_name)

    -- bufnr(string) also matches patterns and partial names such as justfile.bak.
    local path = vim.fn.fnamemodify(filename, ":p")
    local buf
    for _, id in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(id) and vim.api.nvim_buf_get_name(id) == path then
            buf = id
            break
        end
    end
    if buf and vim.bo[buf].modified then
        util.warn("Save or discard unsaved changes before replacing " .. filename)
        return
    end
    local stat = vim.uv.fs_lstat(filename)
    if stat and stat.type ~= "file" then
        util.warn("Refusing to overwrite a non-regular file: " .. filename)
        return
    end
    if stat then
        if vim.fn.filewritable(filename) ~= 1 or (buf and vim.bo[buf].readonly) then
            util.warn("Cannot overwrite a read-only justfile: " .. filename)
            return
        end
        local choice = vim.fn.confirm(
            string.format("A justfile already exists at:\n%s\nOverwrite it?", filename),
            "&Yes\n&No",
            2
        )
        if choice ~= 1 then return end
        vim.cmd("redraw")
    end

    local written, err = write_template(filename, stat)
    if not written then
        util.err("Failed to write justfile: " .. err)
        return
    end
    if buf then
        vim.api.nvim_buf_call(buf, function() vim.cmd("silent keepalt keepjumps edit") end)
    end

    util.info(string.format("Template justfile created at %s", filename))
    return filename
end

return M
