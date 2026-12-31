local M = {}

local default_config = {
    message_limit = 32,                 -- max length of fidget progress message
    open_qf_on_error = false,           -- open quickfix when task fail
    open_qf_on_start = true,            -- open quickfix when task start
    close_qf_on_success = false,        -- close quickfix on success unless focused
    qf_height = 10,
    strip_ansi = true,                  -- clean task output before parsing and display
    qf_auto_scroll = true,              -- follow output only while at the bottom
    jump_to_error = false,              -- prefer the first error in Normal mode
    save_before_run = "none",           -- "none", "current" or "all"
    history_limit = 20,                 -- per directory, in memory only
    recent_first = true,
    remember_args = false,              -- reuse selected values as prompt defaults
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
}

M.config = vim.deepcopy(default_config)

function M.setup(opts)
    local merged = vim.tbl_deep_extend("force", default_config, opts or {})
    -- Loaded modules keep a reference to this table across setup calls.
    for key in pairs(M.config) do M.config[key] = nil end
    for key, value in pairs(merged) do M.config[key] = value end
end

return M
