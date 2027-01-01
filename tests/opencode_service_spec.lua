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
--       or by the agent's env, in either order; and a wrapper whose --version line is the same
--       whichever it picks, so nothing but its help tells the two apart
--   [5] a command that already says --standalone, or names its server with --server, adds nothing
--       and runs no probe
--   [6] the safeguard applies to every configured opencode slot with a command, with a crew setup
--       or without, to a generic one whose command starts opencode, and to no other kind
--   [7] one binary asked about two flags answers each (the Codex safeguard asks the same probe)
--   [8] the command a spawn starts with: an opencode slot's own, then --standalone; a Codex slot's
--       still its --no-daemon; another kind's untouched; unknown gives no command, and why
--   [9] the help read is the one of the OpenCode the command runs: through `env NAME=value`
--       before the program, each start through its own words; a program of another name is an OpenCode
--       when its help reads as OpenCode's, and is asked even when the command says the flag; a
--       help that isn't OpenCode's (another launcher's own, an empty one, another tool's) is
--       refused, saying what to do, never taken for an OpenCode before the flag
--  [10] a command that ends its options with -- can't take the flag after it: refused with an
--       OpenCode that takes the flag, started as it is with one before it; a launcher's own --
--       (mise exec's) is not OpenCode's
--  [11] a command that starts a shell is refused whatever its line says, and nothing is run to
--       judge it: no shell, no launcher, no OpenCode. A shell under another name is asked, and
--       refused by its help, even with the flag after the word opencode
--  [12] a help is OpenCode's own only by its command's line: a wrapper's help that mentions
--       opencode is refused, never taken for an OpenCode before the flag; the flag counts as a line
--       of its own, not in a sentence
--  [13] where the program stands: the first word, or after `env NAME=value…` or `mise exec tool…
--       --`. A launcher in any other form, and any other launcher, is read as the program and
--       refused by its help, whatever the words behind it say, and what stands behind it is
--       never run; after opencode itself every word is its own
--  [14] a refusal names what was read by its first and last words: an environment value given
--       inline is never in the message, nor is a NAME=value that starts a command
--  [15] no help is kept: after an empty help or another program's, each with exit 0, the same
--       OpenCode of the same version answering with its own help gets the flag at the next start;
--       and a binary the Codex safeguard asked first is read again when asked as an OpenCode
--  [16] an agent's tabs are off, whatever a value already set says of them; the rest of that value is
--       kept, and one that can't be read gives nil, and a why that doesn't show it
--  [17] a command that goes on with its folder's newest conversation (--continue), by OpenCode's options alone
--  [18] the folder a command works in: where it starts, or the directory it names; none when that can't be told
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
-- 1.19.6's, the last before the shared server (0.15.31 and 1.0.0 print the same command's line,
-- narrower)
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

-- a stand-in for env: its own --version and --help, else NAME=VALUE words exported and the rest run
local ENV = "case \"$1\" in --version) echo 'env (GNU coreutils) 9.12'; exit 0;; "
  .. "--help) echo 'Usage: env [OPTION]... [-] [NAME=VALUE]... [COMMAND [ARG]...]'; exit 0;; esac\n"
  .. "while [ $# -gt 0 ]; do case \"$1\" in *=*) export \"$1\"; shift;; *) break;; esac; done\n"
  .. "p=\"$1\"; shift; case \"$p\" in /*) exec \"$p\" \"$@\";; *) exec \"${0%/*}/$p\" \"$@\";; esac\n"
-- a stand-in for mise: before a -- its --version and --help are its own; else the words after the
-- -- are run (`mise exec TOOL... -- COMMAND [ARG]...`)
local MISE = "for a in \"$@\"; do case \"$a\" in --) break;; --version) echo 'mise 2026.1.0'; exit 0;; "
  .. "--help) echo 'Usage: mise exec [TOOL@VERSION]... [-- COMMAND]...'; exit 0;; esac; done\n"
  .. "while [ $# -gt 0 ] && [ \"$1\" != -- ]; do shift; done; shift\np=\"$1\"; shift; exec \"${0%/*}/$p\" \"$@\"\n"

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
      and why:find("--standalone", 1, true) ~= nil and why:find("start it again, or put --standalone in its command", 1, true) ~= nil, tostring(why))
    ok("[2] " .. name .. ": bounded by the probe's time", ms < 3000, ms)
    if name == "help hangs" then
      -- the loop's timer counts whole milliseconds from its own clock, so it can end a hair early by ours
      ok("[2] the hang was a hang (the probe's time, to within the timer's grain), not a failure", ms >= os_.TIMEOUT_MS - 5, ms)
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

  -- a wrapper that answers --version itself, with one line, and picks its OpenCode by the folder or
  -- the environment: nothing it prints but the help says which one a start runs
  local function steady()
    return script("if [ -f .opencode-newer ] || [ \"$OPENCODE_PICK\" = newer ]; then v=2; else v=1; fi\n"
      .. "case \"$1\" in --version) echo 'opencode-wrapper 1.0.0';; --help) if [ $v = 2 ]; then printf '%s\\n' " .. said(NEWER)
      .. "; else printf '%s\\n' " .. said(OLDER) .. "; fi;; esac\n")
  end
  for _, first in ipairs({ "older", "newer" }) do
    local dir, got = steady(), {}
    for _, which in ipairs(first == "older" and { "older", "newer" } or { "newer", "older" }) do
      got[which] = argv(dir, which == "older" and older or newer)
    end
    ok("[4] a wrapper of one version line that picks by the folder, asked in the " .. first .. " folder first: each start reads its own",
      vim.deep_equal(got.older, {}) and vim.deep_equal(got.newer, { "--standalone" }), vim.inspect(got))
    local wdir, cwd, env = steady(), folder(), {}
    for _, which in ipairs(first == "older" and { "older", "newer" } or { "newer", "older" }) do
      env[which] = argv(wdir, cwd, which == "newer" and { OPENCODE_PICK = "newer" } or nil)
    end
    ok("[4] a wrapper of one version line that picks by the agent's env, asked " .. first .. " first: each start reads its own",
      vim.deep_equal(env.older, {}) and vim.deep_equal(env.newer, { "--standalone" }), vim.inspect(env))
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
  local p = os_.argv({ broken .. "/opencode", "--standalone" }, { PATH = "" }, folder())
  ok("[5] a path to opencode that says --standalone adds nothing, no probe", vim.deep_equal(p, {}), vim.inspect(p))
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
    and aa._opencode_safeguard({ kind = "generic", cmd = { "aider" } }) == false)
  for _, cmd in ipairs({ { "opencode" }, { "/usr/bin/opencode", "--model", "x" }, { "env", "A=b", "opencode" }, { "mise", "exec", "opencode", "--", "opencode" } }) do
    ok("[6] a generic slot that starts opencode too: " .. table.concat(cmd, " "), aa._opencode_safeguard({ kind = "generic", cmd = cmd }) == true)
  end
  ok("[6] one that only names it among its words never",
    aa._opencode_safeguard({ kind = "generic", cmd = { "aider", "opencode" } }) == false)
end

-- [16] no tabs
do
  local function off(v) return os_.without_tabs({ [os_.TABS_ENV] = v }) end
  local function same(got, want) return got ~= nil and vim.deep_equal(vim.json.decode(got), want) end
  ok("[16] nothing set", same(os_.without_tabs({}), { tabs = { mode = "off" } }))
  ok("[16] an empty value, and an empty object", same(off(""), { tabs = { mode = "off" } }) and same(off("{}"), { tabs = { mode = "off" } }))
  ok("[16] an empty tabs object", same(off('{"tabs":{}}'), { tabs = { mode = "off" } }))
  ok("[16] the rest is kept", same(off('{"theme":{"name":"x"},"tabs":{"mode":"on","layout":"vertical"}}'),
    { theme = { name = "x" }, tabs = { mode = "off", layout = "vertical" } }))
  vim.env[os_.TABS_ENV] = '{"animations":false}'
  ok("[16] Neovim's own value, where the agent's env has none", same(os_.without_tabs(nil), { animations = false, tabs = { mode = "off" } }))
  ok("[16] the agent's comes first", same(off('{"animations":true}'), { animations = true, tabs = { mode = "off" } }))
  vim.env[os_.TABS_ENV] = nil
  for _, bad in ipairs({ "private", '["private"]', "[]", "null", '{} "private"', '{"tabs":"private"}', '{"tabs":["private"]}', '{"tabs":[]}' }) do
    local v, why = off(bad)
    ok("[16] refused: " .. bad, v == nil and type(why) == "string" and why:find(os_.TABS_ENV, 1, true) ~= nil and not why:find("private", 1, true), why)
  end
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
    ok("[9] and the same launcher with other words is read through those, asked " .. order[1] .. " first",
      vim.deep_equal(got.other, {}), vim.inspect(got))
  end

  -- a program of another name: an OpenCode by its help
  local dir = put(put(script(ENV, "env"), "oc", plays(NEWER)), "my-oc", "exec \"${0%/*}/oc\" \"$@\"\n")
  local a = os_.argv({ "env", "FOO=bar", "oc" }, { PATH = dir }, folder())
  ok("[9] a program of another name behind env is read through it: an OpenCode by its help, given the flag",
    vim.deep_equal(a, { "--standalone" }), vim.inspect(a))
  local a2 = os_.argv({ "env", "FOO=bar", "oc", "--standalone" }, { PATH = dir }, folder())
  ok("[9] the same command saying --standalone adds nothing", vim.deep_equal(a2, {}), vim.inspect(a2))
  local unread = put(script("exit 1\n", "env"), "oc", plays(NEWER))
  local a3, a3why = os_.argv({ "env", "FOO=bar", "oc", "--standalone" }, { PATH = unread }, folder())
  ok("[9] but a program of another name is asked even then: one that can't be read is refused, saying how to start it",
    a3 == nil and type(a3why) == "string" and a3why:find("start it again, or start the command with opencode itself", 1, true) ~= nil,
    vim.inspect({ a3, a3why }))
  local b = os_.argv({ "env", "FOO=bar", "opencode", "--standalone" }, { PATH = script("exit 1\n", "env") }, folder())
  ok("[9] a program named opencode whose words say --standalone starts as it is, and nothing is run",
    vim.deep_equal(b, {}), vim.inspect(b))
  local c = os_.argv({ "my-oc" }, { PATH = dir }, folder())
  ok("[9] a launcher of another name that passes its arguments on is read as the OpenCode it runs",
    vim.deep_equal(c, { "--standalone" }), vim.inspect(c))
  local d = os_.argv({ dir .. "/oc" }, { PATH = "" }, folder())
  ok("[9] a path to an OpenCode of another name too", vim.deep_equal(d, { "--standalone" }), vim.inspect(d))
  local e = os_.argv({ "env", "FOO=bar", put(vim.fn.tempname() .. "-elsewhere", "opencode", PICKED) .. "/opencode", "--model", "provider/model" },
    { PATH = dir }, folder())
  ok("[9] behind a launcher, a path to opencode is the word named opencode", vim.deep_equal(e, { "--standalone" }), vim.inspect(e))

  -- another launcher: its help is its own, and it is the one asked
  local runner = put(opencode(NEWER), "runner", "case \"$1\" in --version) echo 'runner 1.0.0'; exit 0;; "
    .. "--help) echo 'Usage: runner COMMAND [ARG]...'; exit 0;; esac\np=\"$1\"; shift; exec \"${0%/*}/$p\" \"$@\"\n")
  local r, why = os_.argv({ "runner", "opencode" }, { PATH = runner }, folder())
  ok("[9] a launcher whose help isn't OpenCode's is refused, never taken for an OpenCode before the flag",
    r == nil and type(why) == "string" and why:find("doesn't read as OpenCode's", 1, true) ~= nil, vim.inspect({ r, why }))
  ok("[9] the refusal names the launcher it read and what may stand before opencode",
    type(why) == "string" and why:find("`runner --help`", 1, true) ~= nil
      and why:find("start the command with opencode itself", 1, true) ~= nil
      and why:find("env and NAME=value words", 1, true) ~= nil and why:find("mise exec", 1, true) ~= nil
      and why:find("put --standalone in its command", 1, true) == nil, tostring(why))

  for name, body in pairs({
    ["a help that says nothing"] = "[ \"$1\" = --version ] && echo 'opencode v2.0.0'\nexit 0\n",
    ["another tool's help that names the flag"] = "case \"$1\" in --version) echo 'tool 1.0.0';; --help) echo '  --standalone   keep to itself';; esac\n",
  }) do
    local n, nwhy = os_.argv({ "opencode" }, { PATH = script(body) }, folder())
    ok("[9] " .. name .. " is refused, saying to put the flag in its command", n == nil and type(nwhy) == "string"
      and nwhy:find("doesn't read as OpenCode's", 1, true) ~= nil
      and nwhy:find("put --standalone in its command", 1, true) ~= nil, vim.inspect({ n, nwhy }))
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
  -- mise exec's own -- stands before the program
  local mise = put(opencode(NEWER), "mise", MISE)
  local f = os_.argv({ "mise", "exec", "--", "opencode" }, { PATH = mise }, folder())
  ok("[10] a launcher's own -- before opencode is not the end of OpenCode's options",
    vim.deep_equal(f, { "--standalone" }), vim.inspect(f))
  local g, gwhy = os_.argv({ "mise", "exec", "--", "opencode", "--", "project" }, { PATH = mise }, folder())
  ok("[10] and OpenCode's own -- after it still is: refused, saying to put the flag before it",
    g == nil and type(gwhy) == "string" and gwhy:find("put --standalone before the --", 1, true) ~= nil, vim.inspect({ g, gwhy }))
end

-- [11] a command that starts a shell
do
  local mark = vim.fn.tempname()
  local ran = "echo \"$0 $*\" >> '" .. mark .. "'\n"
  -- shells, launchers and an OpenCode that each leave a mark when run at all
  local dir = script(ran .. plays(NEWER))
  for _, name in ipairs({ "bash", "sh", "fish", "tcsh", "pwsh", "env", "mise" }) do put(dir, name, ran) end
  -- and every process started is counted, whatever it is
  local system, started = vim.system, 0
  vim.system = function(...)
    started = started + 1
    return system(...)
  end
  local function refused(name, cmd)
    local a, why = os_.argv(cmd, { PATH = dir }, folder())
    ok("[11] " .. name .. ": refused, saying to give the command with no shell", a == nil and type(why) == "string"
      and why:find("with no shell", 1, true) ~= nil and why:find("`opencode --standalone`", 1, true) ~= nil,
      vim.inspect({ a, why }))
  end
  refused("a shell's line with no flag (bash -lc opencode)", { "bash", "-lc", "opencode" })
  refused("a line that says the flag (bash -lc 'opencode --standalone')", { "bash", "-lc", "opencode --standalone" })
  refused("a line that names its server, after exec", { "sh", "-c", "exec opencode --server=http://localhost:4096" })
  refused("a login and interactive shell with a line that says the flag", { "bash", "-l", "-i", "-c", "opencode --standalone" })
  refused("a --standalone after the line, the shell's own word", { "bash", "-lc", "opencode", "--standalone" })
  refused("a shell at a path", { dir .. "/bash", "-ic", "opencode --standalone" })
  refused("a shell given a script file", { "bash", "start-opencode.sh" })
  refused("a shell alone", { "sh" })
  refused("fish's --command", { "fish", "--command", "opencode --standalone" })
  refused("a shell of another family", { "tcsh", "-c", "opencode --standalone" })
  refused("PowerShell", { "pwsh", "-NoProfile", "-Command", "opencode --standalone" })
  refused("a shell behind env", { "env", "FOO=bar", "bash", "-lc", "opencode --standalone" })
  refused("a shell behind env with words after it", { "env", "sh", "opencode", "-c" })
  refused("a shell behind mise exec", { "mise", "exec", "opencode", "--", "bash", "-lc", "opencode --standalone" })
  vim.system = system
  ok("[11] and none of them started a process: no shell, no launcher, no OpenCode", started == 0 and vim.uv.fs_stat(mark) == nil,
    vim.inspect({ started = started, ran = vim.uv.fs_stat(mark) and vim.fn.readfile(mark) }))

  -- a shell under another name is not known as one: it is asked, and its help is not OpenCode's
  local MYSH = "case \"$1\" in --version) echo 'mysh 1.0.0'; exit 0;; --help) echo 'Usage: mysh [-c LINE]'; exit 0;; "
    .. "-c) shift; eval \"$1\";; esac\n"
  local other = put(put(script(ran .. plays(NEWER)), "mysh", MYSH), "env", ENV)
  for name, cmd in pairs({
    ["with the flag after the word opencode"] = { "mysh", "-c", "opencode", "--standalone" },
    ["with the flag in its line"] = { "mysh", "-c", "opencode --standalone" },
    ["behind env"] = { "env", "mysh", "-c", "opencode", "--standalone" },
  }) do
    local a, why = os_.argv(cmd, { PATH = other }, folder())
    ok("[11] a shell under another name " .. name .. ": refused by its help, whatever its words say",
      a == nil and type(why) == "string" and why:find("doesn't read as OpenCode's", 1, true) ~= nil
        and why:find("start the command with opencode itself", 1, true) ~= nil, vim.inspect({ a, why }))
  end
  ok("[11] and the OpenCode behind it was never run", vim.uv.fs_stat(mark) == nil,
    vim.inspect(vim.uv.fs_stat(mark) and vim.fn.readfile(mark)))

  -- what is no shell's command
  local c = os_.argv({ "opencode", "--prompt", "run it", "bash", "-c", "ls" }, { PATH = opencode(NEWER) }, folder())
  ok("[11] a shell among OpenCode's own words is no shell's command", vim.deep_equal(c, { "--standalone" }), vim.inspect(c))
  local d = os_.argv({ "env", "SHELL=/bin/bash", "opencode" }, { PATH = put(opencode(NEWER), "env", ENV) }, folder())
  ok("[11] an environment word that names the user's shell is no shell", vim.deep_equal(d, { "--standalone" }), vim.inspect(d))
end

-- [12] a help is OpenCode's own only by its command's line
do
  -- a stand-in that answers --version and --help wherever they stand among its words
  local function tool(lines, name)
    return script("for a in \"$@\"; do case \"$a\" in --version) echo 'tool 1.0.0'; exit 0;; --help) printf '%s\\n' "
      .. said(lines) .. "; exit 0;; esac; done\n", name)
  end
  local function refused(name, cmd, dir)
    local a, why = os_.argv(cmd, { PATH = dir }, folder())
    ok("[12] " .. name .. ": refused, never taken for an OpenCode before the flag", a == nil and type(why) == "string"
      and why:find("doesn't read as OpenCode's", 1, true) ~= nil, vim.inspect({ a, why }))
  end
  refused("a wrapper whose help names itself (Usage: run-opencode)", { "run-opencode" },
    tool({ "Usage: run-opencode [ARGS]...", "Runs opencode with our settings." }, "run-opencode"))
  refused("a launcher whose help mentions opencode", { "agent-run", "--tool", "opencode" },
    tool({ "Usage: agent-run --tool NAME", "  NAME  one of: claude, codex, opencode" }, "agent-run"))
  refused("a help with OpenCode's command in a sentence", { "opencode" },
    tool({ "this tool wraps opencode <subcommand> [flags]", "  --standalone   wrap alone" }))
  refused("a wrapper's help that mentions opencode and has a --standalone of its own", { "oc-wrap" },
    tool({ "Usage: oc-wrap [OPTION]... (runs opencode)", "  --standalone   keep the wrapper to itself" }, "oc-wrap"))
  refused("a longer command's line (opencode-dev [project])", { "opencode" },
    tool({ "Commands:", "  opencode-dev [project]       start opencode tui" }))
  refused("an OpenCode's line with neither the flag nor the older command", { "opencode" },
    tool({ "USAGE", "  opencode <command> [flags]", "  the older opencode [project] is gone" }))
  local a = os_.argv({ "opencode" }, { PATH = tool({ "Commands:",
    "  opencode [project]           start opencode tui                      [default]", "Options:",
    "      --print-logs  print logs to stderr (server logs need --standalone)" }) }, folder())
  ok("[12] the flag in a sentence is no line of its own: an OpenCode before it starts as it is",
    vim.deep_equal(a, {}), vim.inspect(a))
  local b = os_.argv({ "opencode" }, { PATH = tool({ "USAGE", "  opencode <subcommand> [flags] [<directory>]", "FLAGS",
    "  --standalone, -S        Run with a private server" }) }, folder())
  ok("[12] a flag's line with a short form beside it is the flag", vim.deep_equal(b, { "--standalone" }), vim.inspect(b))
end

-- [13] where the program stands
do
  local mark = vim.fn.tempname()
  local ran = "echo \"$0 $*\" >> '" .. mark .. "'\n"
  -- a launcher that is given a folder first: its own help alone, else `go-in DIR COMMAND [ARG]...`
  local GOIN = "case \"$1\" in --version) echo 'go-in 1.0.0'; exit 0;; --help) echo 'Usage: go-in DIR COMMAND [ARG]...'; exit 0;; esac\n"
    .. "shift; p=\"$1\"; shift; exec \"${0%/*}/$p\" \"$@\"\n"
  -- behind them an OpenCode that leaves a mark when run at all, for its help too
  local dir = put(put(put(script(ran .. plays(NEWER)), "go-in", GOIN), "env", ENV), "mise", MISE)
  local function unread(name, cmd, shown)
    local a, why = os_.argv(cmd, { PATH = dir }, folder())
    ok("[13] " .. name .. ": read as the program, and refused by its help", a == nil and type(why) == "string"
      and why:find("`" .. shown .. " --help` doesn't read as OpenCode's", 1, true) ~= nil
      and why:find("start the command with opencode itself", 1, true) ~= nil, vim.inspect({ a, why }))
  end
  unread("another launcher before opencode (go-in DIR opencode)", { "go-in", "/srv", "opencode" }, "go-in")
  unread("another launcher, even when the words behind it say the flag", { "go-in", "/srv", "opencode", "--standalone" }, "go-in")
  unread("env with an option of its own (env -i opencode)", { "env", "-i", "opencode" }, "env")
  unread("env with an option that takes a word (env -u FOO opencode --standalone)", { "env", "-u", "FOO", "opencode", "--standalone" }, "env")
  unread("env with an option that carries a value (env --chdir=/srv opencode)", { "env", "--chdir=/srv", "opencode" }, "env")
  unread("env splitting a string into a shell's words (env -S 'bash -c' opencode)", { "env", "FOO=bar", "-S", "bash -c", "opencode" }, "env")
  unread("env with no program", { "env", "FOO=bar" }, "env")
  unread("mise exec with no -- (mise exec opencode)", { "mise", "exec", "opencode" }, "mise")
  unread("mise exec with an option of its own before the --", { "mise", "exec", "-c", "opencode", "--", "opencode" }, "mise")
  unread("mise exec with nothing after its --", { "mise", "exec", "--" }, "mise")
  unread("mise exec with an option where the program should be", { "mise", "exec", "--", "--standalone" }, "mise")
  unread("another command of mise's (mise run task -- opencode)", { "mise", "run", "task", "--", "opencode" }, "mise")
  ok("[13] and none of them ran what stands behind it", vim.uv.fs_stat(mark) == nil,
    vim.inspect(vim.uv.fs_stat(mark) and vim.fn.readfile(mark)))

  -- the two launchers that are read
  for name, c in pairs({
    ["takes the flag"] = { NEWER, { "mise", "exec", "opencode", "--", "opencode" }, { "--standalone" } },
    ["has the flag in its own words"] = { NEWER, { "mise", "exec", "opencode", "--", "opencode", "--standalone" }, {} },
    ["is one before the flag"] = { OLDER, { "mise", "x", "opencode@1.19.6", "node@22", "--", "opencode", "--model", "provider/model" }, {} },
    ["is given no tool"] = { NEWER, { "mise", "x", "--", "opencode" }, { "--standalone" } },
  }) do
    local b = os_.argv(c[2], { PATH = put(opencode(c[1]), "mise", MISE) }, folder())
    ok("[13] after mise exec, its tools and --, the program is read through them, whose OpenCode " .. name,
      vim.deep_equal(b, c[3]), vim.inspect(b))
  end
  local envs = put(opencode(NEWER), "env", ENV)
  local p = os_.argv({ envs .. "/env", "FOO=bar", "opencode" }, { PATH = envs }, folder())
  ok("[13] env at a path is env", vim.deep_equal(p, { "--standalone" }), vim.inspect(p))

  -- a program of another name
  local wrapped = put(script(plays(NEWER), "oc"), "my-oc", "exec \"${0%/*}/oc\" \"$@\"\n")
  local f, fwhy = os_.argv({ "my-oc", "--", "project" }, { PATH = wrapped }, folder())
  ok("[13] a program of another name with a -- in its words: the flag can't be added, refused, saying where to put it",
    f == nil and type(fwhy) == "string" and fwhy:find("put --standalone before the --", 1, true) ~= nil, vim.inspect({ f, fwhy }))
  local f2 = os_.argv({ "my-oc", "--standalone" }, { PATH = wrapped }, folder())
  ok("[13] one that says --standalone is asked, and starts as it is when it is an OpenCode", vim.deep_equal(f2, {}), vim.inspect(f2))

  -- a command that starts with opencode: every later word is its own, and is never run as a command
  local later = vim.fn.tempname()
  local odd = script("case \"$1\" in --version) echo 'opencode v0.0.0-test';; --help) echo 'not a help';; *) echo ran >> '"
    .. later .. "';; esac\n")
  local g, gwhy = os_.argv({ "opencode", "attach", "opencode" }, { PATH = odd }, folder())
  ok("[13] a command that starts with opencode is read as that one alone: its later words are not run",
    g == nil and type(gwhy) == "string" and gwhy:find("`opencode --help`", 1, true) ~= nil and vim.uv.fs_stat(later) == nil,
    vim.inspect({ g, gwhy, ran = vim.uv.fs_stat(later) ~= nil }))
  local h = os_.argv({ "opencode", "--", "opencode", "--standalone" }, { PATH = opencode(NEWER) }, folder())
  ok("[13] and a --standalone after its own -- is still no option", h == nil, vim.inspect(h))
  local i = os_.argv({ "opencode", "run", "env", "FOO=bar", "mise", "exec", "bash" }, { PATH = opencode(NEWER) }, folder())
  ok("[13] launchers' and shells' names among OpenCode's own words are its words", vim.deep_equal(i, { "--standalone" }), vim.inspect(i))
end

-- [14] a refusal names what was read by its first and last words
do
  local SECRET, KEY = "s3cr3t-value", "k3y-value"
  -- env before an OpenCode whose help fails
  local failing = put(script("[ \"$1\" = --version ] && echo 'opencode v2.0.0' && exit 0\nexit 3\n"), "env", ENV)
  local a, why = os_.argv({ "env", "API_TOKEN=" .. SECRET, "API_KEY=" .. KEY, "opencode", "--model", "provider/model" },
    { PATH = failing }, folder())
  ok("[14] an OpenCode that can't be read behind a launcher: refused, naming the launcher and opencode",
    a == nil and type(why) == "string" and why:find("env … opencode --help: exit 3", 1, true) ~= nil, vim.inspect({ a, why }))
  ok("[14] and the words between are not in the message: no environment name, no value",
    type(why) == "string" and why:find(SECRET, 1, true) == nil and why:find(KEY, 1, true) == nil
      and why:find("API_TOKEN", 1, true) == nil and why:find("API_KEY", 1, true) == nil, tostring(why))
  -- the same launcher before a help that isn't OpenCode's
  local foreign = put(script("case \"$1\" in --version) echo 'tool 1.0.0';; --help) echo 'not a help';; esac\n"), "env", ENV)
  local b, bwhy = os_.argv({ "env", "API_TOKEN=" .. SECRET, "opencode" }, { PATH = foreign }, folder())
  ok("[14] a help that isn't OpenCode's behind a launcher: refused, naming the launcher and opencode",
    b == nil and type(bwhy) == "string" and bwhy:find("`env … opencode --help` doesn't read as OpenCode's", 1, true) ~= nil,
    vim.inspect({ b, bwhy }))
  ok("[14] and the words between are not in that message either",
    type(bwhy) == "string" and bwhy:find(SECRET, 1, true) == nil and bwhy:find("API_TOKEN", 1, true) == nil, tostring(bwhy))
  local c, cwhy = os_.argv({ "env", "opencode" }, { PATH = foreign }, folder())
  ok("[14] two words are named the same way", c == nil and type(cwhy) == "string"
    and cwhy:find("`env … opencode --help`", 1, true) ~= nil, tostring(cwhy))
  -- a launcher in a form that is not read: it is the program, and none of its words is shown
  local o, owhy = os_.argv({ "env", "API_TOKEN=" .. SECRET, "--key", KEY, "opencode" }, { PATH = foreign }, folder())
  ok("[14] a launcher that is not read through shows none of its words",
    o == nil and type(owhy) == "string" and owhy:find("`env --help`", 1, true) ~= nil
      and owhy:find(SECRET, 1, true) == nil and owhy:find(KEY, 1, true) == nil and owhy:find("API_TOKEN", 1, true) == nil,
    vim.inspect({ o, owhy }))
  -- an assignment whose value ends in opencode is no program: it is passed over, and never shown
  local d, dwhy = os_.argv({ "env", "DEMO=/demo-marker/opencode", "opencode" }, { PATH = failing }, folder())
  ok("[14] an assignment whose value names opencode is no program: the OpenCode after it is the one read",
    d == nil and type(dwhy) == "string" and dwhy:find("env … opencode --help: exit 3", 1, true) ~= nil, tostring(dwhy))
  ok("[14] and neither its name nor its value is in the message",
    type(dwhy) == "string" and dwhy:find("demo-marker", 1, true) == nil and dwhy:find("DEMO", 1, true) == nil, tostring(dwhy))
  -- a path's folders are the user's too: the CLI is named by its file name
  local hidden = put(vim.fn.tempname() .. "-private-folder", "opencode", "[ \"$1\" = --version ] && echo 'opencode v2.0.0' && exit 0\nexit 3\n")
  local e, ewhy = os_.argv({ "env", hidden .. "/opencode", "--model", "provider/model" }, { PATH = failing }, folder())
  ok("[14] a path to the OpenCode is named by its file name, not its folders",
    e == nil and type(ewhy) == "string" and ewhy:find("env … opencode --help: exit 3", 1, true) ~= nil
      and ewhy:find("private-folder", 1, true) == nil, tostring(ewhy))
  -- a command that starts with a NAME=value: no program, and nothing is read
  local system, started = vim.system, 0
  vim.system = function(...)
    started = started + 1
    return system(...)
  end
  local g, gwhy = os_.argv({ "API_TOKEN=" .. SECRET, "opencode", "--standalone" }, { PATH = failing }, folder())
  vim.system = system
  ok("[14] a command that starts with a NAME=value: refused, saying to put env before it, and nothing is run",
    g == nil and type(gwhy) == "string" and gwhy:find("put env before it", 1, true) ~= nil and started == 0,
    vim.inspect({ g, gwhy, started = started }))
  ok("[14] and neither that name nor its value is in the message",
    type(gwhy) == "string" and gwhy:find(SECRET, 1, true) == nil and gwhy:find("API_TOKEN", 1, true) == nil, tostring(gwhy))
  local h, hwhy = os_.argv({ "mise", "exec", "--", "API_TOKEN=" .. SECRET, "opencode" }, { PATH = put(opencode(NEWER), "mise", MISE) }, folder())
  ok("[14] a NAME=value where mise's program should be is never shown",
    h == nil and type(hwhy) == "string" and hwhy:find("`mise --help`", 1, true) ~= nil
      and hwhy:find(SECRET, 1, true) == nil and hwhy:find("API_TOKEN", 1, true) == nil, vim.inspect({ h, hwhy }))
end

-- [15] no help is kept
do
  -- one --version line throughout; while the folder holds `odd`, --help exits 0 with what odd says
  local function wavering(odd)
    local dir = script("case \"$1\" in --version) echo 'opencode v2.0.0';; --help) if [ -f \"${0%/*}/odd\" ]; then "
      .. odd .. "; else printf '%s\\n' " .. said(NEWER) .. "; fi;; esac\nexit 0\n")
    local f = assert(io.open(dir .. "/odd", "w")); f:close()
    return dir
  end
  for name, odd in pairs({ ["an empty help"] = "true", ["another program's help"] = "echo 'Usage: wrapper [ARGS]'" }) do
    local dir, cwd = wavering(odd), folder()
    local a, why = argv(dir, cwd)
    ok("[15] " .. name .. " with exit 0: refused as no OpenCode's", a == nil and type(why) == "string"
      and why:find("doesn't read as OpenCode's", 1, true) ~= nil, vim.inspect({ a, why }))
    os.remove(dir .. "/odd")
    local b = argv(dir, cwd)
    ok("[15] " .. name .. ", then its own help at the same version: the flag",
      vim.deep_equal(b, { "--standalone" }), vim.inspect(b))
    local c = argv(dir, cwd)
    ok("[15] " .. name .. ": and the start after that reads it again, the same", vim.deep_equal(c, { "--standalone" }), vim.inspect(c))
  end
  -- asked first by a safeguard that takes any help (Codex's), then as an OpenCode
  local cd = require("auto-agents.codex_daemon")
  cd.TIMEOUT_MS = 300
  local dir, cwd = wavering("true"), folder()
  local first = cd.argv({ dir .. "/opencode" }, { PATH = dir }, cwd)
  ok("[15] the Codex safeguard takes an empty help as a CLI without its flag", vim.deep_equal(first, {}), vim.inspect(first))
  os.remove(dir .. "/odd")
  local d = os_.argv({ dir .. "/opencode" }, { PATH = dir }, cwd)
  ok("[15] the same binary asked as an OpenCode is read again, not answered from what Codex's safeguard read",
    vim.deep_equal(d, { "--standalone" }), vim.inspect(d))
end

-- [17] a command that goes on with its folder's newest conversation
do
  local function says(...) return os_.continues({ ... }) end
  ok("[17] --continue and -c, anywhere among OpenCode's options", says("opencode", "--continue") and says("opencode", "--model", "p/m", "-c")
    and says("opencode", "--continue=true"))
  ok("[17] beside a --session too: OpenCode goes on with the newest all the same", says("opencode", "--session", "ses_1", "--continue"))
  ok("[17] not without it, nor switched off", not says("opencode") and not says("opencode", "--session", "ses_1") and not says("opencode", "--continue=false"))
  ok("[17] not after the -- that ends OpenCode's options", not says("opencode", "--", "--continue"))
  ok("[17] not when it is another option's word", not says("opencode", "--prompt", "-c") and says("opencode", "--prompt", "-c", "-c"))
  ok("[17] a launcher's words are none of OpenCode's", not says("env", "A=-c", "opencode") and says("env", "A=b", "opencode", "-c"))
end

-- [18] the folder a command works in
do
  local cwd, other = folder(), folder()
  vim.fn.mkdir(cwd .. "/sub", "p")
  local function at(...) return os_.folder({ ... }, cwd) end
  ok("[18] where it starts, for a command that names no directory", at("opencode") == cwd and at("opencode", "--model", "p/m", "-c") == cwd
    and at("env", "A=b", "opencode", "--session", "ses_1", "--log-level=warn") == cwd and os_.folder(nil, cwd) == cwd)
  ok("[18] the directory it names, before its options or after them", at("opencode", other, "-c") == other and at("opencode", "-c", other) == other
    and at("opencode", "--model", "p/m", "--standalone", other) == other and at("opencode", "-c", "--", other) == other)
  ok("[18] a relative one from where it starts", at("opencode", "sub") == cwd .. "/sub")
  ok("[18] an option's word is no directory", at("opencode", "--prompt", other, "--continue") == cwd and at("opencode", "-s", other) == cwd)
  ok("[18] not told: a word after an option not known here", at("opencode", "--odd", other) == nil)
  ok("[18] but an option not known here with no word after it says nothing of the folder", at("opencode", other, "--odd") == other
    and at("opencode", "--odd", "--continue") == cwd and at("opencode", "--odd", "-c", other) == other and at("opencode", "--odd=1", other) == other
    and at("opencode", "--odd", "--model", "p/m", other) == other)
  ok("[18] not told: a word that is no folder, and two words", at("opencode", "run") == nil and at("opencode", "sub", other) == nil)
end

io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
if fail > 0 then os.exit(1) end
