---auto-agents.codex_daemon: a Codex agent with no crew setup is kept off Codex's shared daemon.
---
---A plain `codex` attaches to Codex's own shared app-server (`codex app-server --managed-daemon`),
---started by whichever agent came first and kept with that one's environment: its commands then
---run under another agent's identity, its editor token and its mail context included (round 2, N1).
---AutoDoc's setup gives a Codex agent its own app-server, or `--no-daemon` (core/crew/setup.go
---codexSetup). With no setup at all (no crew scope held, an AutoDoc without crew setup, or a setup
---that failed), this does the same: a Codex whose `--help` names `--no-daemon` is started with it.
---
---The probe (auto-agents.cli_probe) has three answers, as AutoDoc's: takes the flag, lacks it (a
---Codex before it, with no shared daemon to keep off), or unknown (not found, failing, or past its
---time). Unknown refuses the start, saying why: either way of starting it could be wrong.
---@module 'auto-agents.codex_daemon'

local probe = require("auto-agents.cli_probe")

local M = {}

M.TIMEOUT_MS = 5000 -- each run of the CLI (a mise shim runs mise first)
M.FLAG = "--no-daemon"

---takes_flag is whether the Codex program, started in cwd with env (the agent's, over Neovim's),
---takes --no-daemon: true, false, or nil and why when that can't be told.
---@param program string
---@param env table|nil
---@param cwd string
---@return boolean|nil, string|nil
function M.takes_flag(program, env, cwd)
  return probe.takes_flag(program, M.FLAG, env, cwd, M.TIMEOUT_MS)
end

---argv is what a Codex agent with no crew setup adds to its command: { "--no-daemon" } when its
---Codex takes the flag, {} when it predates it, and nil and why when that can't be told (the start
---is then refused). A command that already says --no-daemon, or attaches elsewhere with --remote,
---adds nothing.
---@param cmd string[]
---@param env table|nil
---@param cwd string
---@return string[]|nil, string|nil
function M.argv(cmd, env, cwd)
  for _, a in ipairs(cmd) do
    if a == M.FLAG or a == "--remote" or vim.startswith(a, "--remote=") then return {} end
  end
  local has, why = M.takes_flag(cmd[1], env, cwd)
  if has == nil then
    return nil, ("can't tell whether Codex takes %s, which keeps an agent with no crew setup off Codex's shared daemon (%s): start AutoDoc so it gets a setup, or start it again")
      :format(M.FLAG, why)
  end
  return has and { M.FLAG } or {}
end

---Test seam: forget the kept answers.
function M._reset_for_tests() probe._reset_for_tests() end

return M
