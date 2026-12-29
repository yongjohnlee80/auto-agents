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
--  [11] a command that starts a shell is never read, and nothing is run to judge it: it starts in
--       one form alone, the shell handed one line that is OpenCode's own invocation with the flag
--       (`bash -lc 'opencode --standalone'`); any other line, option or word is refused
--  [12] a help is OpenCode's own only by its command's line: a wrapper's help that mentions
--       opencode is refused, never taken for an OpenCode before the flag; the flag counts as a line
--       of its own, not in a sentence
--  [13] which word is the OpenCode: a folder named opencode is an argument; a launcher's own
--       argument named opencode is passed over for the next word; with no such word the command's
--       flag counts wherever it stands; after opencode itself every word is its own
--  [14] a refusal names what was read by its first and last words: an environment value given
--       inline and an option's value are never in the message
--  [15] a help that isn't OpenCode's is never kept: once the same OpenCode, of the same version,
--       answers with its own help, the next start reads it; and a help another asker kept is read
--       again for one that can't use it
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

-- [11] a command that starts a shell
do
  local mark = vim.fn.tempname()
  local ran = "echo \"$0 $*\" >> '" .. mark .. "'\n"
  -- shells, a launcher and an OpenCode that each leave a mark when run at all
  local dir = script(ran .. plays(NEWER))
  for _, name in ipairs({ "bash", "sh", "fish", "tcsh", "pwsh", "env" }) do put(dir, name, ran) end
  -- and every process started is counted, whatever it is
  local system, started = vim.system, 0
  vim.system = function(...)
    started = started + 1
    return system(...)
  end
  local function refused(name, cmd)
    local a, why = os_.argv(cmd, { PATH = dir }, folder())
    ok("[11] " .. name .. ": refused, saying how a shell may be used", a == nil and type(why) == "string"
      and why:find("with no shell", 1, true) ~= nil and why:find("bash -lc 'opencode --standalone'", 1, true) ~= nil,
      vim.inspect({ a, why }))
  end
  -- the line lacks the flag, or is not OpenCode's own invocation
  refused("a shell's line with no flag (bash -lc opencode)", { "bash", "-lc", "opencode" })
  refused("a line with a model and no flag", { "sh", "-c", "opencode --model provider/model" })
  refused("a longer word in the line is not the flag", { dir .. "/bash", "-ic", "opencode --standalone-ish" })
  refused("a flag in the line's comment", { "bash", "-c", "opencode # --standalone" })
  refused("a flag that is another command's", { "sh", "-c", "opencode && echo --standalone" })
  refused("a command before OpenCode's that names it and the flag", { "bash", "-c", "echo opencode --standalone && exec opencode" })
  refused("a flag that is a redirection's file", { "bash", "-c", "opencode > --standalone" })
  refused("a flag before the word named opencode", { "bash", "-c", "echo --standalone opencode" })
  refused("a flag after OpenCode's own --", { "bash", "-c", "opencode -- --standalone" })
  refused("a variable before OpenCode in the line", { "bash", "-c", "FOO=1 opencode --standalone" })
  refused("a second command, even one that only changes folder", { "bash", "-lc", "cd /srv && exec opencode --standalone" })
  refused("an expansion in the line", { "bash", "-c", "opencode --model $MODEL --standalone" })
  refused("an escape in the line", { "bash", "-c", "opencode \\--standalone" })
  -- the shell is not handed one line and nothing more
  refused("a --standalone after the line is the shell's word", { "bash", "-lc", "opencode", "--standalone" })
  refused("a word after a good line", { "bash", "-lc", "opencode --standalone", "extra" })
  refused("an option that is none of the few (bash -Ec), even with a good line", { "bash", "-Ec", "opencode --standalone" })
  refused("an option before -c that changes how the line is read (bash -x -c)", { "bash", "-x", "-c", "opencode --standalone" })
  refused("-c inside another cluster (bash -cx)", { "bash", "-cx", "opencode --standalone" })
  refused("an option that takes a word (bash -o pipefail -c)", { "env", "FOO=bar", "bash", "-o", "pipefail", "-c", "opencode --standalone" })
  refused("fish's -C before -c", { "fish", "-C", "set -x A 1", "-c", "opencode --standalone" })
  refused("a -- before the line", { "sh", "-c", "--", "opencode --standalone" })
  refused("a line given as --command=line", { "fish", "--command=opencode --standalone" })
  refused("PowerShell's -CommandWithArgs", { "pwsh", "-NonInteractive", "-CommandWithArgs", "opencode --standalone" })
  refused("PowerShell's -cwa", { "pwsh", "-cwa", "opencode --standalone" })
  refused("PowerShell's -Command with a line that lacks the flag", { "pwsh", "-NoProfile", "-Command", "opencode" })
  refused("a shell given a script file", { "bash", "start-opencode.sh" })
  refused("a shell of another family, its line without the flag", { "tcsh", "-c", "opencode" })
  refused("a launcher's argument named as a shell is", { "env", "sh", "opencode", "-c" })
  for name, cmd in pairs({
    ["a line that says --standalone"] = { "bash", "-lc", "opencode --standalone" },
    ["a line that names its server, after exec"] = { "sh", "-c", "exec opencode --server=http://localhost:4096 --model provider/model" },
    ["a quoted flag and a quoted word in the line"] = { "bash", "-c", "opencode --model 'provider/a model' \"--standalone\"" },
    ["a login and interactive shell, each its own option"] = { "bash", "-l", "-i", "-c", "opencode --standalone" },
    ["fish's --command and the line"] = { "fish", "--command", "opencode --model provider/model --standalone" },
    ["a shell of another family"] = { "tcsh", "-c", "opencode --standalone" },
    ["behind a launcher"] = { "env", "FOO=bar", "bash", "-lc", "opencode --standalone" },
    ["PowerShell's -Command after -NoProfile and -noninteractive"] = { "pwsh", "-NoProfile", "-noninteractive", "-Command", "opencode --standalone" },
    ["PowerShell's -c"] = { "pwsh", "-c", "opencode --standalone" },
    ["a path to the OpenCode in the line"] = { "bash", "-lc", "/opt/oc/opencode --standalone" },
  }) do
    local a = os_.argv(cmd, { PATH = dir }, folder())
    ok("[11] " .. name .. " starts as it is", vim.deep_equal(a, {}), vim.inspect(a))
  end
  vim.system = system
  ok("[11] and none of them started a process: no shell, no launcher, no OpenCode", started == 0 and vim.uv.fs_stat(mark) == nil,
    vim.inspect({ started = started, ran = vim.uv.fs_stat(mark) and vim.fn.readfile(mark) }))

  -- what is no shell's command
  local c = os_.argv({ "opencode", "--prompt", "run it", "bash", "-c", "ls" }, { PATH = opencode(NEWER) }, folder())
  ok("[11] a shell among OpenCode's own words is no shell's command", vim.deep_equal(c, { "--standalone" }), vim.inspect(c))
  local ENVS = "while [ $# -gt 0 ]; do case \"$1\" in *=*) export \"$1\"; shift;; *) break;; esac; done\n"
    .. "p=\"$1\"; shift; exec \"${0%/*}/$p\" \"$@\"\n"
  -- pin: a launcher with a -c of its own (`pin -c N COMMAND`); go-in: one given a folder first
  local launchers = put(put(put(opencode(NEWER), "env", ENVS), "pin", "[ \"$1\" = -c ] && shift 2\np=\"$1\"; shift; exec \"${0%/*}/$p\" \"$@\"\n"),
    "go-in", "shift; p=\"$1\"; shift; exec \"${0%/*}/$p\" \"$@\"\n")
  local d = os_.argv({ "env", "SHELL=/bin/bash", "pin", "-c", "0", "opencode" }, { PATH = launchers }, folder())
  ok("[11] an environment word that names the user's shell is no shell", vim.deep_equal(d, { "--standalone" }), vim.inspect(d))
  local shdir = vim.fn.tempname() .. "/sh"
  vim.fn.mkdir(shdir, "p")
  local e = os_.argv({ "go-in", shdir, "opencode" }, { PATH = launchers }, folder())
  ok("[11] a folder named as a shell is, before the command, is an argument", vim.deep_equal(e, { "--standalone" }), vim.inspect(e))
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

-- [13] which word is the OpenCode a command runs
do
  -- a launcher that is given a folder first: its own help alone, else `go-in DIR COMMAND [ARG]...`
  local GOIN = "case \"$1\" in --version) echo 'go-in 1.0.0'; exit 0;; --help) echo 'Usage: go-in DIR COMMAND [ARG]...'; exit 0;; esac\n"
    .. "shift; p=\"$1\"; shift; exec \"${0%/*}/$p\" \"$@\"\n"
  local dir = put(opencode(NEWER), "go-in", GOIN)
  local project = vim.fn.tempname() .. "/opencode"
  vim.fn.mkdir(project, "p")
  local a = os_.argv({ "go-in", project, "opencode" }, { PATH = dir }, folder())
  ok("[13] a folder named opencode before the command is an argument, not the OpenCode",
    vim.deep_equal(a, { "--standalone" }), vim.inspect(a))
  local cwd = folder()
  vim.fn.mkdir(cwd .. "/work/opencode", "p")
  local a2 = os_.argv({ "go-in", "work/opencode", "opencode" }, { PATH = dir }, cwd)
  ok("[13] nor is one given from the agent's folder", vim.deep_equal(a2, { "--standalone" }), vim.inspect(a2))

  -- a launcher that takes a tool's name, then --, then the command; before the -- its help is its own
  local TOOLRUN = "for a in \"$@\"; do case \"$a\" in --) break;; --version) echo 'tool-run 1.0.0'; exit 0;; "
    .. "--help) echo 'Usage: tool-run exec TOOL... -- COMMAND [ARG]...'; exit 0;; esac; done\n"
    .. "while [ $# -gt 0 ] && [ \"$1\" != -- ]; do shift; done; shift\np=\"$1\"; shift; exec \"${0%/*}/$p\" \"$@\"\n"
  for name, c in pairs({
    ["takes the flag"] = { NEWER, { "tool-run", "exec", "opencode", "--", "opencode" }, { "--standalone" } },
    ["has the flag in its own words"] = { NEWER, { "tool-run", "exec", "opencode", "--", "opencode", "--standalone" }, {} },
    ["is one before the flag"] = { OLDER, { "tool-run", "exec", "opencode", "--", "opencode", "--model", "provider/model" }, {} },
  }) do
    local b = os_.argv(c[2], { PATH = put(opencode(c[1]), "tool-run", TOOLRUN) }, folder())
    ok("[13] a launcher's own argument named opencode is passed over for the next word, whose OpenCode " .. name,
      vim.deep_equal(b, c[3]), vim.inspect(b))
  end

  -- no word named opencode: a launcher's own -- hides nothing
  local nix = script("exit 1\n", "nix")
  local d = os_.argv({ "nix", "run", "nixpkgs#opencode", "--", "--standalone" }, { PATH = nix }, folder())
  ok("[13] with no word named opencode, a --standalone after the launcher's -- starts as it is, and nothing is run",
    vim.deep_equal(d, {}), vim.inspect(d))
  local e = os_.argv({ "nix", "run", "nixpkgs#opencode", "--", "--server", "http://localhost:4096" }, { PATH = nix }, folder())
  ok("[13] and so does a server named there", vim.deep_equal(e, {}), vim.inspect(e))
  local wrapped = put(script(plays(NEWER), "oc"), "my-oc", "exec \"${0%/*}/oc\" \"$@\"\n")
  local f, fwhy = os_.argv({ "my-oc", "--", "project" }, { PATH = wrapped }, folder())
  ok("[13] with no such word and a -- in the command, the flag can't be added: refused, saying where to put it",
    f == nil and type(fwhy) == "string" and fwhy:find("put --standalone before the --", 1, true) ~= nil, vim.inspect({ f, fwhy }))

  -- a command that starts with opencode: every later word is its own, and is never run as a command
  local mark = vim.fn.tempname()
  local odd = script("case \"$1\" in --version) echo 'opencode v0.0.0-test';; --help) echo 'not a help';; *) echo ran >> '"
    .. mark .. "';; esac\n")
  local g, gwhy = os_.argv({ "opencode", "attach", "opencode" }, { PATH = odd }, folder())
  ok("[13] a command that starts with opencode is read as that one alone: its later words are not run",
    g == nil and type(gwhy) == "string" and gwhy:find("`opencode --help`", 1, true) ~= nil and vim.uv.fs_stat(mark) == nil,
    vim.inspect({ g, gwhy, ran = vim.uv.fs_stat(mark) ~= nil }))
  local h = os_.argv({ "opencode", "--", "opencode", "--standalone" }, { PATH = opencode(NEWER) }, folder())
  ok("[13] and a --standalone after its own -- is still no option", h == nil, vim.inspect(h))
end

-- [14] a refusal names what was read by its first and last words
do
  local SECRET, KEY = "s3cr3t-value", "k3y-value"
  -- a launcher that passes everything on, to an OpenCode whose help fails
  local PASS = "while [ $# -gt 0 ]; do case \"$1\" in *=*) export \"$1\"; shift;; --key) shift 2;; *) break;; esac; done\n"
    .. "p=\"$1\"; shift; case \"$p\" in /*) exec \"$p\" \"$@\";; *) exec \"${0%/*}/$p\" \"$@\";; esac\n"
  local failing = put(script("[ \"$1\" = --version ] && echo 'opencode v2.0.0' && exit 0\nexit 3\n"), "env", PASS)
  local a, why = os_.argv({ "env", "API_TOKEN=" .. SECRET, "--key", KEY, "opencode", "--model", "provider/model" },
    { PATH = failing }, folder())
  ok("[14] an OpenCode that can't be read behind a launcher: refused, naming the launcher and opencode",
    a == nil and type(why) == "string" and why:find("env … opencode --help: exit 3", 1, true) ~= nil, vim.inspect({ a, why }))
  ok("[14] and the launcher's own words are not in the message: no environment value, no option's value",
    type(why) == "string" and why:find(SECRET, 1, true) == nil and why:find(KEY, 1, true) == nil
      and why:find("API_TOKEN", 1, true) == nil, tostring(why))
  -- the same launcher before a help that isn't OpenCode's
  local foreign = put(script("case \"$1\" in --version) echo 'tool 1.0.0';; --help) echo 'not a help';; esac\n"), "env", PASS)
  local b, bwhy = os_.argv({ "env", "API_TOKEN=" .. SECRET, "--key", KEY, "opencode" }, { PATH = foreign }, folder())
  ok("[14] a help that isn't OpenCode's behind a launcher: refused, naming the launcher and opencode",
    b == nil and type(bwhy) == "string" and bwhy:find("`env … opencode --help` doesn't read as OpenCode's", 1, true) ~= nil,
    vim.inspect({ b, bwhy }))
  ok("[14] and the launcher's own words are not in that message either",
    type(bwhy) == "string" and bwhy:find(SECRET, 1, true) == nil and bwhy:find(KEY, 1, true) == nil
      and bwhy:find("API_TOKEN", 1, true) == nil, tostring(bwhy))
  local c, cwhy = os_.argv({ "env", "opencode" }, { PATH = foreign }, folder())
  ok("[14] two words are named the same way", c == nil and type(cwhy) == "string"
    and cwhy:find("`env … opencode --help`", 1, true) ~= nil, tostring(cwhy))
  -- an assignment whose value ends in opencode is no program: it is passed over, and never shown
  local d, dwhy = os_.argv({ "env", "DEMO=/demo-marker/opencode", "opencode" }, { PATH = failing }, folder())
  ok("[14] an assignment whose value names opencode is no candidate: the OpenCode after it is the one read",
    d == nil and type(dwhy) == "string" and dwhy:find("env … opencode --help: exit 3", 1, true) ~= nil, tostring(dwhy))
  ok("[14] and neither its name nor its value is in the message",
    type(dwhy) == "string" and dwhy:find("demo-marker", 1, true) == nil and dwhy:find("DEMO", 1, true) == nil, tostring(dwhy))
  -- a path's folders are the user's too: the CLI is named by its file name
  local hidden = put(vim.fn.tempname() .. "-private-folder", "opencode", "[ \"$1\" = --version ] && echo 'opencode v2.0.0' && exit 0\nexit 3\n")
  local e, ewhy = os_.argv({ "env", hidden .. "/opencode", "--model", "provider/model" }, { PATH = failing }, folder())
  ok("[14] a path to the OpenCode is named by its file name, not its folders",
    e == nil and type(ewhy) == "string" and ewhy:find("env … opencode --help: exit 3", 1, true) ~= nil
      and ewhy:find("private-folder", 1, true) == nil, tostring(ewhy))
end

-- [15] a help that isn't OpenCode's is never kept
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
    ok("[15] " .. name .. ", then its own help at the same version: the flag (the refused help wasn't kept)",
      vim.deep_equal(b, { "--standalone" }), vim.inspect(b))
    local c = argv(dir, cwd)
    ok("[15] " .. name .. ": and the help it accepted is kept", vim.deep_equal(c, { "--standalone" }), vim.inspect(c))
  end
  -- kept for an asker that takes any help (the Codex safeguard), then asked as an OpenCode
  local cd = require("auto-agents.codex_daemon")
  cd.TIMEOUT_MS = 300
  local dir, cwd = wavering("true"), folder()
  local first = cd.argv({ dir .. "/opencode" }, { PATH = dir }, cwd)
  ok("[15] the Codex safeguard takes an empty help as a CLI without its flag", vim.deep_equal(first, {}), vim.inspect(first))
  os.remove(dir .. "/odd")
  local d = os_.argv({ dir .. "/opencode" }, { PATH = dir }, cwd)
  ok("[15] the same binary asked as an OpenCode is read again, not answered from that kept help",
    vim.deep_equal(d, { "--standalone" }), vim.inspect(d))
end

io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
if fail > 0 then os.exit(1) end
