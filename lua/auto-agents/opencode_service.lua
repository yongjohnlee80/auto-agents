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
---Which OpenCode a command runs is asked of the command (auto-agents.cli_probe reads a help):
---
---  * A command that starts with a word named opencode runs that one; the rest are its words.
---  * Behind a launcher (`env FOO=bar opencode`, `mise exec opencode -- opencode`) each word named
---    opencode is read through the words before it, in order, until one answers as OpenCode. One
---    whose help is another program's was that program's own argument. A folder named opencode is
---    an argument, and is never read.
---  * With no such word the first word is read: a launcher that runs it, or an OpenCode of another
---    name.
---  * A command that starts a shell before any word named opencode (`bash -lc opencode`) is never
---    read. A word after a shell's line is the shell's and not OpenCode's, so asking `--version`
---    there would start OpenCode itself. It starts only in one form, the shell handed one line
---    that is OpenCode's own invocation with the flag in it (`bash -lc 'opencode --standalone'`);
---    any other use of a shell is refused, and nothing is run to find out.
---
---A refusal names what was read by its first and last words alone (cli_probe.shown): the words
---between are the user's own, an environment value given inline among them.
---
---A help is OpenCode's own only with a line that begins with its command and what it takes:
---`opencode <subcommand> [flags]` from 2, `opencode [project]` before it. A help that only mentions
---opencode (a wrapper's `Usage: run-opencode`) is another program's. There are three answers: takes
---the flag (a line of its own names it); before it (`opencode [project]`, the OpenCodes before the
---shared server, which run their own); or unknown (not found, failing, past its time, or not
---OpenCode's). Unknown refuses the start, saying why and what to do: either way of starting it
---could be wrong.
---@module 'auto-agents.opencode_service'

local probe = require("auto-agents.cli_probe")

local M = {}

M.TIMEOUT_MS = 5000 -- each run of the CLI (a mise shim runs mise first)
M.FLAG = "--standalone"

local WHAT = "which gives an agent a server of its own instead of OpenCode's shared one"

-- the shells. A command that starts one of these before any word named opencode is a shell's
local SHELLS = {
  sh = true, bash = true, zsh = true, dash = true, ksh = true, mksh = true, ash = true, fish = true,
  csh = true, tcsh = true, nu = true, elvish = true, xonsh = true, pwsh = true, powershell = true,
}
-- the option with which a shell is handed one line to run, and the options that may stand before
-- it: those that change nothing of how the line is read. PowerShell's are words, in any case
local HANDS = { ["-c"] = true, ["-lc"] = true, ["-ic"] = true, ["-lic"] = true, ["-ilc"] = true, ["--command"] = true }
local BEFORE = { ["-l"] = true, ["-i"] = true, ["--login"] = true }
local POWERSHELL = { pwsh = true, powershell = true }
local PS_HANDS = { ["-c"] = true, ["-command"] = true }
local PS_BEFORE = { ["-noprofile"] = true, ["-nologo"] = true, ["-noninteractive"] = true }

---named is whether a's file name is opencode. A NAME=value is no program, whatever its value
---names (DEMO=/opt/opencode).
---@param a string
---@return boolean
local function named(a) return vim.fs.basename(a) == "opencode" and not a:find("=", 1, true) end

---own is whether a is a word that keeps an OpenCode off the shared server by itself: --standalone,
---or a server named with --server.
---@param a string
---@return boolean
local function own(a)
  return a == M.FLAG or vim.startswith(a, M.FLAG .. "=") or a == "--server" or vim.startswith(a, "--server=")
end

---folder is whether a is a path to a directory, seen from cwd.
---@param a string
---@param cwd string
---@return boolean
local function folder(a, cwd)
  if not a:find("/", 1, true) then return false end
  return vim.fn.isdirectory(a:sub(1, 1) == "/" and a or vim.fs.joinpath(cwd, a)) == 1
end

---shell is where cmd starts a shell: the index of its first word named as one, before any word
---named opencode, or nil when it starts none. A NAME=value names none (SHELL=/bin/bash), and a
---folder of that name is an argument.
---@param cmd string[]
---@param cwd string
---@return integer|nil
local function shell(cmd, cwd)
  for i, a in ipairs(cmd) do
    if named(a) then return nil end
    if SHELLS[vim.fs.basename(a)] and not a:find("=", 1, true) and not folder(a, cwd) then return i end
  end
  return nil
end

---line is the one line cmd hands the shell at index i to run, when cmd is that and nothing more:
---the shell, any of the few options that change no reading of the line, one option that hands it
---the line, and the line as cmd's last word. nil for any other use of a shell: another option, a
---script file, a word after the line (which the shell takes, not the line's command).
---@param cmd string[]
---@param i integer
---@return string|nil
local function line(cmd, i)
  local ps = POWERSHELL[vim.fs.basename(cmd[i])] == true
  local function is(set, pset, o) return o ~= nil and (ps and pset[o:lower()] or not ps and set[o]) == true end
  local j = i + 1
  while is(BEFORE, PS_BEFORE, cmd[j]) do j = j + 1 end
  if not is(HANDS, PS_HANDS, cmd[j]) then return nil end
  if #cmd ~= j + 1 then return nil end
  return cmd[j + 1]
end

---words is text's words as a shell splits a line that has nothing in it but words: at blanks,
---with '…' and "…" each holding one piece of a word.
---@param text string
---@return string[]
local function words(text)
  local out, word = {}, nil
  local i, n = 1, #text
  while i <= n do
    local c = text:sub(i, i)
    if c == " " or c == "\t" then
      if word ~= nil then out[#out + 1] = word end
      word = nil
    elseif c == "'" or c == '"' then
      local j = text:find(c, i + 1, true) or (n + 1)
      word = (word or "") .. text:sub(i + 1, j - 1)
      i = j
    else
      word = (word or "") .. c
    end
    i = i + 1
  end
  if word ~= nil then out[#out + 1] = word end
  return out
end

---literal is whether text, the line a shell is handed, is OpenCode's own invocation and keeps it
---off the shared server: nothing in it that a shell expands, redirects, joins, escapes or takes
---for a comment, so it is one command and its words; opencode its first word, or its first after
---exec; and --standalone or --server among the words after it, before a bare --. A line a shell
---could read another way is not one: the flag in it might not be OpenCode's.
---@param text string
---@return boolean
local function literal(text)
  if text:find("[;&|()<>$`#!*?%[%]{}~\\\n\r]") then return false end
  local w = words(text)
  local at = w[1] == "exec" and 2 or 1
  if not w[at] or not named(w[at]) then return false end
  for k = at + 1, #w do
    if w[k] == "--" then return false end
    if own(w[k]) then return true end
  end
  return false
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
---the flag, {} when it predates it, and nil and why when that can't be told or the flag can't be
---added (the start is then refused). A command whose own words already say --standalone, or name
---its server with --server, adds nothing, and nothing is run. A command that ends its options
---with -- can't take the flag after it: with an OpenCode that takes the flag, it is refused. A
---command that starts a shell is the one form literal takes, or is refused, with nothing run.
---@param cmd string[]
---@param env table|nil
---@param cwd string
---@return string[]|nil, string|nil
function M.argv(cmd, env, cwd)
  local at_shell = shell(cmd, cwd)
  if at_shell then
    local text = line(cmd, at_shell)
    if text and literal(text) then return {} end
    return nil, ("its command starts a shell, which can't be asked what its OpenCode takes, and a word added after its line would not reach OpenCode: give the command as opencode and its own words, with no shell, or as the shell, -c and one line that is only opencode and its words with %s among them (`bash -lc 'opencode %s'`); %s is what %s")
      :format(M.FLAG, M.FLAG, M.FLAG, WHAT:gsub("^which ", ""))
  end
  -- where the words named opencode stand
  local at = {}
  for i, a in ipairs(cmd) do
    if named(a) and not folder(a, cwd) then at[#at + 1] = i end
  end
  if at[1] == 1 then at = { 1 } end -- the command starts with opencode itself: the rest are its words
  -- with no word named opencode the first word is read, and since none says where OpenCode's words
  -- begin, the command's own flag counts wherever it stands
  local anywhere = #at == 0
  if anywhere then
    at = { 1 }
    for i = 2, #cmd do
      if own(cmd[i]) then return {} end
    end
  elseif said(cmd, at[1] + 1) then
    return {}
  end
  local words
  for _, i in ipairs(at) do
    words = vim.list_slice(cmd, 1, i)
    local help, why = probe.help(words, env, cwd, M.TIMEOUT_MS, function(h) return reads(h) ~= nil end)
    if not help then
      return nil, ("can't tell whether OpenCode takes %s, %s (%s): start it again, or put %s in its command")
        :format(M.FLAG, WHAT, why, M.FLAG)
    end
    local kind = reads(help)
    if kind then
      local explicit, ended = said(cmd, i + 1)
      if anywhere then explicit, ended = false, vim.tbl_contains(cmd, "--") end
      if explicit or kind == "before" then return {} end
      if ended then
        return nil, ("its command ends its options with --, so %s, %s, can't be added after it: put %s before the --")
          :format(M.FLAG, WHAT, M.FLAG)
      end
      return { M.FLAG }
    end
    -- another program's help: this word was that program's own argument, and the next one is read
  end
  return nil, ("can't tell whether its command runs an OpenCode that takes %s, %s (`%s --help` doesn't read as OpenCode's): put %s in its command, or start the command with opencode itself")
    :format(M.FLAG, WHAT, probe.shown(words), M.FLAG)
end

---Test seam: forget the kept answers.
function M._reset_for_tests() probe._reset_for_tests() end

return M
