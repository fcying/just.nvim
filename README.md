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
    cmd = { "Just", "JustSelect", "JustLast", "JustHistory", "JustEdit", "JustStop", "JustCreateTemplate" },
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
    close_qf_on_success = false,        -- close quickfix when task success
    qf_height = 10,                     -- height when opening quickfix
    qf_auto_scroll = true,              -- follow output while at the bottom
    jump_to_error = false,              -- jump to the first valid diagnostic on failure
    save_before_run = "none",           -- "none", "current" (normal file) or "all" (:wall)
    history_limit = 20,                 -- per directory, minimum 1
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
|`:JustEdit`|Open the project justfile reported by Just.|
|`:JustLast[!]`|Repeat the last started task in the current working directory with its original arguments, including expanded file paths. History lasts for this Neovim session.|
|JustStop|Stop current task.|
|JustCreateTemplate|Create template justfile from `justfile_template`.|

Only one task runs at a time. Use `:Just! build` or `:JustLast!` to stop it before starting the next one. A failed save cancels the new run. Stopped tasks report code 130 to `post_run`.

Each run has its own quickfix list. Use `:colder` to see previous output. Move the quickfix cursor up to pause scrolling and press `G` to resume. Failed runs include the exit code.

History is kept in memory per working directory. Repeating a command with the same arguments moves it to the top instead of creating a duplicate. Arguments appear in history and quickfix; avoid passing secrets. `remember_args` uses the most recent run of that recipe if it was started from picker answers. Editor keywords are expanded afresh in `:JustSelect`.

Just searches from Neovim's working directory. By default, a missing justfile is an error. Use `:JustCreateTemplate` to create one explicitly.

With Just 1.60+, set `global_justfile = "~/.justfile"` to enable `--global-fallback-justfile` for execution, completion, `:JustSelect` and `:JustEdit`. Project recipes take priority. A missing recipe in an existing project does not trigger fallback unless the project enables `set fallback`.

Recipe selection and editing run asynchronously. Completion is synchronous. Both the picker and completion need `just --dump --dump-format json` and Neovim 0.10+. `:JustEdit` uses `just --edit` with an external `echo` executable to locate even a broken justfile. Without `echo`, editing requires valid JSON metadata with a `source` field.

The picker shows recipe groups and aliases. Snacks and Telescope preview the selected recipe using `just --show`. Missing optional pickers fall back to `vim.ui.select`.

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
- Other values use `vim.ui.input`. Literal defaults are editable. Leave a computed default blank to let Just supply the remaining positional defaults.
- Parameters named `FILEPATH`, `FILENAME`, `FILEDIR`, `FILEEXT`, `FILENOEXT`, `RELPATH`, `RELDIR`, `CWD`, `TIME`, `DATE`, `USDATE`, `USERNAME`, `OS` or `PCNAME` expand automatically.



---
Based on [nxuv/just.nvim](https://github.com/nxuv/just.nvim).
Rewritten and extended for better integration / performance / maintainability.
