-- Headless tests for auto-agents.fallback: an assignment the crew didn't take is told to the user, and
-- typed nowhere (auto-agents v0.4.9). Run:
--   nvim --headless -u NONE -l tests/fallback_spec.lua
--
--   [1] told once for an id: whose, and the task, on one line
--   [2] no slot runs the agent, or its program has ended: false and why, nobody told, and told later
--   [3] refused: no recipient, not an agent, another Neovim's, no id, nothing to tell
local script_path = debug.getinfo(1).source:sub(2)
local project_root = vim.fn.fnamemodify(script_path, ":p:h:h")
vim.opt.runtimepath:prepend(project_root)
package.path = project_root .. "/lua/?.lua;" .. project_root .. "/lua/?/init.lua;" .. package.path
vim.o.swapfile = false

local pass, fail = 0, 0
local function ok(name, cond, detail)
  if cond then
    pass = pass + 1
    io.stdout:write("  PASS  " .. name .. "\n")
  else
    fail = fail + 1
    io.stdout:write("  FAIL  " .. name .. (detail and ("\n        " .. tostring(detail)) or "") .. "\n")
  end
end

local alive = true
local term = setmetatable({ is_alive = function() return alive end }, {
  __index = function(_, k) error("the fallback reached for the terminal's " .. tostring(k)) end })
package.loaded["auto-agents"] = {
  state = { slot_terminals = { [2] = term } },
  slot_for_name = function(name) return name == "gold" and 2 or nil end,
}
package.loaded["auto-core.instance"] = { id = function() return "this" end }
local fb = require("auto-agents.fallback")
local told = {}
fb._notify = function(msg) told[#told + 1] = msg end

local function d(over)
  return vim.tbl_extend("force", { recipient = "agent:gold", key = "k1", subject = "Task: mend\nthe roof", body = "long\nbody" }, over or {})
end

do
  local done, why = fb.notifier_handler(d())
  ok("[1] told, which ends it", done == true and why == nil, tostring(why))
  ok("[1] whose, and the task, on one line, and that nothing is typed", #told == 1 and told[1]:find("gold's mail", 1, true) ~= nil
    and told[1]:find("Task: mend the roof", 1, true) ~= nil and told[1]:find("nothing is typed", 1, true) ~= nil
    and not told[1]:find("\n"), vim.inspect(told))
  ok("[1] the same id again: told no second time", fb.notifier_handler(d()) == true and #told == 1)
  fb.notifier_handler(d({ key = "k2", subject = "", recipient = "agent:gold:this" }))
  ok("[1] with no subject its body is told", #told == 2 and told[2]:find("long body", 1, true) ~= nil, vim.inspect(told))
end

do
  fb._reset_for_tests()
  told = {}
  local a, why = fb.notifier_handler(d({ recipient = "agent:zen" }))
  ok("[2] no slot runs it: false, why, nobody told", a == false and why:find("no slot runs zen", 1, true) ~= nil and #told == 0, tostring(why))
  alive = false
  local b = fb.notifier_handler(d())
  alive = true
  ok("[2] its program has ended: false, nobody told", b == false and #told == 0)
  ok("[2] asked again once it runs: told", fb.notifier_handler(d()) == true and #told == 1)
end

do
  told = {}
  for name, over in pairs({ ["no recipient"] = { recipient = 7 }, ["not an agent"] = { recipient = "user" },
    ["another Neovim's"] = { recipient = "agent:gold:other", key = "k3" }, ["no id"] = { key = "" },
    ["nothing to tell"] = { key = "k4", subject = "\n", body = "" } }) do
    local a, why = fb.notifier_handler(d(over))
    ok("[3] " .. name .. ": false and why", a == false and type(why) == "string", tostring(why))
  end
  ok("[3] nobody was told", #told == 0, vim.inspect(told))
end

io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
if fail > 0 then os.exit(1) end
os.exit(0)
