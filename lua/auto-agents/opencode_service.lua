---auto-agents.opencode_service: an OpenCode agent is kept off OpenCode's shared background server.
---
---From OpenCode 2 a plain `opencode` is a client of one background server for the user
---(`opencode serve --service`), started by whichever OpenCode came first and kept with that one's
---environment, after it ends too. The server is where an agent's work runs: its tools, its MCP
---servers (the crew's mail among them), its plugins, and the config its environment carries
---(OPENCODE_CONFIG_CONTENT: the folders it may read). So a second OpenCode agent, in this Neovim or
---another, acts as the first: under its crew session and mail, its editor token, its workspace and
---its grants. `opencode --standalone` runs a server of its own, which ends with it, under its own
---environment: an OpenCode whose `--help` names the flag is started with it, with a crew setup or
---without (AutoDoc's setup gives OpenCode no server of its own).
---
---The probe (auto-agents.cli_probe) has three answers: takes the flag, lacks it (an OpenCode before
---the shared server, which runs its own), or unknown (not found, failing, or past its time).
---Unknown refuses the start, saying why: either way of starting it could be wrong.
---@module 'auto-agents.opencode_service'

local probe = require("auto-agents.cli_probe")

local M = {}

M.TIMEOUT_MS = 5000 -- each run of the CLI (a mise shim runs mise first)
M.FLAG = "--standalone"

---argv is what an OpenCode agent adds to its command: { "--standalone" } when its OpenCode takes
---the flag, {} when it predates it, and nil and why when that can't be told (the start is then
---refused). A command that already says --standalone, or names its server with --server, adds
---nothing.
---@param cmd string[]
---@param env table|nil
---@param cwd string
---@return string[]|nil, string|nil
function M.argv(cmd, env, cwd)
  for _, a in ipairs(cmd) do
    if a == M.FLAG or a == "--server" or vim.startswith(a, "--server=") then return {} end
  end
  local has, why = probe.takes_flag(cmd[1], M.FLAG, env, cwd, M.TIMEOUT_MS)
  if has == nil then
    return nil, ("can't tell whether OpenCode takes %s, which gives an agent a server of its own instead of OpenCode's shared one (%s): start it again")
      :format(M.FLAG, why)
  end
  return has and { M.FLAG } or {}
end

---Test seam: forget the kept answers.
function M._reset_for_tests() probe._reset_for_tests() end

return M
