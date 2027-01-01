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
---The flag is OpenCode's only where the command's words are known to reach it. Neovim starts a
---command's first word itself, with the rest as its words, so a command is read in three forms and
---no other:
---
---  * the program and its words (`opencode --model x`): the program is the command's first word;
---  * `env`, NAME=value words and nothing else, then the program (`env FOO=bar opencode`);
---  * `mise exec` or `mise x`, its tools, `--`, then the program (`mise exec opencode -- opencode`).
---
---The program is asked what it takes through those words (auto-agents.cli_probe reads its help), so
---the help read is the one of the OpenCode the start runs. It need not be named opencode: one of
---another name is OpenCode when its help reads as OpenCode's. A program named opencode whose own
---words say --standalone, or name its server with --server, is started as it is, and nothing is
---run. Of another name it is asked all the same: a shell under another name would take the word
---for its own.
---
---A command that starts a shell (`bash -lc 'opencode --standalone'`) is refused whatever its line
---says, and nothing is run to find out. The line is the shell's to read, after its startup files:
---opencode may be a function there, or found elsewhere, and a word after the line is the shell's.
---So nothing shows that the OpenCode it runs is given the flag. Any other launcher (`nice`, an
---`env` with options of its own) is read as the program, and refused when its help is not
---OpenCode's: what stands behind it is never run to find out.
---
---What this shows, and what it does not. A command's words reach its program, since Neovim starts
---it; and a program is taken for an OpenCode by its name when the command says the flag, by its
---help otherwise. Neither shows what the configured program does with its words. A `cmd` is the
---user's own: a wrapper named opencode that drops them is not seen, a program of another name is
---run with `--help` to be asked, and `env` and `mise` are read as the stock programs of those
---names. Every start asks anew, in its own environment and folder: no answer is kept from one
---start to the next.
---
---A refusal names what was read by its first and last words alone (cli_probe.shown): the words
---between are the user's own, an environment value given inline among them. A command whose first
---word is a NAME=value is refused before anything is read, and shows none of it.
---
---A help is OpenCode's own only with a line that begins with its command and what it takes:
---`opencode <subcommand> [flags]` from 2, `opencode [project]` before it. A help that only mentions
---opencode (a wrapper's `Usage: run-opencode`) is another program's. There are three answers: takes
---the flag (a line of its own names it); before it (`opencode [project]`, the OpenCodes before the
---shared server, which run their own); or unknown (not found, failing, past its time, or not
---OpenCode's). Unknown refuses the start, saying why and what to do: either way of starting it
---could be wrong.
---
---An agent's OpenCode also runs without its tabs (without_tabs). OpenCode 2 keeps the list of them by
---folder, not by agent: two agents in one folder would share it, and one could go on with the
---other's conversation; and what is typed into the terminal goes to whichever tab shows.
---An agent whose command says --continue opens the folder's newest conversation, which may be that of
---another agent there, open in it at the time. The start goes on, with a notice (continues,
---init._continue_notice): the command is the user's own.
---
---@module 'auto-agents.opencode_service'

local probe = require("auto-agents.cli_probe")

local M = {}

M.TIMEOUT_MS = 5000 -- each run of the CLI (a mise shim runs mise first)
M.FLAG = "--standalone"

local WHAT = "which gives an agent a server of its own instead of OpenCode's shared one"
local FORMS = "start the command with opencode itself; before it there may be only env and NAME=value words, or mise exec, its tools and --"

-- the shells: a program of one of these names is refused, and never asked anything
local SHELLS = {
  sh = true, bash = true, zsh = true, dash = true, ksh = true, mksh = true, ash = true, fish = true,
  csh = true, tcsh = true, nu = true, elvish = true, xonsh = true, pwsh = true, powershell = true,
}

---own is whether a is a word that keeps an OpenCode off the shared server by itself: --standalone,
---or a server named with --server.
---@param a string
---@return boolean
local function own(a)
  return a == M.FLAG or vim.startswith(a, M.FLAG .. "=") or a == "--server" or vim.startswith(a, "--server=")
end

---option is whether a begins as an option does.
---@param a string
---@return boolean
local function option(a) return a:sub(1, 1) == "-" end

---program is where cmd's program stands: its first word, or the word after a launcher in one of
---the two forms that are read, `env NAME=value…` and `mise exec|x tool… --`. A launcher in any
---other form (an option of its own, no program after it, a NAME=value where the program should be)
---is the program itself: it is asked, and its help is not OpenCode's.
---@param cmd string[]
---@return integer
local function program(cmd)
  local first = vim.fs.basename(cmd[1])
  local i
  if first == "env" then
    i = 2
    while cmd[i] and cmd[i]:find("=", 1, true) and not option(cmd[i]) do i = i + 1 end
  elseif first == "mise" and (cmd[2] == "exec" or cmd[2] == "x") then
    i = 3
    while cmd[i] and not option(cmd[i]) do i = i + 1 end
    if cmd[i] ~= "--" then return 1 end
    i = i + 1
  else
    return 1
  end
  local a = cmd[i]
  if not a or option(a) or a:find("=", 1, true) then return 1 end
  return i
end

---reads is which OpenCode help is the help of: "takes" (a line of its own names the flag),
---"before" (an OpenCode before the shared server), or nil when it is not an OpenCode's own help.
---@param help string
---@return "takes"|"before"|nil
local function reads(help)
  local its, before, takes = false, false, false
  for l in help:gmatch("[^\r\n]+") do
    if l:find("^%s*opencode%s+[<%[]") then its = true end
    if l:find("^%s*opencode%s+%[project%]") then before = true end
    if (l .. " "):find("^%s*" .. vim.pesc(M.FLAG) .. "[%s,=]") then takes = true end
  end
  if not its then return nil end
  return (takes and "takes") or (before and "before") or nil
end

---said is whether cmd's words from index from, up to a bare --, keep it off the shared server
---themselves; and whether a -- ended them (the words after OpenCode's own -- are no options).
---@param cmd string[]
---@param from integer
---@return boolean said, boolean ended
local function said(cmd, from)
  for i = from, #cmd do
    if cmd[i] == "--" then return false, true end
    if own(cmd[i]) then return true, false end
  end
  return false, false
end

---argv is what an OpenCode agent adds to its command: { "--standalone" } when its OpenCode takes
---the flag, {} when it predates it or the command says it already, and nil and why when that
---can't be told or the flag can't be added (the start is then refused). A program named opencode
---whose own words say --standalone, or name its server with --server, adds nothing, and nothing
---is run. A command that ends its options with -- can't take the flag after it: with an OpenCode
---that takes the flag, it is refused. A command that starts a shell is refused, with nothing run.
---@param cmd string[]
---@param env table|nil
---@param cwd string
---@return string[]|nil, string|nil
function M.argv(cmd, env, cwd)
  if cmd[1]:find("=", 1, true) then
    return nil, ("its command starts with a NAME=value, which is no program, so nothing shows its OpenCode is given %s: put env before it (`env NAME=value opencode`)")
      :format(M.FLAG)
  end
  local at = program(cmd)
  local name = vim.fs.basename(cmd[at])
  if SHELLS[name] then
    return nil, ("its command starts a shell, and nothing shows that the OpenCode a shell's line runs is given %s: the line is the shell's to read, after its startup files, and a word added after it would be the shell's. Give the command as opencode and its own words, with no shell (`opencode %s`); %s is what %s")
      :format(M.FLAG, M.FLAG, M.FLAG, WHAT:gsub("^which ", ""))
  end
  local explicit, ended = said(cmd, at + 1)
  local direct = name == "opencode"
  if explicit and direct then return {} end
  local launch = vim.list_slice(cmd, 1, at)
  local help, why = probe.help(launch, env, cwd, M.TIMEOUT_MS)
  if not help then
    return nil, ("can't tell whether OpenCode takes %s, %s (%s): start it again, or %s")
      :format(M.FLAG, WHAT, why, direct and ("put %s in its command"):format(M.FLAG) or FORMS)
  end
  local kind = reads(help)
  if not kind then
    return nil, ("can't tell whether its command runs an OpenCode that takes %s, %s (`%s --help` doesn't read as OpenCode's): %s")
      :format(M.FLAG, WHAT, probe.shown(launch), direct and ("put %s in its command"):format(M.FLAG) or FORMS)
  end
  if explicit or kind == "before" then return {} end
  if ended then
    return nil, ("its command ends its options with --, so %s, %s, can't be added after it: put %s before the --")
      :format(M.FLAG, WHAT, M.FLAG)
  end
  return { M.FLAG }
end

---runs is whether cmd's program is named opencode, where a program is looked for (program). Nothing
---is run: it tells a slot of another kind (`generic`) that starts OpenCode all the same.
---@param cmd string[]|nil
---@return boolean
function M.runs(cmd)
  return type(cmd) == "table" and type(cmd[1]) == "string" and cmd[1] ~= "" and vim.fs.basename(cmd[program(cmd)]) == "opencode"
end

-- OpenCode's options that take the next word, and those that take none. 2.5.1's are from its help and its
-- own runs; --model, --agent, --port, --hostname and --fork are 1.x's, from its documents and not from a run.
local TAKES = {
  ["--session"] = true, ["-s"] = true, ["--prompt"] = true, ["-p"] = true, ["--server"] = true, ["--log-level"] = true,
  ["--model"] = true, ["-m"] = true, ["--agent"] = true, ["--port"] = true, ["--hostname"] = true,
}
local ALONE = { [M.FLAG] = true, ["--auto"] = true, ["--continue"] = true, ["-c"] = true, ["--print-logs"] = true, ["--fork"] = true }

---read is what cmd says to its OpenCode: whether it goes on with the folder's newest conversation, and the
---words that are no option's. unsure: one of those may be an option's word, after an option not known here.
---@param cmd string[]
---@return { continues: boolean, words: string[], unsure: boolean }
local function read(cmd)
  local out = { continues = false, words = {}, unsure = false }
  local unknown, ended = false, false
  local i = program(cmd) + 1
  while i <= #cmd do
    local a = cmd[i]
    if ended or not option(a) then
      out.words[#out.words + 1] = a
      out.unsure, unknown = out.unsure or unknown, false
    elseif a == "--" then
      ended, unknown = true, false
    elseif TAKES[a] then
      i, unknown = i + 1, false
    else
      if a == "--continue" or a == "-c" or a == "--continue=true" then out.continues = true end
      unknown = not ALONE[a] and not a:find("=", 1, true)
    end
    i = i + 1
  end
  return out
end

---continues is whether cmd starts OpenCode on the newest conversation of its folder, whoever's it is
---(--continue, -c). It does so beside a --session too (read on 2.5.1).
---@param cmd string[]
---@return boolean
function M.continues(cmd) return read(cmd).continues end

---folder is the folder an OpenCode started as cmd in cwd works in: cwd, or the one cmd names as its
---directory. nil when cmd doesn't show which: a word after an option that isn't known here may be the
---option's, and a word that is no folder is something else (a subcommand).
---@param cmd string[]|nil
---@param cwd string
---@return string|nil
function M.folder(cmd, cwd)
  if not cmd or not cmd[1] then return cwd end
  local said = read(cmd)
  local named = said.words[1]
  if not named then return cwd end
  if said.unsure or #said.words > 1 then return nil end
  local dir = named:sub(1, 1) == "/" and named or (cwd .. "/" .. named)
  return vim.fn.isdirectory(dir) == 1 and dir or nil
end

M.TABS_ENV = "OPENCODE_CLI_CONFIG_CONTENT" -- OpenCode 2's TUI merges it over the user's cli.json for one start

---without_tabs is the value of TABS_ENV that turns an agent's tabs off: what is set already (the
---agent's env, else Neovim's), kept but for the tabs' mode. nil and why when that can't be read; why
---never shows it. An OpenCode 1 doesn't read the variable.
---@param env table|nil
---@return string|nil value, string|nil why
function M.without_tabs(env)
  local set = (env or {})[M.TABS_ENV]
  if set == nil then set = vim.env[M.TABS_ENV] end
  local cfg = vim.empty_dict()
  if set ~= nil and set ~= "" then
    local ok, v = pcall(vim.json.decode, set)
    if not ok or type(v) ~= "table" or vim.islist(v) then -- {} is decoded as a dict, [] as a list
      return nil, M.TABS_ENV .. " is set and is not a JSON object"
    end
    cfg = v
  end
  if cfg.tabs ~= nil and (type(cfg.tabs) ~= "table" or vim.islist(cfg.tabs)) then
    return nil, M.TABS_ENV .. "'s tabs is not an object"
  end
  cfg.tabs = cfg.tabs or vim.empty_dict()
  cfg.tabs.mode = "off"
  return vim.json.encode(cfg)
end

return M
