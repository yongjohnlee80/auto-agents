-- Headless tests for an opencode slot's real start: focus_slot, through the spawn, to the terminal it
-- hands the command to. The safeguard that keeps an OpenCode agent off OpenCode's shared background
-- server (auto-agents.opencode_service) is asked on that path, and its refusal ends the start
-- with nothing left behind. Run:
--   nvim --headless -u NONE -l tests/opencode_spawn_spec.lua
--
-- The terminal is a fake that records the options it is built with; the crew's daemon is a fake
-- session that answers a registration; the editor socket's token is a counter. Everything else is
-- the plugin's own code. Stand-in OpenCodes are shell scripts (tests/opencode_service_spec.lua).
--   [1] a plain opencode slot reaches the terminal with its command and exactly one --standalone,
--       last, and without OpenCode's tabs; it keeps its crew session and its editor token
--   [2] a command behind a launcher (`env FOO=bar opencode`) reaches it with the flag too
--   [3] a command that says --standalone reaches it with that one, not two
--   [4] an OpenCode before the flag reaches it as it is
--   [5] an OpenCode that can't be read: nothing reaches the terminal, the slot has no terminal, the
--       token minted for this start is forgotten, its crew session ends start_failed, and one
--       error names the agent, the flag and what to do
--   [6] once that OpenCode answers, the same slot starts, with the flag
--   [7] one start per slot at a time, to its end: a second focus of the slot while its start is
--       still under way (after its registration) starts nothing, and ends and forgets nothing
--   [8] a start that raises frees the slot: its next start goes through
--   [9] a slot whose command starts a shell: refused as any refusal is, with the shell never run,
--       and so is one whose line says the flag
--  [10] settings for OpenCode's TUI already set that can't be read: refused, the value not shown
--  [11] a generic slot whose command starts opencode gets the flag and no tabs too
--  [12] a command that says --continue, in a folder other OpenCode agents work in: it starts, and one
--       notice names them and --session; alone in its folder, or without the word, there is none
local script_path = debug.getinfo(1).source:sub(2)
local project_root = vim.fn.fnamemodify(script_path, ":p:h:h")
local plugins_root = vim.fn.fnamemodify(project_root, ":h:h")
local core_root = vim.env.AUTO_CORE_ROOT or (plugins_root .. "/auto-core.nvim/main")
if not vim.env.AUTO_CORE_ROOT and vim.fn.isdirectory(core_root) == 0 then
  core_root = plugins_root .. "/auto-core.nvim"
end
local LAZY = vim.fn.expand("~/.local/share/nvim/lazy")
for _, p in ipairs({ project_root, core_root, LAZY .. "/plenary.nvim" }) do
  if vim.fn.isdirectory(p) == 1 then vim.opt.runtimepath:prepend(p) end
end
vim.o.columns = 200
vim.o.lines = 60
vim.o.swapfile = false
vim.o.hidden = true

-- everything a start writes (an instruction file, the agent's folder, a context file) goes under
-- one temporary folder: the working folder, and the user's folders
local work = vim.fn.tempname()
for _, d in ipairs({ "", "/home", "/state", "/data", "/config", "/cache", "/project" }) do vim.fn.mkdir(work .. d, "p") end
vim.env.HOME = work .. "/home"
vim.env.XDG_STATE_HOME = work .. "/state"
vim.env.XDG_DATA_HOME = work .. "/data"
vim.env.XDG_CONFIG_HOME = work .. "/config"
vim.env.XDG_CACHE_HOME = work .. "/cache"
vim.cmd.cd(work .. "/project")

local pass, fail = 0, 0
local function ok(name, cond, detail)
  if cond then
    pass = pass + 1
    io.stdout:write("  PASS  " .. name .. "\n")
  else
    fail = fail + 1
    io.stdout:write("  FAIL  " .. name .. (detail and ("\n        " .. tostring(detail)) or "") .. "\n")
  end
end

-- ── stand-in OpenCodes ──────────────────────────────────────────────────────

-- lines of two real helps: OpenCode 2.5.1's, which names the flag, and 1.19.6's, before it
local NEWER = {
  "USAGE",
  "  opencode <subcommand> [flags] [<directory>]",
  "FLAGS",
  "  --standalone            Run with a private server instead of the background service",
}
local OLDER = {
  "Commands:",
  "  opencode [project]           start opencode tui                                          [default]",
}
local function said(help) return "'" .. table.concat(help, "' '") .. "'" end
local function plays(help)
  return "case \"$1\" in --version) echo 'opencode v0.0.0-test';; --help) printf '%s\\n' " .. said(help) .. ";; esac\n"
end
local function put(dir, name, body)
  vim.fn.mkdir(dir, "p")
  local path = dir .. "/" .. name
  local f = assert(io.open(path, "w"))
  f:write("#!/bin/sh\n" .. body)
  f:close()
  vim.uv.fs_chmod(path, tonumber("755", 8))
  return dir
end
local bin, broken, older = work .. "/bin", work .. "/broken", work .. "/older"
put(bin, "opencode", plays(NEWER))
-- a stand-in for env: NAME=VALUE words exported and the rest run; alone, its own help
put(bin, "env", "case \"$1\" in --version) echo 'env (GNU coreutils) 9.12'; exit 0;; "
  .. "--help) echo 'Usage: env [OPTION]... [-] [NAME=VALUE]... [COMMAND [ARG]...]'; exit 0;; esac\n"
  .. "while [ $# -gt 0 ]; do case \"$1\" in *=*) export \"$1\"; shift;; *) break;; esac; done\n"
  .. "p=\"$1\"; shift; [ -x \"${0%/*}/$p\" ] && exec \"${0%/*}/$p\" \"$@\"; exec \"$p\" \"$@\"\n")
put(broken, "opencode", "exit 1\n")
-- a shell that leaves a mark when run at all (no other shell of this name is used here)
local shell_ran = work .. "/shell-ran"
put(bin, "tcsh", "echo ran >> '" .. shell_ran .. "'\n")
put(older, "opencode", plays(OLDER))
vim.env.PATH = bin .. ":" .. (vim.env.PATH or "")

-- ── fakes ───────────────────────────────────────────────────────────────────

-- the terminal: records the options each one is built with, and shows a buffer of its own
local real_terminal = require("auto-agents.terminal")
local launched = {}
local terminal_fails = false -- the next terminal raises instead of starting
package.loaded["auto-agents.terminal"] = setmetatable({
  resolve_provider = function() return "fake" end,
  new = function(_, opts)
    if terminal_fails then
      terminal_fails = false
      error("the terminal could not start", 0)
    end
    launched[#launched + 1] = vim.deepcopy({ cmd = opts.cmd, cwd = opts.cwd, env = opts.env })
    local buf = vim.api.nvim_create_buf(false, true)
    local alive = true
    return setmetatable({
      start = function(_, winid)
        if winid and vim.api.nvim_win_is_valid(winid) then vim.api.nvim_win_set_buf(winid, buf) end
        return buf
      end,
      is_alive = function() return alive end,
      get_bufnr = function() return buf end,
      kill = function() alive = false end,
    }, { __index = function() return function() end end })
  end,
}, { __index = real_terminal })

local notices = {}
vim.notify = function(msg, level) notices[#notices + 1] = { msg = tostring(msg), level = level } end

local aa = require("auto-agents")
local setup_ok, setup_err = pcall(aa.setup, {
  panel = { side = "right", min_width = 50, max_width = 120, editor_floor = 30, percentage = 0.30, slot_count = 9 },
  agents = { bootstrap = {} },
  kb = {},
  term = { enabled = false },
})
ok("setup returns without error", setup_ok, setup_err)
-- setup takes the roster from the config store (empty under this spec's folders) and drops one given
-- in its options, so the rows go where a loaded store puts them, as the other specs do. Without
-- them every slot is an unconfigured shell and no start comes near the safeguard.
aa.state.config.agents.bootstrap = {
  { slot = 1, name = "one", kind = "opencode" },
  { slot = 2, name = "two", kind = "opencode", cmd = { "env", "FOO=bar", "opencode" } },
  { slot = 3, name = "three", kind = "opencode", cmd = { "opencode", "--model", "provider/model", "--standalone" } },
  -- a path alone would not reach the terminal: a one-word command named as the kind's own is
  -- cleared for the adapter's (agent.sanitize_cmd), and `opencode` on PATH would start instead
  { slot = 4, name = "four", kind = "opencode", cmd = { older .. "/opencode", "--model", "provider/model" } },
  { slot = 5, name = "five", kind = "opencode", cmd = { broken .. "/opencode", "--model", "provider/model" } },
  { slot = 6, name = "six", kind = "opencode" },
  { slot = 7, name = "seven", kind = "opencode" },
  { slot = 8, name = "eight", kind = "opencode", cmd = { "tcsh", "-Ec", "opencode" } },
  { slot = 9, name = "nine", kind = "opencode", cmd = { "tcsh", "-c", "opencode --model provider/model --standalone" } },
  { slot = 10, name = "ten", kind = "opencode" },
  { slot = 11, name = "eleven", kind = "generic", cmd = { "opencode", "--model", "provider/model" } },
  { slot = 12, name = "twelve", kind = "opencode", cmd = { "opencode", "--continue" } },
  { slot = 13, name = "thirteen", kind = "generic", cmd = { "opencode", "-c" } },
  { slot = 14, name = "fourteen", kind = "claude", cmd = { "claude" } },
}
aa.state.config.panel.slot_count = 14
aa.sync_slot_count()
ok("the roster names this spec's fourteen slots", aa.slot_for_name("one") == 1 and aa.slot_for_name("fourteen") == 14,
  vim.inspect(aa.state.config.agents.bootstrap))

-- the crew's daemon: a session that answers, and keeps what it was asked
local crew = require("auto-agents.crew")
local calls, subs, timers = {}, {}, {}
local registered = 0
local answers = {
  ["crew.claim"] = function() return { epoch = 5 } end,
  ["crew.renew"] = function() return {} end,
  ["crew.exit"] = function() return {} end,
  ["crew.release"] = function() return {} end,
  ["crew.register"] = function()
    registered = registered + 1
    return { session = "s" .. registered, profile = "p1" }
  end,
}
local client = {
  can = function() return true end,
  hello = function() return { store_id = "store-1", protocol = 41 } end,
  addr = function() return "/run/autodoc.sock" end,
}
assert(crew.setup({
  session = {
    is_ready = function() return true end,
    client = function() return client end,
    call = function(method, params, cb)
      calls[#calls + 1] = { method = method, params = vim.deepcopy(params) }
      local a = answers[method]
      cb(a and a(params) or nil, nil)
    end,
    workspace_of = function() return nil end,
    primary_workspace = function() return nil end,
    workspace = function() return nil end,
    workspaces = function(cb) cb({}, nil) end,
  },
  events = {
    register_topics = function() end,
    publish = function() end,
    subscribe = function(topic, fn) subs[topic] = fn; return topic end,
    unsubscribe = function(topic) subs[topic] = nil end,
  },
  env = { AUTOVIM_PROJECT = "alpha" }, project_key = "k1", proc = "",
  notify = function(msg) notices[#notices + 1] = { msg = tostring(msg), level = vim.log.levels.WARN } end,
  after = function(_, fn) timers[#timers + 1] = fn end,
  run_step = function() end,
  log = function() end,
  type_once = function() return true end,
  wait = function(_, cond) return cond() end,
}))
subs["autodoc.session:connected"]({})
ok("the crew's scope is held, so a start registers a session", crew.scope() ~= nil)
-- AutoDoc's own setup and plugin are not this spec's: a start gets none, as with an AutoDoc before them
crew.agent_setup = function() return nil, "no AutoDoc in this spec", true end
crew.wake_env = function() return {} end
local function exits()
  local out = {}
  for _, c in ipairs(calls) do if c.method == "crew.exit" then out[#out + 1] = c end end
  return out
end

-- the editor socket's token: a counter, and what was forgotten
local es = require("auto-agents.editor_socket")
local minted, forgotten = {}, {}
es.agent_env = function(agent)
  local token = "token-" .. (#minted + 1)
  minted[#minted + 1] = { agent = agent, token = token }
  return { AUTODOC_EDITOR = work .. "/editor.sock", AUTODOC_EDITOR_TOKEN = token, AUTODOC_AGENT = agent }
end
es.credential_env = function() return nil end
es.forget = function(agent, token) forgotten[#forgotten + 1] = { agent = agent, token = token } end

local function flags(cmd)
  local n = 0
  for _, a in ipairs(cmd or {}) do if a == "--standalone" then n = n + 1 end end
  return n
end
local function starts_with(cmd, words)
  for i, w in ipairs(words) do if (cmd or {})[i] ~= w then return false end end
  return true
end
local function seen() return vim.inspect({ launched = launched, notices = notices }) end
-- focus starts a slot as a keypress does; a start that raises is a failure counted, not an abort
local function focus(slot)
  local fine, err = pcall(aa.focus_slot, slot)
  ok(("slot %d: the start returns without raising"):format(slot), fine, err)
end

-- [1] a plain opencode slot (focus_slot opens the panel)
do
  focus(1)
  ok("[1] the panel is open", aa.state.panel_winid ~= nil and vim.api.nvim_win_is_valid(aa.state.panel_winid))
  local cmd = launched[1] and launched[1].cmd
  ok("[1] a plain opencode slot reaches the terminal", #launched == 1 and starts_with(cmd, { "opencode" }), seen())
  ok("[1] with exactly one --standalone, last", flags(cmd) == 1 and cmd[#cmd] == "--standalone", vim.inspect(cmd))
  local tabs = launched[1] and (launched[1].env or {}).OPENCODE_CLI_CONFIG_CONTENT
  ok("[1] and without OpenCode's tabs", tabs ~= nil and vim.deep_equal(vim.json.decode(tabs), { tabs = { mode = "off" } }), tabs)
  ok("[1] the slot has its terminal", aa.state.slot_terminals[1] ~= nil and aa.state.slot_terminals[1]:is_alive())
  ok("[1] it keeps its crew session and its editor token", registered == 1 and #exits() == 0 and #forgotten == 0
    and #minted == 1 and minted[1].agent == "one", vim.inspect({ registered = registered, exits = exits(), forgotten = forgotten, minted = minted }))
end

-- [2] a command behind a launcher
do
  focus(2)
  local cmd = launched[2] and launched[2].cmd
  ok("[2] a command behind a launcher reaches the terminal as it was written",
    #launched == 2 and starts_with(cmd, { "env", "FOO=bar", "opencode" }), seen())
  ok("[2] with exactly one --standalone, last", flags(cmd) == 1 and cmd[#cmd] == "--standalone", vim.inspect(cmd))
end

-- [3] a command that says --standalone
do
  focus(3)
  local cmd = launched[3] and launched[3].cmd
  ok("[3] a command that says --standalone reaches the terminal with that one, not two",
    #launched == 3 and starts_with(cmd, { "opencode", "--model", "provider/model", "--standalone" }) and flags(cmd) == 1, seen())
end

-- [4] an OpenCode before the flag
do
  focus(4)
  local cmd = launched[4] and launched[4].cmd
  ok("[4] an OpenCode before the flag reaches the terminal as it is",
    #launched == 4 and starts_with(cmd, { older .. "/opencode", "--model", "provider/model" }) and #cmd == 3 and flags(cmd) == 0, seen())
  ok("[4] four starts, four sessions, none ended, no token forgotten",
    registered == 4 and #exits() == 0 and #forgotten == 0, vim.inspect({ registered = registered, exits = exits(), forgotten = forgotten }))
end

-- [5] an OpenCode that can't be read
do
  local before = #notices
  focus(5)
  ok("[5] an OpenCode that can't be read: nothing reaches the terminal", #launched == 4, seen())
  ok("[5] the slot has no terminal", aa.state.slot_terminals[5] == nil)
  local mine = minted[#minted]
  ok("[5] a token was minted for this start, and that one is forgotten",
    #minted == 5 and mine.agent == "five" and #forgotten == 1 and forgotten[1].agent == "five"
      and forgotten[1].token == mine.token, vim.inspect({ minted = minted, forgotten = forgotten }))
  local ex = exits()
  ok("[5] its crew session ends start_failed, once",
    registered == 5 and #ex == 1 and ex[1].params[5] == "start_failed", vim.inspect({ registered = registered, exits = ex }))
  local errors = {}
  for i = before + 1, #notices do
    if notices[i].level == vim.log.levels.ERROR then errors[#errors + 1] = notices[i].msg end
  end
  ok("[5] one error names the agent, the flag and what to do",
    #errors == 1 and errors[1]:find("five did not start", 1, true) ~= nil and errors[1]:find("--standalone", 1, true) ~= nil
      and errors[1]:find("put --standalone in its command", 1, true) ~= nil, vim.inspect(errors))
end

-- [6] once that OpenCode answers, the same slot starts
do
  put(broken, "opencode", plays(NEWER))
  focus(5)
  local cmd = launched[5] and launched[5].cmd
  ok("[6] once its OpenCode answers, the same slot starts, with the flag",
    #launched == 5 and starts_with(cmd, { broken .. "/opencode", "--model", "provider/model" }) and flags(cmd) == 1
      and cmd[#cmd] == "--standalone", seen())
  ok("[6] under a new session and token, and nothing more is ended or forgotten",
    registered == 6 and #exits() == 1 and #forgotten == 1 and #minted == 6, vim.inspect({ registered = registered, exits = exits(), forgotten = forgotten, minted = minted }))
end

-- [7] one start per slot at a time, to its end. A start waits more than once, and other work runs
-- during a wait: here the slot is focused again from inside the minting of its token, which comes
-- after its registration.
do
  local again = {}
  local mint = es.agent_env
  es.agent_env = function(agent, ...)
    if agent == "six" and not again.done then
      again.done = true
      again.fine, again.err = pcall(aa.focus_slot, 6)
      again.launched, again.registered = #launched, registered
    end
    return mint(agent, ...)
  end
  local l0, r0, m0, e0, f0 = #launched, registered, #minted, #exits(), #forgotten
  focus(6)
  es.agent_env = mint
  ok("[7] a second focus of the slot during its start returns without raising, and starts nothing",
    again.done == true and again.fine == true and again.launched == l0 and again.registered == r0 + 1, vim.inspect(again))
  ok("[7] the slot starts once: one terminal, one session, one token",
    #launched == l0 + 1 and registered == r0 + 1 and #minted == m0 + 1,
    vim.inspect({ launched = #launched - l0, registered = registered - r0, minted = #minted - m0 }))
  ok("[7] its session is not ended and its token is not forgotten", #exits() == e0 and #forgotten == f0,
    vim.inspect({ exits = exits(), forgotten = forgotten }))
  local cmd = launched[#launched] and launched[#launched].cmd
  ok("[7] and it reaches the terminal with the flag", flags(cmd) == 1 and cmd[#cmd] == "--standalone", vim.inspect(cmd))
  focus(6)
  ok("[7] once started, a focus finds its terminal and starts nothing more", #launched == l0 + 1 and registered == r0 + 1,
    vim.inspect({ launched = #launched - l0, registered = registered - r0 }))
end

-- [8] a start that raises frees the slot
do
  local l0 = #launched
  terminal_fails = true
  pcall(aa.focus_slot, 7)
  ok("[8] a start whose terminal raises leaves the slot without one", #launched == l0 and aa.state.slot_terminals[7] == nil, seen())
  focus(7)
  local cmd = launched[#launched] and launched[#launched].cmd
  ok("[8] and its next start goes through, with the flag",
    #launched == l0 + 1 and aa.state.slot_terminals[7] ~= nil and flags(cmd) == 1 and cmd[#cmd] == "--standalone", seen())
end

-- [9] a slot whose command starts a shell
do
  local l0, m0, f0, e0, before = #launched, #minted, #forgotten, #exits(), #notices
  focus(8)
  ok("[9] a shell's command: nothing reaches the terminal, and the slot has none",
    #launched == l0 and aa.state.slot_terminals[8] == nil, seen())
  local mine = minted[#minted]
  ok("[9] the token minted for it is forgotten, and its crew session ends start_failed",
    #minted == m0 + 1 and #forgotten == f0 + 1 and forgotten[#forgotten].token == mine.token
      and #exits() == e0 + 1 and exits()[#exits()].params[5] == "start_failed",
    vim.inspect({ minted = #minted - m0, forgotten = forgotten, exits = exits() }))
  local errors = {}
  for i = before + 1, #notices do
    if notices[i].level == vim.log.levels.ERROR then errors[#errors + 1] = notices[i].msg end
  end
  ok("[9] one error names the agent, the flag and that the command takes no shell",
    #errors == 1 and errors[1]:find("eight did not start", 1, true) ~= nil and errors[1]:find("--standalone", 1, true) ~= nil
      and errors[1]:find("with no shell", 1, true) ~= nil, vim.inspect(errors))
  ok("[9] and the shell was never run to find out", vim.uv.fs_stat(shell_ran) == nil)
  focus(9)
  ok("[9] a shell handed a line that says the flag is refused all the same: nothing reaches the terminal",
    #launched == l0 and aa.state.slot_terminals[9] == nil, seen())
  ok("[9] and its shell was not run to find out either", vim.uv.fs_stat(shell_ran) == nil)
end

-- [10] settings for OpenCode's TUI that can't be read
do
  local TABS = "OPENCODE_CLI_CONFIG_CONTENT"
  local l0, e0, before = #launched, #exits(), #notices
  vim.env[TABS] = "private"
  focus(10)
  ok("[10] settings that can't be read: nothing reaches the terminal, and the slot has none",
    #launched == l0 and aa.state.slot_terminals[10] == nil, seen())
  ok("[10] its crew session ends start_failed", #exits() == e0 + 1 and exits()[#exits()].params[5] == "start_failed")
  local errors = {}
  for i = before + 1, #notices do
    if notices[i].level == vim.log.levels.ERROR then errors[#errors + 1] = notices[i].msg end
  end
  ok("[10] one error names the agent and the variable, and not its value", #errors == 1 and errors[1]:find("ten did not start", 1, true) ~= nil
    and errors[1]:find(TABS, 1, true) ~= nil and errors[1]:find("private", 1, true) == nil, vim.inspect(errors))
  vim.env[TABS] = nil
  focus(10)
  ok("[10] once they can be, it starts", #launched == l0 + 1 and aa.state.slot_terminals[10] ~= nil, seen())
end

-- [11] a generic slot whose command starts opencode
do
  local l0 = #launched
  focus(11)
  local l = launched[#launched]
  ok("[11] a generic slot that starts opencode: with exactly one --standalone, last",
    #launched == l0 + 1 and flags(l.cmd) == 1 and l.cmd[#l.cmd] == "--standalone", seen())
  local tabs = l and (l.env or {}).OPENCODE_CLI_CONFIG_CONTENT
  ok("[11] and without OpenCode's tabs", tabs ~= nil and vim.deep_equal(vim.json.decode(tabs), { tabs = { mode = "off" } }), tabs)
end

-- [12] a command that says --continue
do
  local grants = require("auto-agents.resources.grants")
  local own, link = work .. "/own", work .. "/link"
  vim.fn.mkdir(own, "p")
  vim.uv.fs_symlink(own, link)
  local folder = grants.cwd_for
  local folders = { [13] = own }
  local rows = aa.state.config.agents.bootstrap
  rows[8].cmd, rows[9].cmd = nil, nil -- a shell's line shows no folder: [12]'s own cells say when that is so
  grants.cwd_for = function(slot) return folders[slot] or folder(slot) end
  -- told starts a slot and answers what the user is told of --continue
  local function told(slot)
    local l0, before, out = #launched, #notices, {}
    focus(slot)
    ok(("[12] slot %d starts"):format(slot), #launched == l0 + 1, seen())
    for i = before + 1, #notices do
      if notices[i].msg:find("--continue", 1, true) then out[#out + 1] = notices[i] end
    end
    return out
  end
  local function again(slot) aa.state.slot_terminals[slot]:kill() end
  ok("[12] no start before this one was told of it", not vim.iter(notices):any(function(n) return n.msg:find("--continue", 1, true) ~= nil end), vim.inspect(notices))
  local t = told(12)
  local msg = t[1] and t[1].msg or ""
  ok("[12] --continue among other OpenCode agents: one notice, a warning, in one line",
    #t == 1 and t[1].level == vim.log.levels.WARN and not msg:find("\n", 1, true), vim.inspect(t))
  ok("[12] it names the agent, the others of its folder, a generic one too, and --session",
    vim.startswith(msg, "twelve: ") and msg:find("one, two, ", 1, true) ~= nil and msg:find("eleven", 1, true) ~= nil
      and msg:find("--session <id>", 1, true) ~= nil, msg)
  ok("[12] and neither itself, nor an OpenCode of another folder, nor an agent of another kind",
    msg:find("twelve", 2, true) == nil and msg:find("thirteen", 1, true) == nil and msg:find("fourteen", 1, true) == nil, msg)
  ok("[12] alone in its folder: no notice", #told(13) == 0, vim.inspect(notices))
  -- one() is slot 13 started again, and the one notice it gives
  local function one()
    again(13)
    t = told(13)
    return #t == 1 and t[1].msg or vim.inspect(t)
  end
  folders[1] = link -- its grant changes while it runs
  again(13)
  ok("[12] an agent that runs is where it was started: not in the folder its grant names now", #told(13) == 0, vim.inspect(notices))
  again(12)
  t = told(12)
  ok("[12] and still among those of the folder it was started in", #t == 1 and t[1].msg:find("that of one, ", 1, true) ~= nil, vim.inspect(t))
  again(1)
  focus(1)
  msg = one()
  ok("[12] started again it is in the other, by a link to the same folder too: -c is --continue",
    vim.startswith(msg, "thirteen: ") and msg:find("that of one.", 1, true) ~= nil, msg)
  again(1) -- and it runs no more
  ok("[12] an agent that doesn't run counts where it would start", one():find("that of one.", 1, true) ~= nil)
  folders[1] = nil
  rows[1].cmd = { "opencode", "--model", "provider/model", own }
  ok("[12] an agent whose command names this folder counts, wherever its terminal starts", one():find("that of one.", 1, true) ~= nil)
  rows[1].cmd = { "opencode", "--odd", own }
  msg = one()
  ok("[12] one whose folder can't be told is not named", msg:find("may be that of another OpenCode agent.", 1, true) ~= nil, msg)
  rows[1].cmd = nil
  rows[13].cmd = { "opencode", "-c", work .. "/project" }
  msg = one()
  ok("[12] its own folder is the one its command names", msg:find("that of one, two, ", 1, true) ~= nil, msg)
  rows[13].cmd = { "opencode", "-c", "--odd", own }
  msg = one()
  ok("[12] and when that can't be told, nobody is named", msg:find("may be that of another OpenCode agent.", 1, true) ~= nil, msg)
  rows[13].cmd = { "opencode", "-c" }
  grants.cwd_for = folder
end

vim.fn.delete(work, "rf")
io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
if fail > 0 then os.exit(1) end
