---auto-agents.roster — one agent, one name.
---
---An agent's `name` is its codename: its crew session, its mail, its folder, its editor token and a
---task's assignee all go by it, so two agents of one name would be one agent to all of them. Its
---`title`, when it has one, is what its tab says instead; two tabs that say the same can't be told
---apart. A name or a title that another slot has is therefore not taken, where the user gives it (the
---wizard, `agent rename`). A roster file edited by hand may still hold one twice: then the second
---agent doesn't start, and says why (init.start_main_slot_terminal).
---
---Case and the blanks around a name make no difference: "Zen" and "zen" are one name to a person.
---
---@module 'auto-agents.roster'

local M = {}

---@param s any
---@return string|nil
local function folded(s)
  if type(s) ~= "string" then return nil end
  s = vim.fn.tolower(vim.trim(s))
  return s ~= "" and s or nil
end

---same is whether two names are one to a person.
---@param a any
---@param b any
---@return boolean
function M.same(a, b)
  a = folded(a)
  return a ~= nil and a == folded(b)
end

local function entries()
  local cfg = require("auto-agents").state.config
  return (cfg and cfg.agents and cfg.agents.bootstrap) or {}
end

---running is the name each slot's agent goes by now: one that runs, or is starting. That is the name it
---was started with; a rename in the roster since is its next start's.
---@return table<integer, string>
local function running()
  local state, out = require("auto-agents").state, {}
  for s, term in pairs(state.slot_terminals or {}) do
    if term.agent_name and term.is_alive and term:is_alive() then out[s] = term.agent_name end
  end
  for s, name in pairs(state.slot_spawning or {}) do
    if type(name) == "string" then out[s] = name end
  end
  return out
end

---refuses is why slot's agent can't be called text, or nil when it can: another slot's agent has it, as
---its name or as its title, or goes by it still though it was renamed since.
---@param slot integer|nil
---@param text string|nil
---@return string|nil
function M.refuses(slot, text)
  for _, e in ipairs(entries()) do
    if e.slot ~= slot and (M.same(e.name, text) or M.same(e.title, text)) then
      return ("slot %s is called %s already: two agents can't have one name"):format(tostring(e.slot), vim.trim(text))
    end
  end
  for s, name in pairs(running()) do
    if s ~= slot and M.same(name, text) then
      return ("slot %d's agent goes by %s until it is started again: two agents can't have one name"):format(s, vim.trim(text))
    end
  end
  return nil
end

---namesake is the slot of another agent that has slot's name, and comes before it: one that runs or is
---starting under that name, else the one in the lower slot. nil when slot's agent may start.
---@param slot integer
---@param name string|nil
---@return integer|nil
function M.namesake(slot, name)
  for s, its in pairs(running()) do
    if s ~= slot and M.same(its, name) then return s end
  end
  for _, e in ipairs(entries()) do
    if type(e.slot) == "number" and e.slot < slot and M.same(e.name, name) then return e.slot end
  end
  return nil
end

return M
