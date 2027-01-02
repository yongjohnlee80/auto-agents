---auto-agents.fallback: an assignment the crew didn't take, told to the user (auto-core's todo
---notifier's fallback, set_fallback). Nothing is typed into the agent (auto-agents.hand says why).
---
---The notifier asks with the change's message id, the same on every retry. While no slot here runs the
---agent it is answered false, and asked again within the notifier's grace window, so an agent that is
---still starting gets its assignment as mail. Once a slot runs it and the crew still refuses, the user
---is told, once for an id.
---
---@module 'auto-agents.fallback'

local M = {}

---@type table<string, boolean>
local _told = {} -- the message ids the user was told of, in this Neovim

---The seam of a test.
M._notify = function(msg) vim.notify(msg, vim.log.levels.WARN, { title = "auto-agents" }) end

---notifier_handler is auto-core's todo-notifier fallback: delivery = { recipient =
---"agent:<name>[:<instance>]", key, subject, body }. True once the user was told; false and why when it
---isn't this Neovim's to tell, or not yet.
---@param delivery table
---@return boolean ok, string|nil why
function M.notifier_handler(delivery)
  if type(delivery) ~= "table" or type(delivery.recipient) ~= "string" then return false, "no recipient" end
  local name, instance = delivery.recipient:match("^agent:([^:]+):?(.*)$")
  if not name then return false, "not an agent: " .. delivery.recipient end
  if instance ~= "" then
    local ok, inst = pcall(function() return require("auto-core.instance").id() end)
    if ok and inst ~= instance then return false, "another Neovim's agent" end
  end
  local key = delivery.key
  if type(key) ~= "string" or key == "" then return false, "no key" end
  if _told[key] then return true end
  local aa = require("auto-agents")
  local slot = aa.slot_for_name(name)
  local term = slot and aa.state and aa.state.slot_terminals and aa.state.slot_terminals[slot]
  if not (term and term:is_alive()) then return false, ("no slot runs %s"):format(name) end
  local hand = require("auto-agents.hand")
  local what = hand.line(delivery.subject)
  if what == "" then what = hand.line(delivery.body) end
  if what == "" then return false, "nothing to tell" end
  _told[key] = true
  M._notify(("%s's mail didn't take a task's notice, and nothing is typed into an agent, so tell it yourself: %s"):format(name, what))
  return true
end

---attach hands the notifier its fallback, at setup, and starts it; detach takes the fallback back.
---The host that sets the notifier's hooks starts it: since auto-core v0.6.0 only auto-core's setup
---starts it otherwise, and a consumer such as autovim never calls that setup, so no assignment was
---ever read. start is idempotent, waits for VimEnter, and keeps `vim.g.auto_core_todo_notifier =
---false` off.
function M.attach()
  local ok, notifier = pcall(require, "auto-core.todo.notifier")
  if not ok then return end
  if type(notifier.set_fallback) == "function" then notifier.set_fallback(M.notifier_handler) end
  if type(notifier.start) == "function" then
    local oks, err = pcall(notifier.start)
    if not oks then
      pcall(function() require("auto-agents.log").warn("fallback", "the todo notifier didn't start: " .. tostring(err)) end)
    end
  end
end

function M.detach()
  local ok, notifier = pcall(require, "auto-core.todo.notifier")
  if ok and type(notifier.set_fallback) == "function" then notifier.set_fallback(nil) end
end

---Test seam: forget what the user was told.
function M._reset_for_tests() _told = {} end

return M
