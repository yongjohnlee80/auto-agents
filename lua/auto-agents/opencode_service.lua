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
---The help read (auto-agents.cli_probe) is the one of the OpenCode the command runs: the command's
---words through the one named opencode, a launcher before it included (`env FOO=bar opencode`), or,
---with no such word, its first word, taken for a launcher that runs it. There are three answers:
---takes the flag; lacks it (an OpenCode before the shared server, which runs its own), which is
---said only of a help that reads as OpenCode's; or unknown (not found, failing, past its time, or
---a help that isn't OpenCode's: a launcher's own). Unknown refuses the start, saying why and what
---to do: either way of starting it could be wrong.
---@module 'auto-agents.opencode_service'

local probe = require("auto-agents.cli_probe")

local M = {}

M.TIMEOUT_MS = 5000 -- each run of the CLI (a mise shim runs mise first)
M.FLAG = "--standalone"

---launch is the words that start cmd's OpenCode, for the probe to read its help through: cmd up to
---the first word whose file name is opencode, or, with none, cmd's first word; and where the words
---after it begin.
---@param cmd string[]
---@return string[] words, integer after
local function launch(cmd)
  for i, a in ipairs(cmd) do
    if vim.fs.basename(a) == "opencode" then return vim.list_slice(cmd, 1, i), i + 1 end
  end
  return { cmd[1] }, 2
end

local WHAT = "which gives an agent a server of its own instead of OpenCode's shared one"

---argv is what an OpenCode agent adds to its command: { "--standalone" } when its OpenCode takes
---the flag, {} when it predates it, and nil and why when that can't be told or the flag can't be
---added (the start is then refused). A command whose own words already say --standalone, or name
---its server with --server, adds nothing, and nothing is run. A command that ends its options
---with -- can't take the flag after it: with an OpenCode that takes the flag, it is refused.
---@param cmd string[]
---@param env table|nil
---@param cwd string
---@return string[]|nil, string|nil
function M.argv(cmd, env, cwd)
  local words, after = launch(cmd)
  local ended = false
  for i = after, #cmd do
    local a = cmd[i]
    if a == "--" then
      ended = true -- the words after it are no options
      break
    end
    if a == M.FLAG or vim.startswith(a, M.FLAG .. "=") or a == "--server" or vim.startswith(a, "--server=") then
      return {}
    end
  end
  local help, why = probe.help(words, env, cwd, M.TIMEOUT_MS)
  if not help then
    return nil, ("can't tell whether OpenCode takes %s, %s (%s): start it again, or put %s in its command")
      :format(M.FLAG, WHAT, why, M.FLAG)
  end
  if not help:lower():find("opencode", 1, true) then
    return nil, ("can't tell whether its command runs an OpenCode that takes %s, %s (`%s --help` doesn't read as OpenCode's): put %s in its command, or start the command with opencode itself")
      :format(M.FLAG, WHAT, table.concat(words, " "), M.FLAG)
  end
  if not help:find(M.FLAG, 1, true) then return {} end -- an OpenCode before the shared server
  if ended then
    return nil, ("its command ends its options with --, so %s, %s, can't be added after it: put %s before the --")
      :format(M.FLAG, WHAT, M.FLAG)
  end
  return { M.FLAG }
end

---Test seam: forget the kept answers.
function M._reset_for_tests() probe._reset_for_tests() end

return M
