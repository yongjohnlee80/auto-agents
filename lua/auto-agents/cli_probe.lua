---auto-agents.cli_probe: whether an agent's CLI, as its start will run it, takes a flag.
---
---Some CLIs keep one shared background server for the user, started by whichever agent came first
---and kept with that one's environment (Codex's daemon, OpenCode's service). Each has a flag that
---keeps an agent off it, and the builds before the shared server lack the flag. Their safeguards
---(auto-agents.codex_daemon, auto-agents.opencode_service) ask here which build a start will run.
---
---The probe has three answers: takes the flag, lacks it, or unknown (not found, failing, or past its
---time), with why. An answer is kept by the binary, its time, its `--version` line and the flag,
---read as the start will run it (the agent's env and folder), since a shim (mise's) picks the CLI by
---both; a failure is never kept.
---@module 'auto-agents.cli_probe'

local M = {}

---@type table<string, boolean>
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

---run is bin's output for arg, within ms, or nil and why.
local function run(bin, arg, env, cwd, ms)
  local ok, res = pcall(function()
    return vim.system({ bin, arg }, { cwd = cwd, env = env, text = true, timeout = ms }):wait()
  end)
  if not ok then return nil, ("%s %s: %s"):format(bin, arg, tostring(res)) end
  if res.code ~= 0 or res.signal ~= 0 then
    return nil, ("%s %s: exit %s%s"):format(bin, arg, tostring(res.code),
      res.signal ~= 0 and (", signal " .. tostring(res.signal)) or "")
  end
  return res.stdout or ""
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
  local path = (env and env.PATH) or vim.env.PATH or ""
  local bin = find(program, path, cwd)
  if not bin then return nil, ("no %s on PATH"):format(program) end
  local st = vim.uv.fs_stat(bin)
  local version = run(bin, "--version", env, cwd, ms)
  local key
  if version and vim.trim(version) ~= "" and st then
    key = table.concat({ bin, tostring(st.mtime.sec), tostring(st.mtime.nsec), vim.trim(version), flag }, "\0")
    if _known[key] ~= nil then return _known[key] end
  end
  local help, why = run(bin, "--help", env, cwd, ms)
  if not help then return nil, why end
  local has = help:find(flag, 1, true) ~= nil
  if key then _known[key] = has end
  return has
end

---Test seam: forget the kept answers.
function M._reset_for_tests() _known = {} end

return M
