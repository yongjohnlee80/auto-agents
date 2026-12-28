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
--   [9] the help read is the one of the OpenCode the command runs: through a launcher before the
--       word named opencode (`env FOO=bar opencode`), kept by the launcher's words too; a help that
--       isn't OpenCode's (a launcher's own, an empty one, another tool's) is refused, saying what
--       to do, never taken for an OpenCode before the flag
--  [10] a command that ends its options with -- can't take the flag after it: refused with an
--       OpenCode that takes the flag, started as it is with one before it; a launcher's own -- is
--       not OpenCode's
-- (tests/opencode_spawn_spec.lua drives a slot's real start through the safeguard.)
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

-- lines of two real helps, as each OpenCode prints them: 2.5.1's, which names the flag, and
-- 1.19.6's, the last before the shared server
local NEWER = {
  "USAGE",
  "  opencode <subcommand> [flags] [<directory>]",
  "FLAGS",
  "  --standalone            Run with a private server instead of the background service",
  "  --server string         Connect to a server URL instead of the background service",
}
local OLDER = {
  "Commands:",
  "  opencode [project]           start opencode tui                                          [default]",
  "Options:",
  "  -m, --model         model to use in the format of provider/model                          [string]",
}
local SLEEP = vim.fn.exepath("sleep")

-- said is a help's lines as sh words, for printf '%s\n'
local function said(help) return "'" .. table.concat(help, "' '") .. "'" end

-- put writes a stand-in named name into dir
local function put(dir, name, body)
  vim.fn.mkdir(dir, "p")
  local path = dir .. "/" .. name
  local f = assert(io.open(path, "w"))
  f:write("#!/bin/sh\n" .. body)
  f:close()
  vim.uv.fs_chmod(path, tonumber("755", 8))
  return dir
end

local function script(body, name)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  return put(dir, name or "opencode", body)
end

-- plays is a stand-in OpenCode's body: its --version line and help
local function plays(help)
  return "case \"$1\" in --version) echo 'opencode v0.0.0-test';; --help) printf '%s\\n' " .. said(help) .. ";; esac\n"
end

local function opencode(help) return script(plays(help)) end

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
      .. "case \"$1\" in --version) echo opencode v2.0.0;; --help) printf '%s\\n' " .. said(NEWER) .. ";; esac\n")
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
  local shim = script("if [ -f .opencode-newer ] || [ \"$OPENCODE_PICK\" = newer ]; then v=2.0.0; else v=1.0.0; fi\n"
    .. "case \"$1\" in --version) echo \"opencode v$v\";; --help) if [ $v = 2.0.0 ]; then printf '%s\\n' " .. said(NEWER)
    .. "; else printf '%s\\n' " .. said(OLDER) .. "; fi;; esac\n")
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
  local body = "case \"$1\" in --version) echo 'tool 1.0.0';; --help) printf '%s\\n' " .. said(NEWER) .. ";; esac\n"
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

-- [9] the help read is the one of the OpenCode the command runs
do
  -- a stand-in for env: its own --version and --help, else NAME=VALUE words exported and the rest run
  local ENV = "case \"$1\" in --version) echo 'env (GNU coreutils) 9.12'; exit 0;; "
    .. "--help) echo 'Usage: env [OPTION]... [-] [NAME=VALUE]... [COMMAND [ARG]...]'; exit 0;; esac\n"
    .. "while [ $# -gt 0 ]; do case \"$1\" in *=*) export \"$1\"; shift;; *) break;; esac; done\n"
    .. "p=\"$1\"; shift; case \"$p\" in /*) exec \"$p\" \"$@\";; *) exec \"${0%/*}/$p\" \"$@\";; esac\n"
  -- an OpenCode of one --version line whose help is the newer one only where FOO=bar reached it
  local PICKED = "case \"$1\" in --version) echo 'opencode v0.0.0-test';; --help) if [ \"$FOO\" = bar ]; then printf '%s\\n' "
    .. said(NEWER) .. "; else printf '%s\\n' " .. said(OLDER) .. "; fi;; esac\n"
  for _, order in ipairs({ { "bar", "other" }, { "other", "bar" } }) do
    local dir = put(script(ENV, "env"), "opencode", PICKED)
    local cwd = folder()
    local got = {}
    for _, foo in ipairs(order) do
      got[foo] = os_.argv({ "env", "FOO=" .. foo, "opencode" }, { PATH = dir }, cwd)
    end
    ok("[9] a command behind a launcher is read through it (env FOO=bar opencode), asked " .. order[1] .. " first",
      vim.deep_equal(got.bar, { "--standalone" }), vim.inspect(got))
    ok("[9] and kept by the launcher's words: the same launcher with other words is read again, asked " .. order[1] .. " first",
      vim.deep_equal(got.other, {}), vim.inspect(got))
  end

  local dir = put(put(script(ENV, "env"), "oc", plays(NEWER)), "my-oc", "exec \"${0%/*}/oc\" \"$@\"\n")
  local a, why = os_.argv({ "env", "FOO=bar", "oc" }, { PATH = dir }, folder())
  ok("[9] a launcher whose help isn't OpenCode's is refused, never taken for an OpenCode before the flag",
    a == nil and type(why) == "string" and why:find("doesn't read as OpenCode's", 1, true) ~= nil, vim.inspect({ a, why }))
  ok("[9] the refusal names the launcher it read and what to do",
    type(why) == "string" and why:find("`env --help`", 1, true) ~= nil
      and why:find("put --standalone in its command", 1, true) ~= nil
      and why:find("start the command with opencode itself", 1, true) ~= nil, tostring(why))
  local b = os_.argv({ "env", "FOO=bar", "oc", "--standalone" }, { PATH = script("exit 1\n", "env") }, folder())
  ok("[9] the same command saying --standalone starts as it is, and nothing is run", vim.deep_equal(b, {}), vim.inspect(b))
  local c = os_.argv({ "my-oc" }, { PATH = dir }, folder())
  ok("[9] a launcher of another name that passes its arguments on is read as the OpenCode it runs",
    vim.deep_equal(c, { "--standalone" }), vim.inspect(c))
  local d = os_.argv({ dir .. "/oc" }, { PATH = "" }, folder())
  ok("[9] a path to an OpenCode of another name too", vim.deep_equal(d, { "--standalone" }), vim.inspect(d))
  local e = os_.argv({ "env", "FOO=bar", put(vim.fn.tempname() .. "-elsewhere", "opencode", PICKED) .. "/opencode", "--model", "provider/model" },
    { PATH = dir }, folder())
  ok("[9] behind a launcher, a path to opencode is the word named opencode", vim.deep_equal(e, { "--standalone" }), vim.inspect(e))

  for name, body in pairs({
    ["a help that says nothing"] = "[ \"$1\" = --version ] && echo 'opencode v2.0.0'\nexit 0\n",
    ["another tool's help that names the flag"] = "case \"$1\" in --version) echo 'tool 1.0.0';; --help) echo '  --standalone   keep to itself';; esac\n",
  }) do
    local n, nwhy = os_.argv({ "opencode" }, { PATH = script(body) }, folder())
    ok("[9] " .. name .. " is refused", n == nil and type(nwhy) == "string"
      and nwhy:find("doesn't read as OpenCode's", 1, true) ~= nil, vim.inspect({ n, nwhy }))
  end
end

-- [10] a command that ends its options with --
do
  local newer, older = opencode(NEWER), opencode(OLDER)
  local a, why = os_.argv({ "opencode", "--", "project" }, { PATH = newer }, folder())
  ok("[10] with an OpenCode that takes the flag: refused, saying to put it before the --",
    a == nil and type(why) == "string" and why:find("put --standalone before the --", 1, true) ~= nil, vim.inspect({ a, why }))
  local b = os_.argv({ "opencode", "--", "project" }, { PATH = older }, folder())
  ok("[10] with an OpenCode before the flag: started as it is", vim.deep_equal(b, {}), vim.inspect(b))
  local c = os_.argv({ "opencode", "--", "--standalone" }, { PATH = newer }, folder())
  ok("[10] a --standalone after the -- is no option: refused all the same", c == nil, vim.inspect(c))
  local d = os_.argv({ "opencode", "--standalone", "--", "project" }, { PATH = script("exit 1\n") }, folder())
  ok("[10] a --standalone before the -- starts as it is, and nothing is run", vim.deep_equal(d, {}), vim.inspect(d))
  local e = os_.argv({ "opencode", "--standalone=true" }, { PATH = script("exit 1\n") }, folder())
  ok("[10] --standalone=true is the flag too", vim.deep_equal(e, {}), vim.inspect(e))
  -- a launcher that takes a -- before the command it runs
  local run = put(opencode(NEWER), "run", "[ \"$1\" = -- ] && shift\np=\"$1\"; shift; exec \"${0%/*}/$p\" \"$@\"\n")
  local f = os_.argv({ "run", "--", "opencode" }, { PATH = run }, folder())
  ok("[10] a launcher's own -- before opencode is not the end of OpenCode's options",
    vim.deep_equal(f, { "--standalone" }), vim.inspect(f))
end

io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
if fail > 0 then os.exit(1) end
