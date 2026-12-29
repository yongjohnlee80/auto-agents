---auto-agents.cli_probe: what an agent's CLI, as its start will run it, says it takes.
---
---Some CLIs keep one shared background server for the user, started by whichever agent came first
---and kept with that one's environment (Codex's daemon, OpenCode's service). Each has a flag that
---keeps an agent off it, and the builds before the shared server lack the flag. Their safeguards
---(auto-agents.codex_daemon, auto-agents.opencode_service) ask here which build a start will run.
---
---The probe reads the CLI's `--help`, or says why it can't (not found, failing, or past its time),
---naming what it ran by its first and last words only (shown): the words between are the user's.
---A help is kept by the binary, its time, the words it is started with and its `--version` line,
---read as the start will run it (the agent's env and folder), since a shim (mise's) picks the CLI by
---both; a failure is never kept, and a kept help its asker can't use (an empty one, or another
---program's) is read again at the next start. Asked about a flag, it has three answers: takes it, lacks it, or
---unknown, with why.
---@module 'auto-agents.cli_probe'

local M = {}

---@type table<string, string>
local _known = {}

---find is program as a shell in cwd with PATH path finds it: a path is taken as it is (relative to
---cwd); a name, the first executable of that name on path.
---@param program string
---@param path string
---@param cwd string
---@return string|nil
local function find(program, path, cwd)
  if program:find("/", 1, true) then
    local p = program:sub(1, 1) == "/" and program or vim.fs.joinpath(cwd, program)
    return vim.fn.executable(p) == 1 and p or nil
  end
  for d in (path or ""):gmatch("[^:]*") do
    if d == "" then d = "." end
    if d:sub(1, 1) ~= "/" then d = vim.fs.joinpath(cwd, d) end
    local p = vim.fs.joinpath(d, program)
    local st = vim.uv.fs_stat(p)
    if st and st.type == "file" and vim.fn.executable(p) == 1 then return p end
  end
  return nil
end

---shown is launch as a notice or a log may name it: its first word, the program, and the file
---name of its last, the CLI it runs. The words between, and the folders of the last, are the
---user's own (an environment value given inline, an option's value, a path) and may be secret.
---@param launch string[]
---@return string
function M.shown(launch)
  if #launch == 1 then return launch[1] end
  return launch[1] .. " … " .. vim.fs.basename(launch[#launch])
end

---run is the output of argv with arg after it, within ms, or nil and why; label is how the why
---names what was run (shown).
local function run(argv, arg, env, cwd, ms, label)
  local cmd = vim.list_slice(argv)
  cmd[#cmd + 1] = arg
  local said = label .. " " .. arg
  local ok, res = pcall(function()
    return vim.system(cmd, { cwd = cwd, env = env, text = true, timeout = ms }):wait()
  end)
  if not ok then return nil, ("%s: %s"):format(said, tostring(res)) end
  if res.code ~= 0 or res.signal ~= 0 then
    return nil, ("%s: exit %s%s"):format(said, tostring(res.code),
      res.signal ~= 0 and (", signal " .. tostring(res.signal)) or "")
  end
  return res.stdout or ""
end

---help is what launch prints for `--help`, started in cwd with env (the agent's, over Neovim's), or
---nil and why when it can't be read. launch is the words that start the CLI: its program alone
---({ "codex" }), or a launcher through the CLI it runs ({ "env", "FOO=bar", "opencode" }), so the
---help read is the one of the CLI the start runs. Each run is given ms (a mise shim runs mise
---first).
---accept, when given, says whether a help is one the asker can use. A kept help it refuses is
---read again, whoever it was kept for: a CLI that answered nothing once, with exit 0, is not held
---to that until its binary or version changes.
---@param launch string[]
---@param env table|nil
---@param cwd string
---@param ms integer
---@param accept (fun(help: string): boolean)|nil
---@return string|nil, string|nil
function M.help(launch, env, cwd, ms, accept)
  local path = (env and env.PATH) or vim.env.PATH or ""
  local bin = find(launch[1], path, cwd)
  if not bin then return nil, ("no %s on PATH"):format(launch[1]) end
  local argv = { bin }
  vim.list_extend(argv, launch, 2)
  local st = vim.uv.fs_stat(bin)
  local label = M.shown(launch)
  local version = run(argv, "--version", env, cwd, ms, label)
  local key
  if version and vim.trim(version) ~= "" and st then
    key = table.concat({ bin, tostring(st.mtime.sec), tostring(st.mtime.nsec), vim.trim(version), table.concat(launch, "\0", 2) }, "\0")
    local kept = _known[key]
    if kept ~= nil and (not accept or accept(kept)) then return kept end
  end
  local help, why = run(argv, "--help", env, cwd, ms, label)
  if not help then return nil, why end
  if key then _known[key] = help end
  return help
end

---takes_flag is whether program, started in cwd with env (the agent's, over Neovim's), names flag in
---its `--help`: true, false, or nil and why when that can't be told. Each run of the CLI is given ms
---(a mise shim runs mise first).
---@param program string
---@param flag string
---@param env table|nil
---@param cwd string
---@param ms integer
---@return boolean|nil, string|nil
function M.takes_flag(program, flag, env, cwd, ms)
  local help, why = M.help({ program }, env, cwd, ms)
  if not help then return nil, why end
  return help:find(flag, 1, true) ~= nil
end

---Test seam: forget the kept answers.
function M._reset_for_tests() _known = {} end

return M
