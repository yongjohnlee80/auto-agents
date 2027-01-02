---auto-agents.hand: what the user hands an agent (a buffer, a selection, a change asked for, paths, a
---line of the admin slot), and what an agent's mail left for the user to know.
---
---NOTHING IS TYPED INTO AN AGENT. What its terminal shows can't be seen from here: it may be a
---permission, a question with choices, a folder to trust. A paste lands in it as its answer's text, and
---an Enter answers it. Nor is it safe where the agent's prompts are reported: a report comes after its
---prompt, and one can open between the look and the key. So no code of auto-agents writes into a slot's
---terminal (tests/no_typing_spec.lua keeps the list of what writes into any), and:
---  * an agent with a live crew session gets it as the user's mail, which wakes it, and which it reads
---    when it is free;
---  * any other gets nothing: the text is on the clipboard, for the user to paste where they see it fits.
---
---@module 'auto-agents.hand'

local M = {}

---The kinds that read their own mail (core/crew's ReadsItsMail).
M.READS_MAIL = { claude = true, codex = true, agy = true, opencode = true, junie = true }

M.MAX_SHOWN = 300 -- characters of a text shown in a notice
M.MAX_LEFT = 2000 -- of a message that nobody else has any more (M.waiting)

---The seams of a test: notify(msg, level), copy(text) → where it is or nil, run(fn, done) as
---auto-core.todo.daemon's, crew (auto-agents.crew), key() → a send's own key.
---@type table
M._deps = {}

local _n = 0

local function notify(msg, level)
  if M._deps.notify then return M._deps.notify(msg, level) end
  vim.notify(msg, level or vim.log.levels.INFO, { title = "auto-agents" })
end

-- copy puts text where the user can paste it from: the clipboard, else Neovim's own register.
local function copy(text)
  if M._deps.copy then return M._deps.copy(text) end
  if vim.fn.has("clipboard") == 1 then
    local ok = pcall(vim.fn.setreg, "+", text)
    local got, now = pcall(vim.fn.getreg, "+")
    if ok and got and now == text then return "on the clipboard" end
  end
  vim.fn.setreg('"', text)
  return "in Neovim's unnamed register"
end

local function crew() return M._deps.crew or require("auto-agents.crew") end

-- new_key is a send's own key, this Neovim's alone: a repeat of a send is another send.
local function new_key()
  if M._deps.key then return M._deps.key() end
  _n = _n + 1
  local ok, inst = pcall(function() return require("auto-core.instance").id() end)
  return ("hand-%s-%d-%d"):format(ok and inst or tostring(vim.fn.getpid()), vim.uv.hrtime(), _n)
end

---line is text on one line, controls stripped, cut for a notice (at most, MAX_SHOWN when nil).
---@param text any
---@param most integer|nil
---@return string
function M.line(text, most)
  return require("auto-agents.sanitize").sanitize(text, most or M.MAX_SHOWN) or ""
end

---keep puts text on the clipboard, for a reason the user typed that no send took; where it is.
---@param text string
---@return string
function M.keep(text) return copy(text) end

-- by_hand leaves text to the user, for name, whom no mail reaches.
local function by_hand(name, text, why)
  local where = copy(text)
  notify(("%s: %s, and nothing is typed into an agent. The text is %s, so paste it there yourself"):format(name, why, where),
    vim.log.levels.WARN)
end

---unsent tells the user of a send to name that wasn't taken for certain, its text left to them: refused
---(sent false, or nil for no scope held here), or its outcome unknown ("retry", or one that raised).
---@param name string
---@param text string
---@param ok boolean whether the send answered at all
---@param sent any its answer, as crew_send's
function M.unsent(name, text, ok, sent)
  if ok and sent ~= "retry" then return by_hand(name, text, "its mail didn't take it") end
  local where = copy(text) -- NOTE: the daemon may have it: a second copy is the user's to judge
  notify(("It isn't known whether %s got it: look there before you send it again. The text is %s"):format(name, where),
    vim.log.levels.WARN)
end

---to_agent hands msg to the agent of slot: as the user's mail, or, where no mail reaches it, left on the
---clipboard. Answers false and why, telling nobody, when the slot has no running agent or there is
---nothing to hand over; else true, and the user is told what came of it.
---@param slot integer
---@param msg { subject: string|nil, body: string }
---@return boolean ok, string|nil why
function M.to_agent(slot, msg)
  local aa = require("auto-agents")
  if type(msg) ~= "table" or type(msg.body) ~= "string" or msg.body == "" then return false, "there is nothing to hand over" end
  local term = aa.state and aa.state.slot_terminals and aa.state.slot_terminals[slot]
  if not (term and term:is_alive()) then return false, ("slot %s has no running agent"):format(tostring(slot)) end
  local name = aa.slot_name(slot)
  if not name then return false, ("slot %s has no agent"):format(tostring(slot)) end
  local session = crew().session_of(name)
  if not (session and M.READS_MAIL[session.kind]) then
    by_hand(name, msg.body, session and "it takes no mail" or "it has no mail session, or none yet")
    return true
  end
  local run = M._deps.run
  if not run then
    local ok, daemon = pcall(require, "auto-core.todo.daemon")
    run = ok and daemon.run or nil
  end
  if not run then
    by_hand(name, msg.body, "AutoDoc's daemon can't be reached")
    return true
  end
  local key = new_key()
  run(function()
    return crew().crew_send(name, key, { kind = "message", subject = msg.subject, body = msg.body })
  end, function(ok, sent)
    if ok and sent == true then
      notify(("%s has it in its mail, and reads it when it is free"):format(name))
    else
      M.unsent(name, msg.body, ok, sent)
    end
  end)
  return true
end

---waiting is what the user is told of a job that a daemon before AutoDoc v0.3.25 gave this Neovim to
---type: mail that codename didn't read in time. A kind that reads its mail has it waiting. For any
---other the daemon has withdrawn it, and the job's text is the message: the user's, then.
---@param job { codename: string, from: string|nil, text: string|nil }
---@param kind string|nil the crew's kind of the agent, when known
---@return string
function M.waiting(job, kind)
  local from, who = M.line(job.from), M.line(job.codename)
  if kind and not M.READS_MAIL[kind] then
    return ("%s reads no mail, and nothing is typed into an agent. Hand it over yourself, if it fits. From %s: %s")
      :format(who, from, M.line(job.text, M.MAX_LEFT))
  end
  return ("%s hasn't read its mail from %s. It may be showing a question; it reads its mail once that is answered")
    :format(who, from)
end

return M
