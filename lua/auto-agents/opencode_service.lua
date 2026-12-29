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
---  * A command line handed to a shell (`bash -lc opencode`) is never read. A word after the line
---    is the shell's and not OpenCode's, so asking `--version` there would start OpenCode itself.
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

-- the shells that take a command line to run after an option ending in c (`sh -c`, `bash -lc`)
local SHELLS = {
  sh = true, bash = true, zsh = true, dash = true, ksh = true, mksh = true, ash = true, fish = true,
  csh = true, tcsh = true, nu = true, elvish = true, xonsh = true, pwsh = true, powershell = true,
}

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

---hands is whether o, an option of the shell named shell, is followed by the command line that
---shell runs. A POSIX shell's options are letters in a cluster, c among them wherever it stands
---(-c, -lc, -cx), or --command. PowerShell's are words, and it takes any beginning of -Command
---(-c, -com), in any case.
---@param shell string
---@param o string
---@return boolean
local function hands(shell, o)
  if shell == "pwsh" or shell == "powershell" then
    local l = o:lower()
    return #l >= 2 and ("-command"):sub(1, #l) == l
  end
  return o == "--command" or o:find("^%-%l*c%l*$") ~= nil
end

---line is the command line cmd hands a shell to run, or nil when cmd's own words are the command:
---a shell before any word named opencode, and after it, wherever it stands, the option that hands
---it a line (hands), then the line, past a -- before it. No shell's other options are
---read, so none can hide the line: a shell given a script file and a -c of that script's own is
---taken for one too, and refused or started by what that word says. A word named opencode ends
---the search: the words after it are OpenCode's (`--continue, -c`).
---@param cmd string[]
---@return string|nil
local function line(cmd)
  for i, a in ipairs(cmd) do
    if named(a) then return nil end
    local shell = vim.fs.basename(a)
    if SHELLS[shell] and not a:find("=", 1, true) then -- SHELL=/bin/bash names none
      for j = i + 1, #cmd do
        local o = cmd[j]
        if named(o) then break end -- from here on the words are OpenCode's (its own -c among them)
        if vim.startswith(o, "--command=") then return o:sub(#"--command=" + 1) end
        if hands(shell, o) then
          local k = j + 1
          if cmd[k] == "--" then k = k + 1 end
          return cmd[k] or ""
        end
      end
    end
  end
  return nil
end

---commands is the simple commands of text, a command line a shell reads, each as its words with
---quotes and escapes taken out, as a POSIX shell splits them: a ; & | a newline or a parenthesis
---outside quotes ends a command, and a # at a word's start ends the line (a comment). Nothing is
---expanded. Another shell's own syntax is read by the same rules: what they miss is refused.
---@param text string
---@return string[][]
local function commands(text)
  local out, words, word = {}, {}, nil
  local function endword()
    if word ~= nil then words[#words + 1] = word end
    word = nil
  end
  local function endcommand()
    endword()
    if #words > 0 then out[#out + 1] = words end
    words = {}
  end
  local i, n = 1, #text
  while i <= n do
    local c = text:sub(i, i)
    if c == " " or c == "\t" then
      endword()
    elseif c == "\n" or c == ";" or c == "|" or c == "&" or c == "(" or c == ")" then
      endcommand()
    elseif c == "#" and word == nil then
      break
    elseif c == "'" then
      local j = text:find("'", i + 1, true) or (n + 1)
      word = (word or "") .. text:sub(i + 1, j - 1)
      i = j
    elseif c == '"' then
      word = word or ""
      i = i + 1
      while i <= n and text:sub(i, i) ~= '"' do
        if text:sub(i, i) == "\\" and i < n then i = i + 1 end
        word = word .. text:sub(i, i)
        i = i + 1
      end
    elseif c == "\\" then
      i = i + 1
      word = (word or "") .. text:sub(i, i)
    else
      word = (word or "") .. c
    end
    i = i + 1
  end
  endcommand()
  return out
end

---says is whether text, a command line a shell reads, runs its OpenCode off the shared server by
---its own words: one of its simple commands has a word named opencode and, among that command's
---words after it and before a bare --, --standalone or --server. A flag in a comment, in another
---command of the line, or before the word named opencode, is not OpenCode's.
---@param text string
---@return boolean
local function says(text)
  for _, words in ipairs(commands(text)) do
    local at
    for i, w in ipairs(words) do
      if not at then
        if named(w) then at = i end
      elseif w == "--" then
        break
      elseif own(w) then
        return true
      end
    end
  end
  return false
end

---folder is whether a is a path to a directory, seen from cwd.
---@param a string
---@param cwd string
---@return boolean
local function folder(a, cwd)
  if not a:find("/", 1, true) then return false end
  return vim.fn.isdirectory(a:sub(1, 1) == "/" and a or vim.fs.joinpath(cwd, a)) == 1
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
---command line handed to a shell says the flag inside that line, or is refused.
---@param cmd string[]
---@param env table|nil
---@param cwd string
---@return string[]|nil, string|nil
function M.argv(cmd, env, cwd)
  local script = line(cmd)
  if script then
    if says(script) then return {} end
    return nil, ("its command hands a shell the line to run, and a word after that line would not reach OpenCode: put %s, %s, after opencode inside the line")
      :format(M.FLAG, WHAT)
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
