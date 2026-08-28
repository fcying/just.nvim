# Repository Guidelines

## Project Overview

`just.nvim` is a small Neovim plugin for discovering and running recipes from the [Just](https://github.com/casey/just) task runner. It exposes `:Just`, `:JustSelect`, `:JustStop`, and `:JustCreateTemplate`, streams task output into the quickfix list, and optionally integrates with notification, progress, and picker plugins.

Keep changes narrow. This repository has no framework layer, generated code, build system, or compatibility shim structure.

## Architecture & Data Flow

- `lua/just/init.lua` is the plugin entry point. `require("just").setup(opts)` applies configuration, initializes notifications, and registers the four user commands.
- `lua/just/config.lua` owns defaults. `setup()` deep-merges user options into a copied default table.
- `lua/just/task.lua` owns justfile discovery, recipe inspection, argument collection, process execution, quickfix updates, cancellation, and template creation.
- `lua/just/ui.lua` selects the configured picker backend and translates picker results into a recipe callback.
- `lua/just/util.lua` centralizes notifications, cached optional `require()` calls, and small string helpers.

Primary flows:

1. `:Just [recipe ...]` calls `task.run_task()` and starts the asynchronous runner. With no arguments it invokes bare `just`, allowing Just itself to resolve hidden or ordinary default recipes; do not substitute an explicit `default` argument.
2. `:JustSelect` calls `just --list`, passes recipes to `ui.pick_task()`, inspects the chosen recipe with `just -s <recipe>`, expands known editor/system keywords or prompts for values, then starts the runner.
3. Justfile discovery first runs `just -l` in the current working directory. Only a "No justfile found" result triggers the configured `global_justfile` fallback via `just -f <path>`.
4. The runner creates one `plenary.job`, inherits Neovim's current directory and environment, and schedules stdout/stderr updates onto Neovim's main loop. Output and final status go to quickfix; Fidget progress and `post_run(code)` are optional.

`async_worker`, picker selection, and justfile/cwd caches are module-local state. Preserve the single-running-task invariant. `task.lua` and `ui.lua` capture the config table at module load time, so configuration must be applied before requiring them; do not reorder `setup()` initialization casually.

## Key Directories

- `lua/just/`: the complete plugin implementation. There are currently no test, script, documentation, fixture, or CI directories.

Add behavior to the module that already owns it. Do not create a second command runner, notification layer, picker abstraction, or state store.

## Development Commands

The repository defines no build, install, test, lint, format, type-check, or development-server command. It also contains no project `justfile`, Makefile, package manifest, or lockfile. Do not invent commands such as `make test`, `just test`, or `stylua .`.

Runtime commands exposed inside Neovim:

```vim
:Just                  " Run the default recipe
:Just build            " Run a named recipe
:Just! build           " Stop the active task, then run build
:JustSelect             " Select and run a recipe
:JustStop               " Stop the active task
:JustCreateTemplate     " Create the configured justfile template
```

Useful external calls made by the implementation are `just -l`, `just --list`, `just -s <recipe>`, and `just [-f <global-justfile>] <recipe ...>`. Treat these as runtime protocol, not repository development scripts.

## Code Conventions & Common Patterns

- Use Lua modules shaped as `local M = {}` followed by `return M`. Keep implementation helpers and mutable state `local`; export only command-facing or reused functions.
- Use `snake_case` for functions, variables, and config keys. Match the existing four-space indentation and keep source comments in English.
- Pass external commands as argument arrays (`vim.fn.system({ ... })` or Plenary `command` plus `args`), not shell-concatenated strings. This preserves argument boundaries.
- Marshal UI work from asynchronous callbacks through `vim.schedule()`. Neovim API and quickfix mutations must not run directly from Plenary job callbacks.
- Report user-facing failures through `util.err()` or `util.warn()` and return early. Synchronous Just calls return output plus a status; structured argument parsing uses explicit `fail`/`all` fields.
- Load optional integrations through `util.try_require()`. Missing optional plugins must remain non-fatal and use an existing fallback or warning. `plenary.job` is the required runtime dependency.
- Configuration is the shared dependency mechanism; modules use direct `require()` calls. There is no dependency-injection container, class hierarchy, promise layer, or external state-management system.
- Preserve cwd-sensitive justfile caching, global fallback semantics, quickfix lifecycle flags, and the one-task-at-a-time guard when changing execution behavior.

## Important Files

- `README.md`: installation, public commands, dependency roles, and documented defaults.
- `lua/just/init.lua`: setup order and command registration.
- `lua/just/config.lua`: authoritative default options and generated justfile template.
- `lua/just/task.lua`: core discovery and execution pipeline; most behavioral changes land here.
- `lua/just/ui.lua`: Telescope, Snacks, and `vim.ui.select` picker behavior.
- `lua/just/util.lua`: notification fallback and optional-module loading.
- `LICENSE`: GNU General Public License v3.

When changing public options or commands, update both the implementation and `README.md` in the same change.

## Runtime/Tooling Preferences

- Required runtime: Neovim with Lua support and a `just` executable available on `PATH`.
- Required plugin dependency: `nvim-lua/plenary.nvim` for asynchronous jobs.
- Optional integrations: `nvim-notify`, `fidget.nvim`, `snacks.nvim`, and `telescope.nvim`.
- The README shows lazy.nvim installation, but the repository does not prescribe a development package manager.
- No minimum Neovim, Lua, Just, or dependency version is declared. Avoid using version-specific APIs without documenting and validating the new requirement.
- No formatter, linter, language server config, package manifest, or CI workflow is checked in. Match surrounding Lua style rather than applying an unconfigured repository-wide formatter.

## Testing & QA

There is no automated test suite, test framework, fixture layout, CI check, coverage tool, or coverage threshold in this repository. Plenary is used for runtime jobs; its presence does not imply a Plenary test harness.

For behavioral changes, manually exercise the affected command in an actual Neovim session with a controlled justfile. Check the observable contract: recipe discovery, argument prompting/keyword expansion, quickfix output, success and failure handling, `:JustStop`, and the single-task guard as applicable. For optional integrations, verify both the selected integration and its missing-plugin path. If automated tests are introduced, the framework, invocation, isolation strategy, and test location must be established explicitly rather than assumed from existing conventions.
