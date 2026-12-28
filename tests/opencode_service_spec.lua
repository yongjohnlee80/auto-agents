-- Headless tests for auto-agents.opencode_service: an OpenCode agent is started with --standalone
-- when its OpenCode takes it, so it never runs in OpenCode's shared background server under another
-- agent's environment. Run:
--   nvim --headless -u NONE -l tests/opencode_service_spec.lua
--
-- Stand-in OpenCodes are shell scripts on a PATH of their own folder alone: builtins only, and sleep
-- by its full path.
--   [1] an OpenCode whose --help names --standalone gets it; one before it gets nothing
--   [2] unknown refuses, saying why: not found, --help failing, --help hanging past the probe's time
--       (and seen to hang), --version alone answering
--   [3] a failure is never kept: once the same OpenCode answers, the next probe gives the flag
--   [4] each start reads the OpenCode it will run: one shim picking another OpenCode by the folder
--       or by the agent's env, in either order
--   [5] a command that already says --standalone, or names its server with --server, adds nothing
--       and runs no probe
--   [6] the safeguard applies to every configured opencode slot with a command, with a crew setup
--       or without, and to no other kind
--   [7] one binary asked about two flags keeps an answer for each (the Codex safeguard asks the
--       same probe)
--   [8] the command a spawn starts with: an opencode slot's own, then --standalone; a Codex slot's
--       still its --no-daemon; another kind's untouched; unknown gives no command, and why
local script_path = debug.getinfo(1).source:sub(2)
local project_root = vim.fn.fnamemodify(script_path, ":p:h:h")
vim.opt.runtimepath:prepend(project_root)
package.path = project_root .. "/lua/?.lua;" .. project_root .. "/lua/?/init.lua;" .. package.path
vim.o.swapfile = false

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

local os_ = require("auto-agents.opencode_service")
os_.TIMEOUT_MS = 300

-- the two lines of an OpenCode 2 `--help` that name the flag, and one of an OpenCode before it
local NEWER = "  --standalone            Run with a private server instead of the background service"
local OLDER = "  --model string          Model to use, as provider/model"
local SLEEP = vim.fn.exepath("sleep")

local function script(body, name)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local path = dir .. "/" .. (name or "opencode")
  local f = assert(io.open(path, "w"))
  f:write("#!/bin/sh\n" .. body)
  f:close()
  vim.uv.fs_chmod(path, tonumber("755", 8))
  return dir
end

local function opencode(help)
  return script("case \"$1\" in --version) echo 'opencode v0.0.0-test';; --help) printf '%s\\n' '" .. help .. "';; esac\n")
end

-- a folder that exists, as an agent's always does (a spawn in a missing one fails before any probe)
local function folder()
  local d = vim.fn.tempname()
  vim.fn.mkdir(d, "p")
  return d
end

local function argv(dir, cwd, extra_env)
  local env = { PATH = dir }
  for k, v in pairs(extra_env or {}) do env[k] = v end
  return os_.argv({ "opencode" }, env, cwd or folder())
end

do
  local a = argv(opencode(NEWER))
  ok("[1] an OpenCode that takes --standalone gets it", vim.deep_equal(a, { "--standalone" }), vim.inspect(a))
  local b = argv(opencode(OLDER))
  ok("[1] an OpenCode before it gets nothing", vim.deep_equal(b, {}), vim.inspect(b))
  local c = os_.argv({ "opencode", "--model", "provider/model" }, { PATH = opencode(NEWER) }, folder())
  ok("[1] a command with a model gets it too", vim.deep_equal(c, { "--standalone" }), vim.inspect(c))
end

do
  for name, dir in pairs({
    ["not found"] = vim.fn.tempname(),
    ["help fails"] = script("exit 1\n"),
    ["help hangs"] = script("[ \"$1\" = --help ] && exec " .. SLEEP .. " 5\necho opencode v2.0.0\n"),
    ["version only"] = script("[ \"$1\" = --version ] && echo opencode v2.0.0 && exit 0\nexit 2\n"),
  }) do
    local t0 = vim.uv.hrtime()
    local a, why = argv(dir)
    local ms = (vim.uv.hrtime() - t0) / 1e6
    ok("[2] " .. name .. ": refused, naming --standalone and what to do", a == nil and type(why) == "string"
      and why:find("--standalone", 1, true) ~= nil and why:find("start it again", 1, true) ~= nil, tostring(why))
    ok("[2] " .. name .. ": bounded by the probe's time", ms < 3000, ms)
    if name == "help hangs" then
      ok("[2] the hang was a hang (at least the probe's time), not a failure", ms >= os_.TIMEOUT_MS, ms)
    end
  end
end

do
  for name, failing in pairs({ fails = "exit 1", hangs = "exec " .. SLEEP .. " 5" }) do
    local dir = script("[ \"$1\" = --help ] && [ -f \"${0%/*}/broken\" ] && " .. failing .. "\n"
      .. "case \"$1\" in --version) echo opencode v2.0.0;; --help) printf '%s\\n' '" .. NEWER .. "';; esac\n")
    local f = assert(io.open(dir .. "/broken", "w")); f:close()
    local cwd = folder()
    local a = argv(dir, cwd)
    ok("[3] " .. name .. ": refused while its OpenCode can't be read", a == nil)
    os.remove(dir .. "/broken")
    local b = argv(dir, cwd)
    ok("[3] " .. name .. ", then answering: the flag (the failure wasn't kept)", vim.deep_equal(b, { "--standalone" }), vim.inspect(b))
  end
end

do
  local shim = script("if [ -f .opencode-newer ] || [ \"$OPENCODE_PICK\" = newer ]; then v=2.0.0 h='" .. NEWER
    .. "'; else v=1.0.0 h='" .. OLDER .. "'; fi\ncase \"$1\" in --version) echo \"opencode v$v\";; --help) printf '%s\\n' \"$h\";; esac\n")
  local older, newer = vim.fn.tempname(), vim.fn.tempname()
  vim.fn.mkdir(older, "p"); vim.fn.mkdir(newer, "p")
  local f = assert(io.open(newer .. "/.opencode-newer", "w")); f:close()
  for _, c in ipairs({
    { "the older folder", older, nil, {} },
    { "the newer folder", newer, nil, { "--standalone" } },
    { "the older folder again", older, nil, {} },
    { "a profile picking the newer", folder(), { OPENCODE_PICK = "newer" }, { "--standalone" } },
    { "a folder picking none", folder(), nil, {} },
  }) do
    vim.fn.mkdir(c[2], "p")
    local a = argv(shim, c[2], c[3])
    ok("[4] " .. c[1], vim.deep_equal(a, c[4]), vim.inspect(a))
  end
end

do
  local broken = script("exit 1\n")
  local a = os_.argv({ "opencode", "--standalone" }, { PATH = broken }, folder())
  ok("[5] a command with --standalone already adds nothing, no probe", vim.deep_equal(a, {}), vim.inspect(a))
  local b = os_.argv({ "opencode", "--server", "http://localhost:4096" }, { PATH = broken }, folder())
  ok("[5] one that names its server with --server adds nothing", vim.deep_equal(b, {}), vim.inspect(b))
  local c = os_.argv({ "opencode", "--server=http://localhost:4096" }, { PATH = broken }, folder())
  ok("[5] nor one that says --server=URL", vim.deep_equal(c, {}), vim.inspect(c))
  local d = os_.argv({ "opencode", "--model", "provider/model" }, { PATH = broken }, folder())
  ok("[5] a command saying neither is probed (and here refused)", d == nil)
end

do
  local aa = require("auto-agents")
  ok("[6] a configured opencode slot with a command: the safeguard applies",
    aa._opencode_safeguard({ kind = "opencode", configured = true, cmd = { "opencode" } }) == true)
  ok("[6] one with a crew setup's arguments on its command too",
    aa._opencode_safeguard({ kind = "opencode", cmd = { "opencode", "--model", "provider/model" } }) == true)
  ok("[6] a slot that is not configured never", aa._opencode_safeguard({ kind = "opencode", configured = false, cmd = { "opencode" } }) == false)
  ok("[6] a slot with no command never", aa._opencode_safeguard({ kind = "opencode" }) == false
    and aa._opencode_safeguard({ kind = "opencode", cmd = {} }) == false)
  ok("[6] another kind never", aa._opencode_safeguard({ kind = "codex", cmd = { "codex" } }) == false
    and aa._opencode_safeguard({ kind = "generic", cmd = { "opencode" } }) == false)
end

-- [7] one program whose --help names OpenCode's flag and not Codex's: each safeguard gets its own
-- answer, whichever asks first (an answer kept by the binary alone would give the second the first's)
do
  local cd = require("auto-agents.codex_daemon")
  cd.TIMEOUT_MS = 300
  local body = "case \"$1\" in --version) echo 'tool 1.0.0';; --help) printf '%s\\n' '" .. NEWER .. "';; esac\n"
  for _, first in ipairs({ "opencode", "codex" }) do
    local dir = script(body, "tool")
    local cwd = folder()
    local got = {}
    local function ask(which)
      if which == "opencode" then got.opencode = os_.argv({ "tool" }, { PATH = dir }, cwd)
      else got.codex = cd.argv({ "tool" }, { PATH = dir }, cwd) end
    end
    ask(first)
    ask(first == "opencode" and "codex" or "opencode")
    ok("[7] asked " .. first .. " first: --standalone is taken, --no-daemon is not",
      vim.deep_equal(got.opencode, { "--standalone" }) and vim.deep_equal(got.codex, {}), vim.inspect(got))
  end
end

-- [8] the command a spawn starts with (_off_shared_server)
do
  local aa = require("auto-agents")
  local newer = opencode(NEWER)
  local own = { "opencode", "--model", "provider/model" }
  local spec = { kind = "opencode", configured = true, cmd = own }
  local cmd = aa._off_shared_server(spec, nil, nil, { PATH = newer }, folder())
  ok("[8] an opencode slot starts with --standalone after its own arguments",
    vim.deep_equal(cmd, { "opencode", "--model", "provider/model", "--standalone" }), vim.inspect(cmd))
  ok("[8] the slot's own command is left as it was",
    spec.cmd == own and vim.deep_equal(own, { "opencode", "--model", "provider/model" }), vim.inspect(own))
  local setup = { argv = {}, env = {}, server = {}, after = {} }
  local with = aa._off_shared_server(spec, setup, nil, { PATH = newer }, folder())
  ok("[8] with a crew setup too (it gives OpenCode no server of its own)",
    vim.deep_equal(with, { "opencode", "--model", "provider/model", "--standalone" }), vim.inspect(with))
  local said = { kind = "opencode", cmd = { "opencode", "--standalone" } }
  ok("[8] a command that says --standalone starts as it is",
    aa._off_shared_server(said, nil, nil, { PATH = newer }, folder()) == said.cmd)
  local older = { kind = "opencode", cmd = { "opencode" } }
  ok("[8] an OpenCode before the flag starts as it is",
    aa._off_shared_server(older, nil, nil, { PATH = opencode(OLDER) }, folder()) == older.cmd)
  local none, why = aa._off_shared_server({ kind = "opencode", cmd = { "opencode" } }, nil, nil,
    { PATH = script("exit 1\n") }, folder())
  ok("[8] unknown: no command to start with, and why", none == nil and type(why) == "string"
    and why:find("--standalone", 1, true) ~= nil, vim.inspect({ none, why }))
  local codex = script("case \"$1\" in --version) echo 'codex-cli 0.0.0-test';; --help) printf '%s\\n' "
    .. "'      --no-daemon   Run without the shared background server';; esac\n", "codex")
  local c = aa._off_shared_server({ kind = "codex", cmd = { "codex" } }, nil, nil, { PATH = codex }, folder())
  ok("[8] a Codex slot with no crew setup still starts with --no-daemon",
    vim.deep_equal(c, { "codex", "--no-daemon" }), vim.inspect(c))
  local other = { kind = "claude", cmd = { "claude" } }
  ok("[8] another kind's command is its own, and nothing is asked",
    aa._off_shared_server(other, nil, nil, { PATH = script("exit 1\n", "claude") }, folder()) == other.cmd)
end

io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
if fail > 0 then os.exit(1) end
