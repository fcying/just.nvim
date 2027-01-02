# just.nvim
[Just](https://github.com/casey/just) task runner for neovim.  

## Installation
With [lazy](https://github.com/folke/lazy.nvim)
```lua
{
    "fcying/just.nvim",
    dependencies = {
        'nvim-lua/plenary.nvim',            -- async jobs (required)
        'rcarriga/nvim-notify',             -- notifications (optional)
        'j-hui/fidget.nvim',                -- task progress (optional)
        'folke/snacks.nvim',                -- alternative task picker (optional)
        'nvim-telescope/telescope.nvim',    -- alternative task picker (optional)
    },
    cmd = { "Just", "JustSelect", "JustLast", "JustHistory", "JustOutput", "JustEdit", "JustStop", "JustCreateTemplate" },
    config = true
}
```

## Configuration
Default config is:
```lua
require("just").setup({
    message_limit = 32,                 -- max length of fidget progress message
    open_qf_on_error = false,           -- open quickfix when task fail
    open_qf_on_start = true,            -- open quickfix when task start
    close_qf_on_success = false,        -- close quickfix on success unless focused
    qf_height = 10,                     -- height when opening quickfix
    strip_ansi = true,                  -- strip ANSI formatting before quickfix and progress display
    qf_auto_scroll = true,              -- follow output while at the bottom
    jump_to_error = false,              -- prefer the first error in Normal mode
    save_before_run = "none",           -- "none", "current" (normal file) or "all" (:wall)
    history_limit = 20,                 -- per directory; 0 clears and disables task history
    recent_first = true,                -- sort recently run recipes first
    remember_args = false,              -- prefill previous picker answers
    post_run = nil,                     -- callback function(return_code) triggered after a job finish
    picker = "ui",                      -- which picker to use: "snacks", "telescope", or "ui"
    global_justfile = nil,              -- optional fallback path (Just 1.60+)
    justfile_name = "justfile",         -- justfile name for JustCreateTemplate

    -- Template for :JustCreateTemplate
    justfile_template = [[
# https://just.systems

default:
    just --list

build:
    echo "Building project..."
]],
})
```

### Usage
| Commands | Descriptions |
|----------|--------------|
|`:Just[!] [recipe ...]`|Run Just's default recipe or pass the given arguments. Tab completes public recipes, aliases and simple enum values such as `:Just build re<Tab>`.|
|`:JustSelect[!]`|Choose a public recipe, then fill in its arguments. With `!`, replace the running task only after confirming all prompts and saving successfully.|
|`:JustHistory`|Pick a previous run by command, status and duration. Reuse the exact arguments without prompting.|
|`:JustOutput`|Reopen the latest task's quickfix list in the current working directory without rerunning it.|
|`:JustEdit [recipe]`|Open the project justfile, or jump to a public recipe by name, alias or module path (`:JustEdit tools::build`), including recipes in imported files.|
|`:JustLast[!]`|Repeat the last started task in the current working directory with its original arguments, including expanded file paths. History lasts for this Neovim session.|
|`:JustStop[!]`|Request termination, or force termination with `!`. Both cancel a queued restart.|
|`:JustCreateTemplate`|Create a justfile from `justfile_template`. Confirmed replacements refresh the open buffer. Unsaved, read-only and non-regular targets are not overwritten.|

Only one task runs at a time. `:Just! build`, `:JustLast!` and a confirmed `:JustSelect!` first request termination, then force it after one second if necessary. A failed save cancels the new run. Stopped tasks report code 130 to `post_run`. On Unix, signals target the recipe's process group. Exiting Neovim terminates outstanding jobs without starting queued tasks.

When `save_before_run` is `"current"`, the picker updates a modified justfile before reading its recipes. `"all"` also updates other loaded, listed Just buffers. Ordinary source files are saved only when starting a real task. `"none"` always uses the version on disk. Completion never writes files. Changing the invoking window, buffer or working directory invalidates pending selections.

Each run has its own quickfix list. Use `:colder` to see previous output. Move the quickfix cursor up to pause scrolling and press `G` to resume. Failed runs include the exit code.

If Neovim rejects `errorformat`, the task list shows the error once and keeps the remaining output as text. The next run uses the current `errorformat` again.

An open quickfix window keeps its height and stays open on success while focused. Quickfix does not open automatically during a Visual or Select selection. Finishing a task does not open or close quickfix in another tab.

Automatic jumps only happen in Normal mode with the original window and buffer active. They prefer the first file diagnostic marked as an error, otherwise the first non-informational file diagnostic. If you switch windows or buffers while a replacement waits for the old process to stop, it runs without opening quickfix or jumping to an error. Use `:JustOutput` to see the result.

`:JustOutput` also works when task history is disabled. Only quickfix IDs are retained, not copies of the logs. Once Neovim evicts a list, its output cannot be reopened. Set `strip_ansi = false` to keep raw color codes and terminal hyperlinks.

History is kept in memory per working directory. Repeating a command with the same arguments moves it to the top instead of creating a duplicate. Arguments appear in history and quickfix; avoid passing secrets. `remember_args` only reuses picker answers for the same recipe in the same justfile or module. Editor keywords are expanded afresh in `:JustSelect`.

Set `history_limit = 0` to clear stored runs and disable `:JustLast`, `:JustHistory`, recent-first sorting and argument memory. This does not clear quickfix, command-line or external input histories.

Just searches from Neovim's working directory. By default, a missing justfile is an error. Use `:JustCreateTemplate` to create one explicitly.

With Just 1.60+, set `global_justfile = "~/.justfile"` to enable `--global-fallback-justfile` for execution, completion, `:JustSelect` and `:JustEdit`. An explicit `--global-fallback-justfile` overrides this setting for that invocation. Project recipes take priority. A missing recipe in an existing project does not trigger fallback unless the project enables `set fallback`.

Recipe selection and editing run asynchronously. Starting a new task cancels outstanding picker or edit requests. Synchronous Tab completion skips suggestions if Just takes longer than 350 ms. Both the picker and completion need `just --dump --dump-format json` and Neovim 0.10+. `:JustEdit` uses `just --edit` with an external `echo` executable to locate even a broken justfile. Without `echo`, editing requires valid JSON metadata with a `source` field.

`:JustEdit name` follows literal `import` and `import?` paths relative to their source files, including nested imports and modules. Computed or expanded import paths and globs are not resolved.

The picker shows recipe groups and aliases. Snacks and Telescope reuse each recipe preview until the picker closes. Missing optional pickers fall back to `vim.ui.select`. In Snacks and Telescope:

| Key | `:JustSelect` | `:JustHistory` |
|-----|---------------|----------------|
| Enter | Fill in arguments | Repeat the exact invocation |
| Ctrl-R | Ask only for required arguments, letting Just supply defaults | — |
| Ctrl-D | Fill in arguments and preview the commands with `just --dry-run` | — |
| Ctrl-E | Jump to the recipe definition | Edit the selected named recipe's arguments and run it |
| Ctrl-O | — | Open the selected run's output without executing it |

For history entries that cannot be represented by one input per parameter (for example, repeated options or multiple recipes), use Enter to rerun the original arguments. Ctrl-E will not silently discard them. If a recipe selected earlier now resolves to another justfile, Ctrl-E asks you to use `:JustSelect` instead. Enter still replays the original command using Just's current file lookup.

Dry runs and queries such as `:Just --list` and `:Just --show build` are shown in quickfix and `:JustOutput`, but do not save ordinary source files, replace `:JustLast` or appear in `:JustHistory`. Just's dry run is not a sandbox: only use trusted justfiles.

`:Just` completes common CLI options, recipe names and arguments after options and variable assignments, e.g. `:Just --dry-run build re<Tab>` or `:Just --set target host build <Tab>`. Execution passes the original arguments to Just. History editing preserves the option and variable prefix. Unrecognized options are left to Just rather than guessed.

Quickfix resolves relative diagnostics against the selected recipe's directory, including literal `working-directory` settings and `[no-cd]`. For commands with multiple recipes, the first recipe determines the directory. Dynamic working-directory expressions are not evaluated by the plugin.

### Status

`require("just").status()` returns `{ running = false }` when idle. During a run, it also reports `task` (recipe name or `"(default)"`), `args` (argument list without the recipe name), and `elapsed` (seconds). For example, a statusline component can return:

```lua
local status = require("just").status()
if status.running then
    return ("Just: %s %.1fs"):format(status.task, status.elapsed)
end
return ""
```

### Arguments

- With a Just version that reports argument metadata, simple alternatives like `[arg("mode", pattern="debug|release", help="Build mode")]` become a choice menu.
- The default choice is labeled and comes first unless a remembered choice takes priority. Empty required arguments and invalid digit-only inputs (`[0-9]+` or `\d+`) prompt again. Just validates other regular expressions.
- Other values use `vim.ui.input`. Literal defaults are editable. Leave a computed default blank to let Just supply the remaining positional defaults. Later named options still prompt. Declining a required flag cancels the run.
- `file`, `filename`, `filepath` and `path` offer file completion; `dir` and `directory` offer directory completion. Use Tab in `:Just` or a completion-aware input UI. Completion starts in Neovim's working directory.
- In `*args` and `+args` prompts only, spaces separate arguments. Use single or double quotes, or escape a space with `\`. For example, `-v --filter "hello world"` passes three arguments. `""` passes one empty argument. A blank `*args` prompt omits the arguments; `+args` requires a value. No shell expansion is performed by the picker.
- Parameters named `FILEPATH`, `FILENAME`, `FILEDIR`, `FILEEXT`, `FILENOEXT`, `RELPATH`, `RELDIR`, `CWD`, `TIME`, `DATE`, `USDATE`, `USERNAME`, `OS` or `PCNAME` expand automatically.
- File keywords use the current named file buffer. In unnamed or special buffers the picker asks for a value instead of reusing the previous file. Replaying or editing history still uses the original arguments.



### Tests

From the plugin root, with Neovim, Just 1.60+ and a POSIX shell:

```sh
PLENARY_PATH=/absolute/path/to/plenary.nvim nvim -u NONE -i NONE -n -l tests/run.lua
```

---
Based on [nxuv/just.nvim](https://github.com/nxuv/just.nvim).
Rewritten and extended for better integration / performance / maintainability.
