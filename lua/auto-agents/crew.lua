---auto-agents.crew: this Neovim's crew scope in the AutoDoc daemon (ADR 1793271500 §4.3, phase 4c).
---
---A Neovim that hosts agents owns one scope, `autovim:<project>` from $AUTOVIM_PROJECT (autovim's tmux
---session exports it), else `nvim:<project key>` for a Neovim autovim didn't start. The scope is
---held by this process alone, fenced by an epoch:
---
---  * the run token is 32 random bytes made once per process and kept in memory only: holding it is
---    what lets this process reattach, so neither another Neovim nor a crash successor can;
---  * the first connection to the daemon claims the scope, and every later one reattaches with the
---    same token (the same scope and epoch, whatever the session's client token);
---  * the lease is renewed every 30 s; a renewal refused for a stale epoch (another owner took the
---    scope while this one was away) claims again and says so;
---  * a clean exit releases the scope, so a successor can claim it at once.
---
---Each agent is registered under the scope before it starts (phase 4d, §4.4, §4.5): `begin` sends
---`crew.register` with a fresh 32-byte secret, waits for the answer at most REGISTER_WAIT_MS, and
---writes the session's context (0600, through a rename) under <cwd>/.auto-agents/crew/.autodoc-crew/,
---which the agent is told by $AUTODOC_CREW_CONTEXT; `finish` ends it (`exit`, or `start_failed`).
---An agent whose registration fails or times out starts as before, without a session.
---
---Everything here is quiet on a daemon without the crew verbs, or with no AutoDoc at all: the scope
---is only claimed where `crew.claim` is served, and agents are registered only while it is held.
local M = {}

M.RENEW_MS = 30000
M.RELEASE_WAIT_MS = 2000

-- crew's refusal codes (core/crew/errors.go)
M.CODE_SCOPE_BUSY = -32090
M.CODE_STALE_EPOCH = -32091
M.CODE_METHOD_NOT_FOUND = -32601

M.TOPIC_CLAIMED = "auto-agents.crew:claimed"

-- How long a spawn waits for its session's registration before starting the agent without one.
M.REGISTER_WAIT_MS = 3000

-- The daemon protocol from which crew.register takes prompts (whether the host's setup reports the
-- session's permission prompts) as its 9th parameter.
M.PROTOCOL_PROMPTS = 41
-- crew.register's 10th parameter, mail_via (cli or mcp: how the session reads its mail, as its
-- setup delivered it), and `crew setup --mail-via mcp`, which gives a kind that can read its mail
-- through the crew MCP server the server: from a daemon of this protocol. A host registers the mode
-- the setup answers, or its session would be given MCP tools its wake notice never names.
M.PROTOCOL_MAIL_VIA = 43

-- The refusals that mean a registration or an exit is settled, never to be sent again: crew's own
-- (core/crew/errors.go), and a daemon that can't take the call at all.
M.CODE_CODENAME_BUSY = -32092
M.CODE_INSTANCE_REUSED = -32093
M.CODE_BAD_CREDENTIAL = -32094
M.CODE_INVALID_PARAMS = -32602

-- The fallback (AutoDoc's "The fallback, exactly once"): mail the crew couldn't get received in
-- time comes back to this Neovim, the recipient's host, as jobs. A daemon serves them from protocol
-- FALLBACK_PROTOCOL; asking for them (mail.fallbacks) is what makes this host take them, so a
-- daemon before it leaves its agents' mail queued, woken as before.
M.FALLBACK_PROTOCOL = 42
M.FALLBACK_WAIT_MS = 25000 -- one mail.fallbacks' longest wait (the daemon's own cap)
-- NOTE: can't announce: a failed poll (a lost connection, a store failure) says nothing about when
-- the daemon answers again, so it is asked again after a fixed gap.
M.FALLBACK_RETRY_MS = 5000

-- inbox.send's answers (core/inbox, core/mail errors.go) that the todo notifier's crew send reads:
-- handed over is accepted (the recipient's host carries it); the others are refused for certain.
M.CODE_HANDED_OVER = -32136
M.CODE_UNREACHABLE = -32135
M.CODE_INBOX_TOO_LARGE = -32134
M.CODE_INBOX_KEY_REUSED = -32133
M.CODE_NO_RECIPIENT = -32110
M.CODE_KEY_REUSED = -32111
M.CODE_TOO_LARGE = -32112
M.CODE_AMBIGUOUS = -32114

-- The session contexts' folder (core/crew's ContextDir), under <cwd>/.auto-agents/crew/: inside the
-- workspace's gitignored .auto-agents/, never the project's own tree.
M.CONTEXT_DIR = ".autodoc-crew"

-- crew's name for an auto-agents kind, where they differ.
M.KIND = { antigravity = "agy" }

local _s -- the module's state; nil before setup

---scope_id is this Neovim's scope: autovim:<project> when autovim named the project, else
---nvim:<project key>.
---@param env table<string, string|nil>
---@param project_key string|nil
---@return string|nil
function M.scope_id(env, project_key)
  local p = env and env.AUTOVIM_PROJECT
  if type(p) == "string" and p ~= "" then return "autovim:" .. p end
  if type(project_key) == "string" and project_key ~= "" then return "nvim:" .. project_key end
  return nil
end

---run_token is 32 random bytes as hex: made once per process, never written anywhere.
---@return string
function M.run_token()
  local bytes = vim.uv.random(32)
  return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

---proc_ref is this process's reference, "<boot id>:<pid ns>:<pid>:<start time>", as core/crew's
---ProcRef makes it; "" when /proc can't say (not Linux, or a read fails): then the lease decides.
---@param root string|nil the /proc root (tests)
---@param pid integer|nil another process's (default: this one's)
---@return string
function M.proc_ref(root, pid)
  root = root or "/proc"
  local function read(p)
    local f = io.open(p, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
  end
  local boot = read(root .. "/sys/kernel/random/boot_id")
  local ns = vim.uv.fs_readlink(root .. "/self/ns/pid")
  pid = pid or vim.uv.os_getpid()
  local stat = read(root .. "/" .. pid .. "/stat")
  if not boot or not ns or not stat then return "" end
  boot = vim.trim(boot)
  ns = ns:match("^pid:%[(%d+)%]$")
  local after = stat:match("^.*%)(.*)$") -- the command may hold spaces and parentheses
  if boot == "" or not ns or not after then return "" end
  local fields = vim.split(vim.trim(after), "%s+")
  local start = fields[22 - 2] -- field 22, counted from field 3 (state) after the command
  if not start or start == "" then return "" end
  return table.concat({ boot, ns, tostring(pid), start }, ":")
end

---crew_kind is crew's name for an auto-agents kind: agy for antigravity, else the kind itself.
---@param kind string|nil
---@return string
function M.crew_kind(kind)
  if type(kind) ~= "string" or kind == "" then return "generic" end
  return M.KIND[kind] or kind
end

---endpoint_command is the SessionStart hook that registers a Claude session's endpoint (§4.7), run
---by the autodoc binary at bin: what it prints (the endpoint's generation) is not for the agent's
---context, which a SessionStart hook's output joins; a failure still says why, on stderr.
---@param bin string
---@return string
function M.endpoint_command(bin)
  return vim.fn.shellescape(bin) .. " crew endpoint --claude >/dev/null"
end

---CLAUDE_PROMPT_EVENTS are the hooks that report a crew Claude agent's permission prompts, as
---AutoDoc's own window writes them: PermissionRequest and a permission Notification raise the
---session's permission attention, and PostToolUse, UserPromptSubmit, Stop or another Notification
---clear it (`autodoc crew attention --claude-hook`). The prompt then shows in the user's crew
---inbox, and a sender that presses Enter after typing to the agent can tell it isn't waiting on one.
M.CLAUDE_PROMPT_EVENTS = { "PermissionRequest", "Notification", "PostToolUse", "UserPromptSubmit", "Stop" }

---prompt_command is the hook that reports a permission prompt, run by the autodoc binary at bin. It
---prints nothing: a PermissionRequest hook's output could decide the prompt, and a UserPromptSubmit
---hook's joins the agent's context. It always exits 0: an autodoc older than the hook rejects its
---flag with exit 2, which Claude Code would take as a PermissionRequest's denial. A failure still
---says why, on stderr.
---@param bin string
---@return string
function M.prompt_command(bin)
  return vim.fn.shellescape(bin) .. " crew attention --claude-hook >/dev/null || true"
end

---wake_argv is what a crew session's CLI of kind starts with, so the crew's fixed notice can start a
---turn (ADR 1793271500 §4.9): for Claude Code, `--settings` carrying the SessionStart hook that
---registers its endpoint, crossSessionInbound "accept", and the hooks that report its permission
---prompts (they report; they decide nothing); nothing for the others yet. Given on the command
---line, so the project's own settings are never edited; never approval policies, permission modes,
---or allow or deny rules: a turn a wake starts runs under the agent's own policy.
---@param kind string crew's kind
---@param bin string|nil the autodoc binary
---@return string[]
function M.wake_argv(kind, bin)
  if kind ~= "claude" or type(bin) ~= "string" or bin == "" then return {} end
  local hooks = { SessionStart = { { hooks = { { type = "command", command = M.endpoint_command(bin) } } } } }
  for _, event in ipairs(M.CLAUDE_PROMPT_EVENTS) do
    hooks[event] = { { hooks = { { type = "command", command = M.prompt_command(bin) } } } }
  end
  return { "--settings", vim.json.encode({ hooks = hooks, crossSessionInbound = "accept" }) }
end

-- How long a spawn waits for AutoDoc's OpenCode plugin environment before starting without it.
M.PLUGIN_ENV_WAIT_MS = 5000

-- wake_env's answers, kept for the session by binary (its path, size and mtime: an upgraded
-- autodoc is asked again, and writes its own plugin) and the agent's own value; never a failure
local _plugin_env = {}

local function plugin_env_key(bin, current)
  local st = vim.uv.fs_stat(bin)
  local sig = st and (tostring(st.size) .. ":" .. tostring(st.mtime.sec) .. "." .. tostring(st.mtime.nsec)) or ""
  return table.concat({ bin, sig, current or "" }, "\0")
end

---_reset_plugin_env forgets wake_env's kept answers (tests).
function M._reset_plugin_env() _plugin_env = {} end

---wake_env is what a crew session's CLI of kind starts with in its environment, so a wake reaches
---it (§4.9): for OpenCode, the OPENCODE_CONFIG_CONTENT that loads AutoDoc's OpenCode plugin, which
---registers the session's endpoint and wakes it. Without it the session is never reachable. It is
---what the autodoc binary at bin prints (`autodoc crew plugin --opencode --print-env`), so the
---plugin is that build's, merged by it with current (the value the agent would start with), as
---AutoDoc's own window does. The other kinds get nothing. nil and why when it can't be had: no
---binary, one older than the command, a failure, or no answer within PLUGIN_ENV_WAIT_MS. An answer
---is kept for the session (by the binary and current), so only a binary's first OpenCode spawn
---waits on it; a failure is not kept, and the next spawn asks again.
---@param kind string crew's kind
---@param bin string|nil the autodoc binary
---@param current string|nil the OPENCODE_CONFIG_CONTENT the agent's env sets, if any
---@param run? fun(argv: string[], env: table, ms: integer): integer, string, string? runs the command (tests)
---@return table<string, string>|nil env, string|nil why
function M.wake_env(kind, bin, current, run)
  if kind ~= "opencode" then return {}, nil end
  if type(bin) ~= "string" or bin == "" then return nil, "no autodoc binary" end
  local key = plugin_env_key(bin, current)
  if _plugin_env[key] then return vim.deepcopy(_plugin_env[key]), nil end
  run = run or function(argv, env, ms)
    local r = vim.system(argv, { env = env, text = true }):wait(ms)
    return r.code, r.stdout or "", r.stderr
  end
  -- the agent's own value, when its env sets one; else the binary sees this Neovim's, as the agent would
  local env = {}
  if type(current) == "string" and current ~= "" then env.OPENCODE_CONFIG_CONTENT = current end
  local ok, code, out, err = pcall(run, { bin, "crew", "plugin", "--opencode", "--print-env" }, env, M.PLUGIN_ENV_WAIT_MS)
  if not ok then return nil, tostring(code) end
  local line = vim.trim(out or "")
  local value = line:match("^OPENCODE_CONFIG_CONTENT=(.+)$")
  if code ~= 0 or not value or line:find("\n", 1, true) then
    local why = vim.trim(err or "")
    return nil, ("`autodoc crew plugin --opencode --print-env` answered %s%s"):format(
      code ~= 0 and ("exit " .. tostring(code)) or ("%q"):format(line), why ~= "" and (": " .. why) or "")
  end
  _plugin_env[key] = { OPENCODE_CONFIG_CONTENT = value }
  return { OPENCODE_CONFIG_CONTENT = value }, nil
end

-- agent_setup's answers, kept for the session as wake_env's are; never a failure
local _setups = {}
local _modes = {} -- crew kind → the mail mode its latest setup answered (answered_mode)

-- How long a spawn waits for its setup (`autodoc crew setup`) before starting without it.
M.SETUP_WAIT_MS = 5000

---agent_setup is a crew agent's setup from AutoDoc (ADR 1793271500 r15 P2): what `bin crew setup --kind
---kind --host nvim --program program --autodoc bin` answers, as a table { argv, env, files, prompts,
---notices, after }: the arguments to append to its command, AutoDoc's env to merge after the
---agent's own, the user-level files its kind needs, whether the setup reports its permission
---prompts (crew.register's prompts), what to tell the user, and the steps to run once it has
---started. env is the agent's own environment (the profile's included): it is the command's
---process environment, never its arguments, which any user can read. An answer is kept for the
---session by binary (path, size, mtime), kind, program, agent folder and the env that changes it
---(PATH, OPENCODE_CONFIG_CONTENT, OPENCODE_CLI_CONFIG_CONTENT); a failure is not. agent_dir, the agent's own folder
---(agent_folder), is `--agent-dir`: a kind's files there (folder_files: agy's MCP config) and its
---server (server, server_socket: a Codex agent's own app-server, which the host runs, crew_server)
---come only with one. nil and why when it can't be had; older is true for
---an autodoc that has no crew setup (the host then builds the setup as before: wake_argv, wake_env).
---@param kind string crew's kind
---@param bin string|nil the autodoc binary
---@param program string|nil the CLI the agent's command runs
---@param env table<string, string>|nil the agent's own environment, over Neovim's
---@param run fun(argv: string[], env: table, ms: integer): integer, string, string|nil for tests
---@param mail_via string|nil "mcp": ask for the crew MCP server (`--mail-via mcp`), only of a daemon of
---  PROTOCOL_MAIL_VIA; the answer's mail_via is the mode to register
---@param agent_dir string|nil the agent's own folder (agent_folder), passed as --agent-dir
---@return table|nil setup, string|nil why, boolean|nil older
function M.agent_setup(kind, bin, program, env, run, mail_via, agent_dir)
  if type(bin) ~= "string" or bin == "" then return nil, "no autodoc binary", false end
  env = env or {}
  program = (type(program) == "string" and program ~= "") and program or kind
  local function from(k) return env[k] or vim.env[k] or "" end
  local key = table.concat({ plugin_env_key(bin, nil), kind, program, from("PATH"), from("OPENCODE_CONFIG_CONTENT"),
    from("OPENCODE_CLI_CONFIG_CONTENT"),
    mail_via or "", agent_dir or "" }, "\0")
  if _setups[key] then
    _modes[M.crew_kind(kind)] = _setups[key].mail_via -- a kept answer is this spawn's too
    return vim.deepcopy(_setups[key]), nil, false
  end
  run = run or function(argv, e, ms)
    local r = vim.system(argv, { env = e, text = true }):wait(ms)
    return r.code, r.stdout or "", r.stderr
  end
  local argv = { bin, "crew", "setup", "--kind", kind, "--host", "nvim", "--program", program, "--autodoc", bin }
  if mail_via == "mcp" then vim.list_extend(argv, { "--mail-via", "mcp" }) end -- only from a daemon of PROTOCOL_MAIL_VIA
  if type(agent_dir) == "string" and agent_dir ~= "" then vim.list_extend(argv, { "--agent-dir", agent_dir }) end
  local ok, code, out, err = pcall(run, argv, env, M.SETUP_WAIT_MS)
  if not ok then return nil, tostring(code), false end
  err = vim.trim(err or "")
  if code ~= 0 then
    local older = code == 2 and err:find('no command "crew setup"', 1, true) ~= nil
    return nil, ("`autodoc crew setup` answered exit %s%s"):format(tostring(code), err ~= "" and (": " .. err) or ""), older
  end
  local okj, s = pcall(vim.json.decode, out or "")
  if not okj or type(s) ~= "table" then
    return nil, ("`autodoc crew setup` answered %q"):format(vim.trim(out or "")), false
  end
  local function list(v) return type(v) == "table" and v or {} end
  local mv = (s.mail_via == "cli" or s.mail_via == "mcp") and s.mail_via or nil
  s = { argv = list(s.argv), env = list(s.env), files = list(s.files), prompts = s.prompts == true,
    notices = list(s.notices), after = list(s.after), mail_via = mv, folder_files = list(s.folder_files),
    server = list(s.server), server_socket = type(s.server_socket) == "string" and s.server_socket or nil }
  _setups[key] = s
  _modes[M.crew_kind(kind)] = mv -- this spawn's mode, the kind's from now on; nil: none said
  return vim.deepcopy(s), nil, false
end

---mail_via_offered is whether this Neovim's daemon takes a session's mail mode (PROTOCOL_MAIL_VIA):
---only then does a spawn ask its setup for the crew MCP server (`--mail-via mcp`), and register
---the mode the setup answers.
---@return boolean
function M.mail_via_offered()
  local st = _s
  if st and st.status ~= "held" and st.status ~= "released" and st.status ~= "stopped" and not st.dormant then
    -- no daemon answering yet (a slot spawned before the claim, which joins later): its setup is
    -- asked as for today's daemons; a registration to an older one leaves mail_via out
    local c = st.session and st.session.client and st.session.client()
    local h = c and c.hello and c:hello() or nil
    if not h or not h.protocol then return true end
  end
  local c = st and st.status == "held" and st.session and st.session.client and st.session.client()
  local h = c and c.hello and c:hello() or {}
  return (tonumber(h.protocol) or 0) >= M.PROTOCOL_MAIL_VIA
end

---_reset_setups forgets agent_setup's kept answers (tests).
function M._reset_setups() _setups, _modes = {}, {} end

---after_argv is a setup's after steps as argv lists, run by bin, M.SETUP_SINCE given as since.
---@param s table a setup
---@param bin string the autodoc binary
---@param since integer the agent's start, Unix seconds
---@return string[][]
function M.after_argv(s, bin, since)
  local out = {}
  for _, step in ipairs((s and s.after) or {}) do
    local argv = { bin }
    for _, a in ipairs(step) do
      argv[#argv + 1] = (tostring(a):gsub(vim.pesc(M.SETUP_SINCE), tostring(since)))
    end
    out[#out + 1] = argv
  end
  return out
end

-- SETUP_SINCE, in an after step's argument, is the agent's start (crew.SetupSince).
M.SETUP_SINCE = "{since}"

---autodoc_binary is the autodoc binary AutoDoc's plugin runs (its opts.bin, else its own build,
---else PATH), or nil.
---@return string|nil
function M.autodoc_binary()
  local ok, lifecycle = pcall(require, "autodoc.lifecycle")
  if not ok then return nil end
  local ok_ad, autodoc = pcall(require, "autodoc")
  local configured = ok_ad and type(autodoc.options) == "function" and (autodoc.options() or {}).bin or nil
  local path = lifecycle.resolve_binary(configured)
  return path
end

---context_folder is the folder whose .autodoc-crew/ holds the session contexts of the agents
---started in cwd.
---@param cwd string
---@return string
function M.context_folder(cwd)
  return vim.fs.joinpath(cwd, ".auto-agents", "crew")
end

---incarnation names this Neovim's run: its pid and the first 12 hex digits of its run token. Every
---crew path of a host sits under its scope and its incarnation, so two Neovims (another holding the
---same scope, another scope in the same folder, a crashed one and its successor) never share one.
---@return string
local _incarnation
function M.incarnation()
  _incarnation = _incarnation or ("%d-%s"):format(vim.uv.os_getpid(), M.run_token():sub(1, 12))
  return _incarnation
end

local function scope_file(scope)
  return (tostring(scope or "_"):gsub("[^%w%._%-]", "_"))
end

---host_path is this incarnation's folder for scope under base: where its slots' paths go.
---@param base string
---@param scope string|nil
---@return string
function M.host_path(base, scope)
  return vim.fs.joinpath(base, scope_file(scope), M.incarnation())
end

---private_dir makes dir (0700, with its parents) and checks dir itself: a real directory, never a
---link, of this user, private. One of this user's with broader bits is narrowed to 0700; anything
---else is refused, naming it.
---@param dir string
---@return string|nil dir, string|nil why
function M.private_dir(dir)
  local made, merr = pcall(vim.fn.mkdir, dir, "p", tonumber("700", 8))
  if not made then return nil, "could not make " .. dir .. ": " .. tostring(merr) end
  local st = vim.uv.fs_lstat(dir)
  if not st or st.type ~= "directory" then return nil, dir .. " isn't a directory of its own (a link, or another file)" end
  if st.uid ~= vim.uv.getuid() then return nil, dir .. " belongs to another user" end
  if bit.band(st.mode, tonumber("077", 8)) ~= 0 and not vim.uv.fs_chmod(dir, tonumber("700", 8)) then
    return nil, "could not make " .. dir .. " private"
  end
  return dir, nil
end

-- write_private writes body to path through an exclusive 0600 temporary file renamed over it: a
-- reader sees the whole file or none, a link at path is replaced (never followed), and an older
-- file's broader mode never stays.
local function write_private(path, body)
  local tmp = vim.fs.joinpath(vim.fs.dirname(path), "." .. vim.fs.basename(path) .. "." .. M.run_token():sub(1, 12))
  vim.uv.fs_unlink(tmp) -- a temporary file a crash of this very run left
  local fd, oerr = vim.uv.fs_open(tmp, "wx", tonumber("600", 8))
  if not fd then return oerr end
  local _, werr = vim.uv.fs_write(fd, body)
  vim.uv.fs_close(fd)
  if not werr then
    local ok, rerr = vim.uv.fs_rename(tmp, path)
    if ok then return nil end
    werr = rerr
  end
  vim.uv.fs_unlink(tmp)
  return tostring(werr)
end

-- owner_dead reports whether the incarnation folder dir's owner is provably gone: its owner file
-- names a pid that runs no more, or runs as another process (another start) now. A folder whose
-- owner can't be read is never proven gone.
local function owner_dead(dir, proc_root)
  local f = io.open(vim.fs.joinpath(dir, "owner"), "r")
  if not f then return false end
  local body = f:read("*a")
  f:close()
  local pid, ref = body:match("^(%d+) (%S+)")
  pid = tonumber(pid)
  if not pid or ref == "" or pid == vim.uv.os_getpid() then return false end
  return M.process_gone(pid, ref, proc_root)
end

---process_gone reports whether process pid, recorded with ref (its proc_ref), is provably gone: no
---such pid (ENOENT; any other error proves nothing), or the pid is another process now.
---@param pid integer
---@param ref string|nil
---@param proc_root string|nil the /proc root (tests)
---@return boolean
function M.process_gone(pid, ref, proc_root)
  local st, _, ename = vim.uv.fs_stat((proc_root or "/proc") .. "/" .. pid)
  if not st then return ename == "ENOENT" end
  if not ref or ref == "" then return false end
  local now = M.proc_ref(proc_root, pid)
  return now ~= "" and now ~= ref
end

-- records_live_helper reports whether incarnation folder dir records a helper not provably gone:
-- an agent's Codex server (<codename>/.autodoc-crew/server.pid, its pid and reference). Its folder
-- is the server's record until the server ends (AutoDoc's Crew Bridges reclaims it), so it stays.
local function records_live_helper(dir, proc_root)
  for name, kind in vim.fs.dir(dir) do
    if kind == "directory" then
      local f = io.open(vim.fs.joinpath(dir, name, ".autodoc-crew", "server.pid"), "r")
      if f then
        local pid, ref = (f:read("*a") or ""):match("^(%d+)%s*(%S*)")
        f:close()
        if tonumber(pid) and not M.process_gone(tonumber(pid), ref, proc_root) then return true end
      end
    end
  end
  return false
end

local _host_dirs = {} -- this run's incarnation folders, made and swept once each

---ensure_host_dir makes this incarnation's folder dir (host_path) private, writes its owner file
---(this process's pid and reference), and, the first time, removes every sibling incarnation folder
---whose owner is provably gone (owner_dead) and that records no helper still running (a crashed
---run's Codex server outlives it: its folder stays its record). Another live host's is never touched.
---@param dir string
---@param proc_root string|nil the /proc root (tests)
---@return string|nil dir, string|nil why
function M.ensure_host_dir(dir, proc_root)
  if _host_dirs[dir] then return dir, nil end
  -- its folder and the two above it are this user's and private (the scope's, and the root: the
  -- project's .autodoc-crew or the state folder's crew); a chmod by name assumes no one else can
  -- move a folder in between, which their being this user's and 0700 keeps true
  local parent = vim.fs.dirname(dir)
  local ok, why = M.private_dir(vim.fs.dirname(parent))
  if ok then ok, why = M.private_dir(parent) end
  if ok then ok, why = M.private_dir(dir) end
  if not ok then return nil, why end
  why = write_private(vim.fs.joinpath(dir, "owner"), ("%d %s\n"):format(vim.uv.os_getpid(), M.proc_ref(proc_root)))
  if why then return nil, "could not write the owner of " .. dir .. ": " .. why end
  for name, kind in vim.fs.dir(parent) do
    local sib = vim.fs.joinpath(parent, name)
    if kind == "directory" and sib ~= dir and name:match("^%d+%-%x+$") then
      local st = vim.uv.fs_lstat(sib)
      if st and st.type == "directory" and st.uid == vim.uv.getuid() and owner_dead(sib, proc_root)
        and not records_live_helper(sib, proc_root) then
        vim.fn.delete(sib, "rf")
      end
    end
  end
  _host_dirs[dir] = true
  return dir, nil
end

---_forget_host_dirs forgets which folders this run made and swept (a test's next start).
function M._forget_host_dirs()
  _host_dirs = {}
end

---remove_host_dirs removes this run's incarnation folders: the host is going.
function M.remove_host_dirs()
  for dir in pairs(_host_dirs) do vim.fn.delete(dir, "rf") end
  _host_dirs = {}
end

---without_server is setup with only what a slot started while another live Neovim holds the scope
---may have: its files, argv and env, without the parts that are secret or run a process (its own
---Codex app-server, the --remote that attaches to it, AUTODOC_CODEX_SERVER, the endpoint step that
---looks for its thread there). Such a slot joins later with its context; a Codex one has no server
---of its own until it starts again while this Neovim holds the scope.
---@param setup table
---@return table setup, boolean dropped whether a server was dropped
function M.without_server(setup)
  if type(setup) ~= "table" or #(setup.server or {}) == 0 then return setup, false end
  local out = vim.deepcopy(setup)
  out.server, out.server_socket = {}, nil
  local argv, skip = {}, false
  for _, a in ipairs(out.argv or {}) do
    if skip then
      skip = false
    elseif a == "--remote" then
      skip = true
    elseif not vim.startswith(a, "--remote=") then
      argv[#argv + 1] = a
    end
  end
  out.argv = argv
  if type(out.env) == "table" then out.env.AUTODOC_CODEX_SERVER = nil end
  out.after = vim.tbl_filter(function(step) return not vim.list_contains(step, "--codex-here") end, out.after or {})
  return out, true
end

---_set_denied sets the claim's busy refusal (a test's).
---@param v boolean
function M._set_denied(v)
  if _s then _s.denied = v end
end

---scope_denied reports whether this Neovim's claim was refused because another live Neovim holds
---the scope: then nothing crew-side is written here (no folder, setup file, credential or server).
---@return boolean
function M.scope_denied()
  return _s ~= nil and _s.denied == true
end

---context_path is the context file of the agent codename started in cwd: one path for the slot's
---whole life in this Neovim, under its scope and incarnation (host_path), named in its environment
---($AUTODOC_CREW_CONTEXT) when it starts, before any session exists. Each registration of the slot
---writes its session's context there (begin, the join at a claim); between them it is absent, so
---`autodoc crew` answers its usual "no session context". Nothing is made here.
---@param cwd string
---@param codename string
---@return string
function M.context_path(cwd, codename)
  return vim.fs.joinpath(M.host_path(vim.fs.joinpath(M.context_folder(cwd), M.CONTEXT_DIR), M.held() or M.scope()),
    "slot-" .. tostring(codename))
end

-- a session id names its context's file: a plain file name, never a dot file
---plain_reason is err as one line a user reads: its first line, without the Lua file positions
---a raised error carries ("…/crew.lua:914: "), at most 200 bytes.
---@param err any
---@return string
function M.plain_reason(err)
  local line = vim.trim((tostring(err):match("^[^\n]*")))
  repeat
    local rest = line:match("^[^%s:]+%.lua:%d+:%s*(.*)$")
    line = rest or line
  until not rest
  if line == "" then line = "unknown error" end
  return #line > 200 and (line:sub(1, 197) .. "...") or line
end

local function plain_name(session)
  return type(session) == "string" and session ~= "" and session:sub(1, 1) ~= "." and not session:find("[/\\]")
end

-- AGENT_ROOT holds each crew agent's own folder: <scope, as a file name>/<incarnation>/<codename>.
M.AGENT_ROOT = vim.fs.joinpath(vim.fn.stdpath("state"), "auto-agents", "crew")

---agent_folder is the agent codename's own folder, made private: what `crew setup --agent-dir`
---writes its kind's files for (agy's MCP config), where a Codex agent's own app-server binds its
---socket and where its editor credential is written. It is this Neovim's alone (under its scope and
---incarnation), held or not yet: a slot spawned before the claim, or while another live Neovim
---holds the scope, gets its folder for its setup's files (without_server keeps a denied slot's
---setup to those). nil and why with no crew set up, a codename that isn't a plain name, or a folder
---that can't be made private.
---@param codename string
---@param root string|nil AGENT_ROOT, a test's own
---@return string|nil folder, string|nil why
function M.agent_folder(codename, root)
  local scope = M.held() or M.scope()
  if not scope then return nil, "no crew scope" end
  if not plain_name(codename) then return nil, "codename " .. tostring(codename) .. " isn't a plain name" end
  local host, why = M.ensure_host_dir(M.host_path(root or M.AGENT_ROOT, scope))
  if not host then return nil, why end
  return M.private_dir(vim.fs.joinpath(host, codename))
end

---write_folder_files writes a setup's folder_files ({path, content}, each path relative to dir)
---into dir, each through an exclusive 0600 temporary file renamed over it (never through a link,
---never keeping an older mode), their folders private: refused, and nothing more written, for a
---path that is absolute or climbs out of dir. It answers nil, or why.
---@param dir string
---@param files table
---@return string|nil why
function M.write_folder_files(dir, files)
  for _, f in ipairs(files or {}) do
    local rel = type(f) == "table" and f.path or nil
    if type(rel) ~= "string" or rel == "" or rel:sub(1, 1) == "/" or vim.list_contains(vim.split(rel, "/", { plain = true }), "..") then
      return "a setup file's path " .. vim.inspect(rel) .. " isn't inside the agent's folder"
    end
    local path = vim.fs.joinpath(dir, rel)
    local folder = vim.fs.dirname(path)
    if folder ~= dir then
      local ok, why = M.private_dir(folder)
      if not ok then return why end
    end
    local why = write_private(path, type(f.content) == "string" and f.content or "")
    if why then return why end
  end
  return nil
end

---write_context writes c as its session's context file (core/crew's WriteContext): mode 0600,
---through a dot file renamed over it, so a reader sees the whole context or none. The file is name
---in dir (a slot's, context_path: this incarnation's folder), else the session's id in folder's
---.autodoc-crew. Its folder is made private first. It answers the file's path, which the agent is
---told ($AUTODOC_CREW_CONTEXT).
---@param folder string
---@param c { store: string, socket: string, scope: string, profile: string, session: string, credential: string, kind: string }
---@param name string|nil
---@param dir string|nil a slot's folder (the context_path's)
---@return string|nil path, string|nil err
function M.write_context(folder, c, name, dir)
  if not plain_name(c.session) then return nil, "session id " .. tostring(c.session) end
  name = name or c.session
  if not plain_name(name) then return nil, "context file " .. tostring(name) end
  local ok, why
  if dir then
    ok, why = M.ensure_host_dir(dir) -- a slot's file: this incarnation's folder
  else
    dir = vim.fs.joinpath(folder, M.CONTEXT_DIR)
    ok, why = M.private_dir(dir)
  end
  if not ok then return nil, why end
  local body = vim.json.encode({ store = c.store, socket = c.socket, scope = c.scope, profile = c.profile,
    session = c.session, credential = c.credential, kind = c.kind })
  local path = vim.fs.joinpath(dir, name)
  local werr = write_private(path, body)
  if werr then return nil, werr end
  return path, nil
end

---remove_context removes session's context file from folder once the session has ended, so no
---later process reads its credential: that file alone, by its session's name. One already gone is
---no error.
---@param folder string
---@param session string
function M.remove_context(folder, session)
  if not plain_name(session) then return end
  vim.uv.fs_unlink(vim.fs.joinpath(folder, M.CONTEXT_DIR, session))
end

-- remove_session_file removes session s's context: its slot's file (s.path) only while that file
-- still holds s, so an older session ending late never removes a newer one's context; else the
-- file named by its id.
local function remove_session_file(s)
  if not s.path then return M.remove_context(s.folder, s.id) end
  local f = io.open(s.path, "r")
  if not f then return end
  local body = f:read("*a")
  f:close()
  local okj, c = pcall(vim.json.decode, body)
  if okj and type(c) == "table" and c.session ~= s.id then return end -- a later session's now
  vim.uv.fs_unlink(s.path)
end

-- The state of one setup, st, is never reached through a global by a callback or a timer: each
-- captures st and the attempt it was made for, and does nothing once st is no longer the module's
-- (a stop, or a setup that replaced it) or a later attempt superseded it.
--
-- st.status:
--   "idle"        no claim yet, or the last one was refused (a retry is scheduled)
--   "claiming"    a claim is in flight
--   "held"        the scope is held at st.epoch, renewed every RENEW_MS
--   "reattaching" it was held, but a reattach or a renewal failed: the lease may lapse, so nothing
--                 is reported held until a claim answers again (a retry is scheduled)
--   "released"    given up on exit: nothing claims again in this process
--   "stopped"     forgotten (stop, or a newer setup)

---scope is this Neovim's crew scope while its crew is set up and not given up, held or not yet; nil
---with no crew (none set up, released, or an AutoDoc without crew).
---@return string|nil
function M.scope()
  local st = _s
  if not st or st.status == "released" or st.status == "stopped" or st.dormant then return nil end
  return st.scope
end

---held is the scope and epoch this process holds, nil when it holds none for sure.
---@return string|nil scope, integer|nil epoch
function M.held()
  if not _s or _s.status ~= "held" then return nil, nil end
  return _s.scope, _s.epoch
end

local function code(err)
  return type(err) == "table" and err.code or nil
end

local function message(err)
  if type(err) == "table" then return tostring(err.message or err.code) end
  return tostring(err)
end

-- session is autodoc.session, resolved when first needed: AutoDoc's plugin may load after this one.
local function session(st)
  if st.session then return st.session end
  local ok, mod = pcall(require, "autodoc.session")
  if ok then st.session = mod end
  return st.session
end

local function serves_crew(st)
  local sess = session(st)
  if not sess then return false end
  local c = sess.client and sess.client()
  if not c then return false end
  if c.can and not c:can("crew.claim") then return false end
  return true
end

local function live(st) return _s == st and st.status ~= "released" and st.status ~= "stopped" end

-- next_attempt supersedes every callback and timer made before it.
local function next_attempt(st)
  st.attempt = st.attempt + 1
  return st.attempt
end

local claim -- forward
local rejoin_all -- forward: the slots' joins at a claim (below begin)

-- later runs fn after ms for attempt a of st, only while that attempt is current.
local function later(st, a, ms, fn)
  st.after(ms, function()
    if live(st) and st.attempt == a then fn() end
  end)
end

-- ── sessions (phase 4d): each agent registered before it starts ─────────────
--
-- st.sessions  the agents' sessions registered and not yet ended, by id
-- st.pending   each codename's registration whose answer was lost: the daemon may have committed
--              it, so its exact tuple is replayed, by the codename's next start or by settle, never
--              a fresh one that would find the session it left as busy
-- st.owed      each ended session whose crew.exit the daemon has not confirmed, by id: asked again
--              until it answers

local _instances = 0 -- the spawns this process made: each registration's instance id

-- refused is an answer that settles a registration or an exit: never to be sent again.
local function refused(err)
  local c = code(err)
  return c == M.CODE_SCOPE_BUSY or c == M.CODE_STALE_EPOCH or c == M.CODE_CODENAME_BUSY or c == M.CODE_INSTANCE_REUSED
    or c == M.CODE_BAD_CREDENTIAL or c == M.CODE_METHOD_NOT_FOUND or c == M.CODE_INVALID_PARAMS
end

local function send_exit(st, id)
  local o = st.owed[id]
  if not o or o.inflight then return end
  o.inflight = true
  st.session.call("crew.exit", { o.s.scope, st.run, o.s.epoch, o.s.id, o.why }, function(_, err)
    if _s ~= st or st.owed[id] ~= o then return end
    if not err or refused(err) then -- ended, or ended already by the scope changing hands
      st.owed[id] = nil
      return
    end
    o.inflight = false
  end)
end

-- end_session ends s, why: its context file goes at once, so no later process reads its credential,
-- and the daemon is told; until it answers, the exit is owed.
local function end_session(st, s, why)
  remove_session_file(s)
  st.sessions[s.id] = nil
  st.owed[s.id] = { s = s, why = why }
  send_exit(st, s.id)
end

local function forget(st, r)
  if st.pending[r.codename] == r then st.pending[r.codename] = nil end
end

-- send_register sends r's crew.register; then(s, err) gets the session, now counted live, or why
-- there is none. r stays pending only when the answer was lost.
local function send_register(st, r, then_)
  r.inflight = true
  local params = { r.scope, st.run, r.epoch, r.codename, r.kind, r.workspace, r.instance, r.secret }
  if r.mail_via then -- positional: prompts goes too, whatever it is (PROTOCOL_MAIL_VIA is past PROTOCOL_PROMPTS)
    params[9], params[10] = r.prompts == true, r.mail_via
  elseif r.prompts then
    params[9] = true -- only to a daemon that takes it (PROTOCOL_PROMPTS)
  end
  st.session.call("crew.register", params,
    function(res, err)
      r.inflight = false
      if _s ~= st then return end
      if not live(st) or st.scope ~= r.scope or st.epoch ~= r.epoch then
        -- released, or claimed again at another epoch: either ended every session of r's epoch, so
        -- whatever this answer made is over; nothing is counted, and no exit is owed for it
        forget(st, r)
        return then_(nil, { message = "the crew scope changed while the registration was answered" })
      end
      local id = not err and type(res) == "table" and res.session or nil
      if not id then
        err = err or { message = "the registration answered no session" }
        if refused(err) then forget(st, r) end
        return then_(nil, err)
      end
      forget(st, r)
      local s = { id = id, profile = res.profile, scope = r.scope, epoch = r.epoch, folder = r.folder, kind = r.kind,
        codename = r.codename, prompts = r.prompts == true }
      st.sessions[id] = s
      then_(s, nil)
    end)
end

-- resolve ends lost registration r, which nobody is starting: replayed as it was, the session the
-- daemon committed comes back and is ended (start_failed), so its codename is free.
local function resolve(st, r)
  if r.inflight then return end
  send_register(st, r, function(s)
    if s then end_session(st, s, "start_failed") end
  end)
end

-- awaited reports whether a running slot of codename still waits to join (a handle with no live
-- session): its lost registration is its own to send again at the join, never replayed and ended.
local function awaited(st, codename)
  for h in pairs(st.handles) do
    if h.codename == codename and not h.ended and not (h.session and st.sessions[h.session.id] == h.session) then return true end
  end
  return false
end

-- settle asks the daemon again for what this Neovim owes it, each time a renewal or a claim answers:
-- every exit not yet confirmed, and every lost registration nobody is starting. One under a scope
-- or epoch no longer held was ended by the claim that changed it.
local function settle(st)
  for id, o in pairs(st.owed) do
    if o.s.scope ~= st.scope or o.s.epoch ~= st.epoch then
      st.owed[id] = nil
    else
      send_exit(st, id)
    end
  end
  for codename, r in pairs(st.pending) do
    if r.scope ~= st.scope or r.epoch ~= st.epoch then
      if not r.inflight then st.pending[codename] = nil end
    elseif not awaited(st, codename) then
      resolve(st, r)
    end
  end
end

-- drop_sessions forgets the sessions of an epoch no longer held: the claim that changed it ended
-- them, so their contexts go too.
local function drop_sessions(st)
  for id, s in pairs(st.sessions) do
    if s.epoch ~= st.epoch then
      remove_session_file(s)
      st.sessions[id] = nil
    end
  end
end

---NO_WORKSPACE is the workspace a session is registered with when no AutoDoc workspace serves its
---folder (nor the project's primary KB): the daemon keeps a session's workspace as metadata, so an
---agent anywhere gets its crew session and its mail.
M.NO_WORKSPACE = ""

---deliver_job types a fallback job into its recipient's terminal, once (auto-agents.fallback, keyed
---by the job's id: a job offered again, by this run or after a restart, is never typed twice), and
---calls done(outcome, why) once what came of it is settled, its Enter's decision included. The text
---is the daemon's, which names the sender and how to answer it, since a withdrawn delivery takes no
---reply. outcome is what mail.fallback_done takes ("delivered": typed and sent; "typed_not_sent":
---in the input, left for the user's Enter; "unknown", with why: nothing typed), or "waits" when
---nothing was typed because the agent shows the user a prompt (reported to no one: the lease lapses
---and the job comes again).
---@param job table mail.fallbacks' job: id, codename, from, text, message
---@param type_once fun(codename: string, key: string, text: string, opts: table): boolean, string|nil, string|nil
---@param done fun(outcome: string, why: string|nil)
function M.deliver_job(job, type_once, done)
  type_once(job.codename, job.id, job.text, { guard = true, done = function(ok, why, how)
    if how == "waits" then return done("waits", why) end
    if not ok then return done("unknown", why) end
    if how == "typed_not_sent" then return done("typed_not_sent") end
    done("delivered")
  end })
end

---take_job delivers one job and reports it; the user is told of every outcome.
local function take_job(st, job)
  local scope, run, epoch = st.scope, st.run, st.epoch -- the job's lease is theirs, whenever done answers
  M.deliver_job(job, st.type_once, function(outcome, why)
    if not live(st) then return end -- released or stopped meanwhile: the lease lapses with it
    if outcome == "waits" then
      st.log(("%s's fallback job %s waits: %s"):format(job.codename, job.id, why or "a prompt is open"))
      return -- no report: its lease lapses and the daemon offers it again
    end
    if outcome == "typed_not_sent" then
      st.notify(("AutoDoc's message from %s is typed into %s's terminal but not sent: press Enter there to send it")
        :format(tostring(job.from), job.codename), vim.log.levels.WARN)
    elseif outcome == "delivered" then
      st.notify(("%s couldn't be woken: AutoDoc's message from %s was typed into its terminal"):format(job.codename,
        tostring(job.from)), vim.log.levels.INFO)
    else
      st.notify(("AutoDoc couldn't give %s the message from %s (%s), so send it there yourself:\n%s")
        :format(job.codename, tostring(job.from), why or "?", tostring(job.text)), vim.log.levels.WARN)
    end
    -- a report the daemon doesn't take is answered again from the kept key when the job comes back
    st.session.call("mail.fallback_done", { scope, run, epoch, job.id, job.lease, outcome }, function() end)
  end)
end

---takes_fallbacks is whether the daemon serves this host fallback jobs.
local function takes_fallbacks(st)
  local c = st.session and st.session.client and st.session.client()
  if not c then return false end
  local h = c.hello and c:hello() or {}
  return (tonumber(h.protocol) or 0) >= M.FALLBACK_PROTOCOL and (not c.can or c:can("mail.fallbacks"))
end

---poll_fallbacks asks for the scope's jobs while claim attempt a and its epoch hold, delivering
---each, and asks again once an answer is handled. A daemon that has no such verb, or an epoch
---lost, ends it: the claim that follows starts it again.
local function poll_fallbacks(st, a)
  if not live(st) or st.attempt ~= a or st.status ~= "held" or not takes_fallbacks(st) then return end
  local epoch = st.epoch
  st.session.call("mail.fallbacks", { st.scope, st.run, epoch, M.FALLBACK_WAIT_MS }, function(res, err)
    if not live(st) or st.attempt ~= a or st.epoch ~= epoch then return end
    if err then
      local c = code(err)
      if c == M.CODE_METHOD_NOT_FOUND or c == M.CODE_STALE_EPOCH then return end
      later(st, a, M.FALLBACK_RETRY_MS, function() poll_fallbacks(st, a) end)
      return
    end
    for _, job in ipairs(type(res) == "table" and type(res.jobs) == "table" and res.jobs or {}) do
      if type(job) == "table" and type(job.id) == "string" and type(job.codename) == "string" then take_job(st, job) end
    end
    later(st, a, 0, function() poll_fallbacks(st, a) end) -- off this answer: the next poll waits on the daemon
  end)
end

local function renew_later(st, a)
  later(st, a, M.RENEW_MS, function()
    st.session.call("crew.renew", { st.scope, st.run, st.epoch }, function(_, err)
      if not live(st) or st.attempt ~= a then return end
      if code(err) == M.CODE_STALE_EPOCH then
        claim(st, st.epoch) -- another owner took it while this one was away
        return
      end
      if err then
        -- the daemon may be gone: the lease may lapse, so it is not reported held; reattach soon
        st.status = "reattaching"
        local r = next_attempt(st)
        later(st, r, M.RENEW_MS, function() claim(st, st.epoch) end)
        return
      end
      settle(st)
      rejoin_all(st) -- a slot whose registration failed while the scope was held tries again
      renew_later(st, a)
    end)
  end)
end

---claim takes the scope, or reattaches to it with this process's run token. lost is an epoch this
---process held, so an answer at another epoch says the agents moved.
claim = function(st, lost)
  if not live(st) or st.status == "claiming" or st.dormant then return end
  if not serves_crew(st) then return end
  local was = st.status
  st.status = "claiming"
  local a = next_attempt(st)
  local before = lost or (was == "held" and st.epoch) or nil
  st.session.call("crew.claim", { st.scope, st.run, st.proc }, function(res, err)
    local epoch = (not err and type(res) == "table") and tonumber(res.epoch) or nil
    if _s ~= st or st.attempt ~= a or st.status == "released" or st.status == "stopped" then
      -- superseded: a claim the daemon accepted after a release or a stop is given back, under the
      -- identity it was made with, so nothing holds the scope that no one renews
      if epoch and (st.status == "released" or st.status == "stopped") then
        st.session.call("crew.release", { st.scope, st.run, epoch }, function() end)
      end
      return
    end
    if err then
      local c = code(err)
      if c == M.CODE_METHOD_NOT_FOUND then
        st.dormant, st.status = true, "idle" -- an AutoDoc without crew: stay quiet
        return
      end
      if c == M.CODE_SCOPE_BUSY then
        st.denied = true -- another live Neovim holds it: nothing crew-side is written here
        if not st.busy_said then
          st.busy_said = true
          st.notify(("Crew scope %s is held by another live Neovim: this one's agents stay unregistered until it's free."):format(st.scope),
            vim.log.levels.WARN)
        end
      else
        st.notify("Crew scope " .. st.scope .. " could not be claimed: " .. message(err), vim.log.levels.WARN)
      end
      st.status = before and "reattaching" or "idle"
      local r = next_attempt(st)
      later(st, r, M.RENEW_MS, function() claim(st, before) end)
      return
    end
    if not epoch then
      st.notify("Crew scope " .. st.scope .. ": the daemon answered crew.claim without an epoch", vim.log.levels.WARN)
      st.status = before and "reattaching" or "idle"
      local r = next_attempt(st)
      later(st, r, M.RENEW_MS, function() claim(st, before) end)
      return
    end
    st.busy_said, st.denied = false, false
    if before and epoch ~= before then
      st.notify(("This Neovim lost its crew scope %s while away and claimed it again (epoch %d): agents registered before must register again.")
        :format(st.scope, epoch), vim.log.levels.WARN)
    end
    st.epoch, st.status = epoch, "held"
    drop_sessions(st)
    st.publish(M.TOPIC_CLAIMED, { scope = st.scope, epoch = epoch, reattached = before == epoch })
    settle(st)
    rejoin_all(st) -- every running slot without a live session joins now
    renew_later(st, a)
    poll_fallbacks(st, a)
  end)
end

---release gives the scope up, waiting at most RELEASE_WAIT_MS, so a successor can claim it at once
---and this run can't reattach after. Nothing claims again in this process after it. A claim still
---in flight is given back when it answers; if the process exits first (the first claim had not
---answered, so no epoch was known), the scope is freed only when its lease lapses.
function M.release()
  local st = _s
  if not st or st.status == "released" or st.status == "stopped" then return end
  local epoch = st.epoch
  st.status = "released"
  next_attempt(st) -- every pending callback and timer is now superseded
  -- a reattach in flight still has the epoch it held: give that up now; a late accepted claim is
  -- given back when it arrives (a second release of one epoch is harmless)
  -- the agents stop with this Neovim: their contexts go now, and the release ends their sessions
  for _, s in pairs(st.sessions) do remove_session_file(s) end
  st.sessions, st.pending, st.owed, st.handles = {}, {}, {}, {}
  M.remove_host_dirs() -- this run's own folders go with it; a crashed run's are swept by the next
  if not epoch then return end
  local done = false
  st.session.call("crew.release", { st.scope, st.run, epoch }, function() done = true end)
  st.wait(M.RELEASE_WAIT_MS, function() return done end)
end


-- workspace_id is the id (in the daemon's store) of the AutoDoc workspace holding cwd, else the
-- project's primary KB's; nil when neither is served. The workspaces are listed first when they
-- were not yet, within the spawn's wait.
local function workspace_id(st, sess, cwd, deadline)
  local function find()
    local name = sess.workspace_of and sess.workspace_of(cwd) or nil
    name = name or (sess.primary_workspace and sess.primary_workspace()) or nil
    local w = name and sess.workspace and sess.workspace(name) or nil
    local n = w and tonumber(w.id) or nil
    return n and n > 0 and tostring(n) or nil
  end
  local id = find()
  if id or not sess.workspaces then return id end
  local listed = false
  sess.workspaces(function() listed = true end)
  st.wait(math.max(deadline - vim.uv.now(), 0), function() return listed end)
  return find()
end

---begin registers an agent's session before it starts (ADR 1793271500 §4.4, §4.5), waiting at most
---REGISTER_WAIT_MS, and writes its context once the session is still this Neovim's. It answers the
---session's handle, whose env (AUTODOC_CREW_CONTEXT) the spawn adds; finish ends it. nil when no
---scope is held (the agent starts as before, without a crew session); an agent no workspace serves
---is registered with M.NO_WORKSPACE,
---with why when the registration was tried and failed. A registration answered after the wait is
---ended, since nobody starts it; one whose answer was lost is replayed as it was by the codename's
---next start, or ended by the next renewal.
---@param opts { codename: string, kind: string|nil, cwd: string, prompts: boolean|nil }
---@return table|nil handle the session, its context's path and the env to add
---@return string|nil why
function M.begin(opts)
  local st = _s
  if not st or st.status ~= "held" or not st.session then return nil, nil end
  if vim.in_fast_event() then return nil, "a crew session can't be registered from a fast event" end
  if type(opts.cwd) ~= "string" or opts.cwd == "" then return nil, "the agent has no working directory" end
  local sess = st.session
  local c = sess.client and sess.client()
  if not c then return nil, nil end
  local h = c.hello and c:hello() or {}
  local store, socket = h.store_id, c.addr and c:addr() or nil
  if type(store) ~= "string" or store == "" or type(socket) ~= "string" or socket == "" then return nil, nil end
  local deadline = vim.uv.now() + M.REGISTER_WAIT_MS
  -- the workspace is the session's metadata, not its address: an agent in a folder no AutoDoc
  -- workspace serves is registered with none, so its mail still reaches it
  local ws = workspace_id(st, sess, opts.cwd, deadline) or M.NO_WORKSPACE
  -- the wait may have outlived the scope, the epoch or the connection: start nothing under them
  if _s ~= st or st.status ~= "held" or sess.client() ~= c then return nil, nil end

  local codename, kind, folder = opts.codename, M.crew_kind(opts.kind), M.context_folder(opts.cwd)
  -- the codename's previous session is over first, or this one is refused as busy: one still
  -- counted live (its process killed, its exit not yet reaped) is ended now, and its exit, with
  -- any other still owed for the codename, is waited for within the spawn's wait
  for _, live_s in pairs(st.sessions) do
    if live_s.codename == codename then end_session(st, live_s, "exit") end
  end
  local function owing()
    for _, o in pairs(st.owed) do
      if o.s.codename == codename and o.s.scope == st.scope and o.s.epoch == st.epoch then return true end
    end
    return false
  end
  if owing() then
    for id, o in pairs(st.owed) do
      if o.s.codename == codename then send_exit(st, id) end
    end
    st.wait(math.max(deadline - vim.uv.now(), 0), function() return not owing() end)
    if _s ~= st or st.status ~= "held" or sess.client() ~= c then return nil, nil end
    -- an exit still unconfirmed: the registration goes ahead, and a busy codename is refused and said
  end
  local r = st.pending[codename]
  if r and r.inflight then return nil, "its last registration is still unanswered" end
  if r and (r.scope ~= st.scope or r.epoch ~= st.epoch or r.store ~= store) then
    st.pending[codename] = nil -- the claim that changed the epoch ended its session; another store has none
    r = nil
  end
  -- prompts is crew.register's 9th parameter (protocol 41): an older daemon refuses a 9th
  local prompts = opts.prompts == true and (tonumber(h.protocol) or 0) >= M.PROTOCOL_PROMPTS
  -- mail_via is its 10th (protocol 43): the mode the agent's setup answered, never one it didn't
  local mail_via = (opts.mail_via == "cli" or opts.mail_via == "mcp") and (tonumber(h.protocol) or 0) >= M.PROTOCOL_MAIL_VIA
    and opts.mail_via or nil
  if r and (r.kind ~= kind or r.workspace ~= ws or (r.prompts == true) ~= prompts or r.mail_via ~= mail_via) then
    resolve(st, r) -- its profile changed since: the session it left is ended first
    return nil, "its last registration is still being ended"
  end
  if not r then
    _instances = _instances + 1
    r = { codename = codename, kind = kind, workspace = ws, instance = ("nvim-%d-%d"):format(vim.uv.os_getpid(), _instances),
      secret = M.run_token(), scope = st.scope, epoch = st.epoch, store = store, folder = folder, prompts = prompts,
      mail_via = mail_via }
    st.pending[codename] = r
  end
  r.folder = folder

  local waiting, answered, s, err = true, false, nil, nil
  send_register(st, r, function(got, e)
    if not waiting then
      if got then end_session(st, got, "start_failed") end -- answered after the spawn gave up: nobody starts it
      return
    end
    answered, s, err = true, got, e
  end)
  st.wait(math.max(deadline - vim.uv.now(), 0), function() return answered end)
  waiting = false
  if not answered then return nil, "the daemon did not answer the registration in time" end
  if not s then return nil, message(err) end
  -- still this Neovim's: the scope held at the epoch it was registered under, on the same connection
  if _s ~= st or st.status ~= "held" or st.epoch ~= s.epoch or sess.client() ~= c then
    if live(st) and st.epoch == s.epoch then end_session(st, s, "start_failed") end
    return nil, "the crew scope changed while the session was registered"
  end
  local path, werr = M.write_context(folder, { store = store, socket = socket, scope = s.scope, profile = s.profile,
    session = s.id, credential = s.id .. "." .. r.secret, kind = kind }, opts.path and vim.fs.basename(opts.path) or nil,
    opts.path and vim.fs.dirname(opts.path) or nil)
  r.secret = nil -- kept no longer than it is needed
  if not path then
    end_session(st, s, "start_failed")
    return nil, "its session context could not be written: " .. tostring(werr)
  end
  if opts.path then s.path = path end
  local h = { session = s, context = path, env = { AUTODOC_CREW_CONTEXT = path }, codename = codename, kind = kind,
    cwd = opts.cwd, prompts = opts.prompts, mail_via = opts.mail_via, path = opts.path, ran = {} }
  if opts.path then st.handles[h] = true end -- a slot's: it joins again at a claim that ended its session
  return h, nil
end

---defer is the handle of a slot that starts with no session yet (no scope held, no daemon answering,
---or a registration that failed): its environment names its context file (opts.path, context_path)
---and the slot starts wired as any crew agent. It joins at the next claim (rejoin_all): registered,
---its context written there, its after-steps run. nil with no crew here (scope).
---@param opts { codename: string, kind: string|nil, cwd: string, prompts: boolean|nil, mail_via: string|nil, path: string }
---@return table|nil
function M.defer(opts)
  local st = _s
  if not M.scope() or not st or type(opts.path) ~= "string" or not plain_name(opts.codename) then return nil end
  local h = { deferred = true, context = opts.path, env = { AUTODOC_CREW_CONTEXT = opts.path }, codename = opts.codename,
    kind = M.crew_kind(opts.kind), cwd = opts.cwd, prompts = opts.prompts, mail_via = opts.mail_via, path = opts.path, ran = {} }
  st.handles[h] = true
  return h
end

-- AGY_PROMPT_WAIT_MS is how long after an agy slot joins its bridge has to register before its
-- launch prompt is typed into it once.
M.AGY_PROMPT_WAIT_MS = 20000

-- run_after runs h's after-steps for its session, once per session: never before it has one, so
-- nothing reaches a CLI that hasn't registered.
local function run_after(st, h)
  local s = h.session
  if not s or not h.run_env or h.ran[s.id] then return end
  h.ran[s.id] = true
  for _, argv in ipairs(h.after or {}) do st.run_step(argv, h) end
end

-- agy_bridge_check types an agy slot's launch prompt once for session s when, AGY_PROMPT_WAIT_MS
-- after it joined, its bridge has registered no endpoint: the prompt it started with ran before its
-- session existed. Only agy; a Claude or Codex slot is never typed into.
local function agy_bridge_check(st, h, s)
  if h.kind ~= "agy" or type(h.agy_prompt) ~= "string" or h.agy_prompt == "" then return end
  st.after(M.AGY_PROMPT_WAIT_MS, function()
    if _s ~= st or h.ended or h.session ~= s or st.sessions[s.id] ~= s then return end
    st.session.call("crew.list", {}, function(res, err)
      if err or _s ~= st or h.ended or h.session ~= s then return end
      for _, e in ipairs(type(res) == "table" and res or {}) do
        if type(e) == "table" and e.codename == h.codename and e.scope == st.scope and e.why == "no_endpoint" then
          st.type_once(h.codename, "agy-bridge:" .. s.id, h.agy_prompt)
          return
        end
      end
    end)
  end)
end

-- rejoin registers slot h again under the scope held, without waiting: its context is written at
-- its path, its after-steps run, and the join is logged. A slot with a live session, one already
-- joining, or one whose codename another live session holds is left alone, so a second claim
-- registers nothing twice.
local function rejoin(st, h)
  if h.ended or h.joining or st.status ~= "held" then return end
  for _, other in pairs(st.sessions) do
    if other.codename == h.codename then return end -- its own live session, or another's
  end
  local sess = st.session
  local c = sess and sess.client and sess.client()
  if not c then return end
  local hello = c.hello and c:hello() or {}
  local store, socket = hello.store_id, c.addr and c:addr() or nil
  if type(store) ~= "string" or store == "" or type(socket) ~= "string" or socket == "" then return end
  local r = st.pending[h.codename]
  if r and r.inflight then return end
  local name = sess.workspace_of and sess.workspace_of(h.cwd) or nil
  name = name or (sess.primary_workspace and sess.primary_workspace()) or nil
  local w = name and sess.workspace and sess.workspace(name) or nil
  local ws = (w and tonumber(w.id) and tonumber(w.id) > 0) and tostring(tonumber(w.id)) or M.NO_WORKSPACE
  local prompts = h.prompts == true and (tonumber(hello.protocol) or 0) >= M.PROTOCOL_PROMPTS
  local mail_via = (h.mail_via == "cli" or h.mail_via == "mcp") and (tonumber(hello.protocol) or 0) >= M.PROTOCOL_MAIL_VIA
    and h.mail_via or nil
  if r and (r.scope ~= st.scope or r.epoch ~= st.epoch or r.store ~= store or r.kind ~= h.kind or r.workspace ~= ws
    or (r.prompts == true) ~= prompts or r.mail_via ~= mail_via) then
    if r.scope == st.scope and r.epoch == st.epoch then resolve(st, r) return end -- ended first; the next claim joins
    st.pending[h.codename] = nil
    r = nil
  end
  local folder = M.context_folder(h.cwd)
  if not r then
    _instances = _instances + 1
    r = { codename = h.codename, kind = h.kind, workspace = ws, instance = ("nvim-%d-%d"):format(vim.uv.os_getpid(), _instances),
      secret = M.run_token(), scope = st.scope, epoch = st.epoch, store = store, folder = folder, prompts = prompts,
      mail_via = mail_via }
    st.pending[h.codename] = r
  end
  h.joining = true
  send_register(st, r, function(s, err)
    h.joining = false
    if not s then
      local why = message(err)
      if h.last_why ~= why then st.log(("%s couldn't join the crew: %s"):format(h.codename, why)) end
      h.last_why = why -- said once per reason: a renewal asks again
      return
    end
    if h.ended or _s ~= st then
      end_session(st, s, "exit") -- its slot stopped while it was answered
      return
    end
    local path, werr = M.write_context(folder, { store = store, socket = socket, scope = s.scope, profile = s.profile,
      session = s.id, credential = s.id .. "." .. r.secret, kind = h.kind }, vim.fs.basename(h.path), vim.fs.dirname(h.path))
    r.secret = nil
    if not path then
      end_session(st, s, "start_failed")
      st.log(("%s couldn't join the crew: its session context could not be written: %s"):format(h.codename, tostring(werr)))
      return
    end
    s.path = path
    h.session, h.deferred = s, false
    st.log(("%s joined the crew (session %s)"):format(h.codename, s.id))
    run_after(st, h)
    agy_bridge_check(st, h, s)
  end)
end

rejoin_all = function(st)
  for h in pairs(st.handles) do rejoin(st, h) end
end

---started is the slot's terminal started under env: its after-steps run now when it has a session
---(once per session), else at its join. env is kept for the joins to come.
---@param handle table|nil
---@param env table|nil the terminal's environment
function M.started(handle, env)
  local st = _s
  if not handle or handle.ended then return end
  handle.run_env = env or {}
  if st and st.handles[handle] or (st and handle.session and st.sessions[handle.session.id] == handle.session) then
    run_after(st, handle)
  end
end

---finish ends handle's session, why: "exit" when the agent's process ended, "start_failed" when it
---never started. Its context file goes at once; the daemon is told, and asked again until it
---answers. A second finish is nothing.
---@param handle table|nil
---@param why string|nil
function M.finish(handle, why)
  if not handle or handle.ended then return end
  handle.ended = true
  local s, st = handle.session, _s
  if st and st.handles then st.handles[handle] = nil end
  if not s then return end -- a slot that never joined: no session, and no context written
  if st and st.sessions[s.id] == s then
    end_session(st, s, why or "exit")
  else
    remove_session_file(s) -- the scope changed hands or was released: its session ended with it
  end
end

---_handles is how many running slots' handles the crew holds (a test's).
---@return integer
function M._handles()
  return _s and vim.tbl_count(_s.handles) or 0
end

-- How long writing an instruction block waits for the daemon's crew guide before writing it without.
M.GUIDE_WAIT_MS = 1000

---answered_mode is the mail mode the latest spawn of kind was given by its crew setup ("cli" or
---"mcp"), a kept answer included; nil before any, or when that setup said none. The instruction
---file is one per kind and folder, shared by every agent of the kind there, so it carries one
---guide: the latest spawn's. Agents of one kind given different modes (one with a folder of its
---own and one without) share the guide of whichever started last.
---@param kind string crew's kind (crew_kind)
---@return string|nil
function M.answered_mode(kind) return _modes[kind] end

---guide is the crew and mail procedure for an auto-agents kind, the daemon's crew.guide markdown
---(§4.10), which the instruction block carries: cached per store, daemon version, kind and mail
---mode, so a restarted daemon of another build is asked again. It is asked in the mode the kind's
---setup answered (answered_mode), from a daemon of PROTOCOL_MAIL_VIA, so the guide an agent reads
---names the tools it was given: never the mode a spawn only asked for, which a kind without the
---crew MCP server answers with "cli". With no answer yet, or from an older daemon, no mode is sent
---and the daemon answers in the kind's own form. nil while the scope isn't held, on a daemon
---without the verb, or when it fails or doesn't answer within GUIDE_WAIT_MS (asked again next time).
---@param kind string auto-agents' kind
---@return string|nil
function M.guide(kind)
  local st = _s
  if not st or st.status ~= "held" or vim.in_fast_event() then return nil end
  local sess = session(st)
  local c = sess and sess.client and sess.client()
  if not c or (c.can and not c:can("crew.guide")) then return nil end
  local h = c.hello and c:hello() or {}
  if type(h.store_id) ~= "string" or h.store_id == "" then return nil end
  local k = M.crew_kind(kind)
  local via = (tonumber(h.protocol) or 0) >= M.PROTOCOL_MAIL_VIA and _modes[k] or nil
  local key = table.concat({ h.store_id, tostring(h.version), k, via or "" }, "\0")
  st.guides = st.guides or {}
  if st.guides[key] then return st.guides[key] end
  local answered, md = false, nil
  sess.call("crew.guide", via and { k, via } or { k }, function(res, err)
    answered = true
    if not err and type(res) == "table" and type(res.markdown) == "string" and res.markdown ~= "" then md = res.markdown end
  end)
  st.wait(M.GUIDE_WAIT_MS, function() return answered end)
  if answered and md then st.guides[key] = md end
  return md
end


---setup starts holding the scope. opts (all optional, for tests): session (autodoc.session), events
---(auto-core.events), env, project_key, notify, after(ms, fn), wait(ms, cond), proc.
---@param opts table|nil
function M.setup(opts)
  opts = opts or {}
  local scope = M.scope_id(opts.env or vim.env, opts.project_key)
  if not scope then return false end
  M.stop()
  local st = {
    session = opts.session, -- else autodoc.session, resolved when first needed
    scope = scope,
    run = M.run_token(),
    proc = opts.proc or M.proc_ref(),
    epoch = nil,
    status = "idle",
    attempt = 0,
    dormant = false,
    notify = opts.notify or function(msg, level) vim.notify(msg, level, { title = "auto-agents" }) end,
    after = opts.after or function(ms, fn) vim.defer_fn(fn, ms) end,
    wait = opts.wait or function(ms, cond) vim.wait(ms, cond, 20) end,
    publish = function() end,
    subs = {},
    sessions = {},
    pending = {},
    owed = {},
    -- the running slots' handles (begin with a path, defer): each joins again at a claim that left
    -- it without a live session (rejoin_all)
    handles = {},
    -- a slot's after-step, run detached under its terminal's environment in its folder
    run_step = opts.run_step or function(argv, h)
      local okr, rerr = pcall(vim.system, argv, { env = h.run_env, cwd = h.cwd, detach = true })
      if not okr then pcall(function() require("auto-agents.log").warn("crew", h.codename .. "'s setup step failed to start: " .. tostring(rerr)) end) end
    end,
    -- the log of what a join did: never a second notice
    log = opts.log or function(msg) pcall(function() require("auto-agents.log").info("crew", msg) end) end,
    -- the fallback's jobs, typed into their agents' terminals once each (auto-agents.fallback)
    type_once = opts.type_once or function(codename, key, text, topts)
      return require("auto-agents.fallback").type_once(codename, key, text, topts)
    end,
    -- the crew send's verb call, from inside the todo notifier's daemon.run (crew_send)
    rpc = opts.rpc or function(method, params) return require("auto-core.todo.daemon").rpc(method, params) end,
  }
  _s = st
  -- the todo notifier sends crew agents' assignments through crew_send
  local notifier = opts.notifier
  if notifier == nil then
    local ok, n = pcall(require, "auto-core.todo.notifier")
    notifier = ok and n or false
  end
  if notifier and type(notifier.set_crew_recipient) == "function" then
    pcall(notifier.set_crew_recipient, M.crew_send)
    st.notifier = notifier
  end
  local events = opts.events
  if events == nil then
    local ok, ev = pcall(require, "auto-core.events")
    events = ok and ev or false
  end
  st.events = events or nil
  if events then
    st.publish = function(topic, payload) pcall(events.publish, topic, payload) end
    pcall(events.register_topics, "auto-agents", {
      [M.TOPIC_CLAIMED] = { doc = "This Neovim holds its crew scope in the AutoDoc daemon.",
        payload = "{ scope = string, epoch = integer, reattached = boolean }", publishers = { "auto-agents" } },
    })
    -- every connection to the daemon claims or reattaches; a lost one leaves the scope to the lease
    table.insert(st.subs, events.subscribe("autodoc.session:connected", function()
      if not live(st) then return end
      st.dormant = false
      if st.status == "claiming" then return end -- the claim in flight answers for this connection
      claim(st, st.status ~= "idle" and st.epoch or nil)
    end))
  end
  st.augroup = vim.api.nvim_create_augroup("auto-agents.crew", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", { group = st.augroup, callback = function() M.release() end })
  local sess = session(st)
  if sess and sess.is_ready and sess.is_ready() then claim(st) end
  return true
end

-- certain is an inbox.send refusal that stored nothing: the notifier hands it to its fallback instead.
local function certain(c)
  return c == M.CODE_UNREACHABLE or c == M.CODE_INBOX_TOO_LARGE or c == M.CODE_INBOX_KEY_REUSED
    or c == M.CODE_NO_RECIPIENT or c == M.CODE_KEY_REUSED or c == M.CODE_TOO_LARGE or c == M.CODE_AMBIGUOUS
    or c == M.CODE_STALE_EPOCH or c == M.CODE_SCOPE_BUSY or c == M.CODE_BAD_CREDENTIAL
    or c == M.CODE_INVALID_PARAMS or c == M.CODE_METHOD_NOT_FOUND
end

---crew_send is the todo notifier's crew hook (auto-core notifier.set_crew_recipient, ADR 1793489028
---§4.7): it sends an assignment to name through AutoDoc's crew under this Neovim's claim, keyed by the
---notifier's message id mid, so a repeat is the same send: the user's own as the user (inbox.send,
---never rung); one an agent made (how.by, as the daemon recorded it) from that agent, with the peer
---marker (inbox.forward, by how.store, how.seq and how.task), never as the user's.
---Unrung, the daemon queues it and wakes the agent as for any mail (a stopped one gets its host's
---fallback); one refused for certain goes to the notifier's own fallback (auto-agents.fallback).
---It is the one sender of an assignment Neovim sees: this Neovim's todos.assign, and one no surface
---sends (a bare `autodoc --call todos.add`). The notifier asks it only for an assignment of this
---scope, of no scope, or of this instance. A scoped one is sent by the bare name, which the daemon
---resolves in this scope first. An unscoped one (how.unscoped) was made by no project, and every
---Neovim resolves a bare name in its own scope first, so the first to send would pick the recipient:
---it is sent only when crew.list shows exactly one live profile of that name, to name@scope, and
---is otherwise not sent (false). Runs inside the notifier's daemon.run. Answers:
---  - true: sent (queued for the recipient, woken as any mail), or handed over;
---  - false: refused for certain (no such agent, ambiguous, unreachable, a reused key, a stale
---    epoch, an older daemon): the notifier hands it to its fallback (auto-agents.fallback);
---  - "retry": any other answer, its outcome unknown: the notifier asks again with the same mid;
---  - nil: no scope held here, so nothing was asked.
---@param name string the assignee's name
---@param mid string the notifier's message id: the send's key
---@param msg table { kind, subject, body }
---@param how table|nil { unscoped = boolean, by = string|nil, store = string|nil, seq = integer|nil, task = string|nil }
---@return boolean|string|nil
function M.crew_send(name, mid, msg, how)
  local st = _s
  local scope, epoch = M.held()
  if not st or not scope or type(name) ~= "string" or name == "" then return nil end
  if type(mid) ~= "string" or mid == "" or type(msg) ~= "table" then return nil end
  local to = name
  if type(how) == "table" and how.unscoped then
    local book, lerr = st.rpc("crew.list", {})
    if lerr ~= nil then
      if certain(code(lerr)) then return false end
      return "retry"
    end
    local found = {}
    for _, e in ipairs(type(book) == "table" and book or {}) do
      if type(e) == "table" and e.codename == name and e.presence == "live" and type(e.scope) == "string" then
        found[#found + 1] = e.scope
      end
    end
    if #found ~= 1 then return false end -- none, or two projects' agents: the no-notice rule stands
    to = name .. "@" .. found[1]
  end
  local by = type(how) == "table" and type(how.by) == "string" and how.by ~= "" and how.by or nil
  local err
  if by and type(how.store) == "string" and how.store ~= "" and type(how.task) == "string" and how.task ~= "" then
    -- an agent made it: the daemon sends it from that agent, as it recorded the assignment (store,
    -- seq, task), with the peer marker, never as the user's; the window's feed sends its own so too
    _, err = st.rpc("inbox.forward", { scope, st.run, epoch, how.store, tonumber(how.seq) or 0, how.task, { to },
      msg.body, mid, msg.kind, msg.subject })
  elseif by then
    return false -- an agent's assignment that names no change to forward: never sent as the user's
  else
    _, err = st.rpc("inbox.send", { scope, st.run, epoch, { to }, msg.body, mid, msg.kind, msg.subject, false })
  end
  if err == nil then return true end
  local c = code(err)
  if c == M.CODE_HANDED_OVER then return true end
  if certain(c) then return false end
  return "retry"
end

---session_of is codename's live crew session in this Neovim, under the scope and epoch held:
---{ id, codename, kind, prompts (whether its setup reports its prompts) }, or nil.
---@param codename string
---@return table|nil
function M.session_of(codename)
  local st = _s
  if not st then return nil end
  for _, s in pairs(st.sessions) do
    if s.codename == codename and s.scope == st.scope and s.epoch == st.epoch then return s end
  end
  return nil
end

---_run_for_tests is this process's run token while a scope is set up (tests only).
function M._run_for_tests() return _s and _s.run end

---stop forgets the scope without releasing it (tests, a reload): its lease lapses on its own.
function M.stop()
  local st = _s
  if not st then return end
  st.status = "stopped"
  next_attempt(st)
  for _, sub in ipairs(st.subs or {}) do
    if st.events then pcall(st.events.unsubscribe, sub) end
  end
  if st.augroup then pcall(vim.api.nvim_del_augroup_by_id, st.augroup) end
  if st.notifier then pcall(st.notifier.set_crew_recipient, nil) end
  _s = nil
end

return M
