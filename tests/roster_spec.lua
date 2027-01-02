-- Headless tests for one agent, one name (auto-agents.roster): where a name is given, and where a slot
-- starts. Run:
--   nvim --headless -u NONE -l tests/roster_spec.lua
--
-- The terminal is a fake that records what it is built with. Everything else is the plugin's own code.
--   [1] `agent rename` refuses a name, and a title, another slot has, whatever its case; the slot's own
--       is no other's; what was refused changes nothing
--   [2] the wizard refuses the same for a new agent, its name and its title, and asks again
--   [3] edited in its own slot, an agent keeps a name it shares from before; moved to another slot by the
--       wizard, or given a third's, it doesn't
--   [4] a name twice in the roster: the lower slot starts, the higher doesn't, with one error that names
--       both; renamed, it starts
--   [5] the one that runs comes first, whatever its slot, and by the name it was started with
--   [6] slots with no name start, however many
--   [7] a start that waits holds its name, whatever the roster says by then, and gives it up when it fails
--   [8] the name that a renamed agent still goes by is not given to another until that one has ended
--   [9] the wizard looks at the name again when it saves
--   [10] a slot whose agent is starting is not moved, swapped or removed
local script_path = debug.getinfo(1).source:sub(2)
local project_root = vim.fn.fnamemodify(script_path, ":p:h:h")
local plugins_root = vim.fn.fnamemodify(project_root, ":h:h")
local core_root = vim.env.AUTO_CORE_ROOT or (plugins_root .. "/auto-core.nvim/main")
if not vim.env.AUTO_CORE_ROOT and vim.fn.isdirectory(core_root) == 0 then
  core_root = plugins_root .. "/auto-core.nvim"
end
for _, p in ipairs({ project_root, core_root, vim.fn.expand("~/.local/share/nvim/lazy") .. "/plenary.nvim" }) do
  if vim.fn.isdirectory(p) == 1 then vim.opt.runtimepath:prepend(p) end
end
vim.o.columns, vim.o.lines, vim.o.swapfile, vim.o.hidden = 200, 60, false, true

-- what a start and a save write goes under one temporary folder
local work = vim.fn.tempname()
for _, d in ipairs({ "", "/home", "/state", "/data", "/config", "/cache", "/project", "/bin" }) do vim.fn.mkdir(work .. d, "p") end
vim.env.HOME = work .. "/home"
vim.env.XDG_STATE_HOME = work .. "/state"
vim.env.XDG_DATA_HOME = work .. "/data"
vim.env.XDG_CONFIG_HOME = work .. "/config"
vim.env.XDG_CACHE_HOME = work .. "/cache"
vim.env.PATH = work .. "/bin:" .. vim.env.PATH
vim.cmd.cd(work .. "/project")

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

local real_terminal = require("auto-agents.terminal")
local meanwhile -- what happens, once, while the next start waits
package.loaded["auto-agents.terminal"] = setmetatable({
  resolve_provider = function()
    local f = meanwhile
    meanwhile = nil
    if f then f() end
    return "fake"
  end,
  new = function()
    local buf, alive = vim.api.nvim_create_buf(false, true), true
    return setmetatable({
      start = function(_, winid)
        if winid and vim.api.nvim_win_is_valid(winid) then vim.api.nvim_win_set_buf(winid, buf) end
        return buf
      end,
      is_alive = function() return alive end,
      get_bufnr = function() return buf end,
      kill = function() alive = false end,
    }, { __index = function() return function() end end })
  end,
}, { __index = real_terminal })

local notices = {}
vim.notify = function(msg, level) notices[#notices + 1] = { msg = tostring(msg), level = level } end

local aa = require("auto-agents")
local setup_ok, setup_err = pcall(aa.setup, {
  panel = { side = "right", min_width = 50, max_width = 120, editor_floor = 30, percentage = 0.30, slot_count = 9 },
  agents = { bootstrap = {} },
  kb = {},
  term = { enabled = false },
})
ok("setup returns without error", setup_ok, setup_err)
aa.state.config.panel.slot_count = 9
aa.sync_slot_count()

local function roster(rows)
  for s, term in pairs(aa.state.slot_terminals) do
    term:kill()
    aa.state.slot_terminals[s] = nil
  end
  for _, r in ipairs(rows) do r.kind, r.cmd = "generic", { "cat" } end
  aa.state.config.agents.bootstrap = rows
  return rows
end
local function at(slot)
  for _, e in ipairs(aa.state.config.agents.bootstrap) do
    if e.slot == slot then return e end
  end
end

-- [1] agent rename
do
  roster({ { slot = 1, name = "zen" }, { slot = 2, name = "ichigo", title = "Strawberry" }, { slot = 3, name = "gold" } })
  for _, c in ipairs({ { "zen", "a name" }, { "ZEN", "a name in capitals" }, { "strawberry", "a title" }, { " zen ", "a name between blanks" } }) do
    local done, why = aa.rename_slot(3, c[1])
    ok(("[1] %s another slot has is refused, and its slot named"):format(c[2]), done == false and type(why) == "string"
      and why:find(c[1]:lower():find("zen") and "slot 1" or "slot 2", 1, true) ~= nil and at(3).name == "gold", tostring(why))
  end
  ok("[1] its own, in other letters, is taken", aa.rename_slot(3, "Gold") == true and at(3).name == "Gold")
  ok("[1] one nobody has is taken", aa.rename_slot(3, "vision") == true and at(3).name == "vision")
  local done, why = aa.rename_slot(7, "new")
  ok("[1] a slot with no agent is no matter of a name", done == false and why == nil, tostring(why))
  local admin = require("auto-agents.panel.admin")
  local buf = admin.get_or_create_buffer()
  admin.dispatch("agent rename 3 zen")
  local said = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  ok("[1] the admin slot says why", said:find("agent rename: slot 1 is called zen already", 1, true) ~= nil, said)
end

-- wizard runs the add or edit wizard with these answers and gives what it said; one answer a field
local wizard = require("auto-agents.panel.wizard")
local specs = require("auto-agents.panel.wizard_specs")
local function run(mode, slot, answers)
  local said = {}
  local spec = specs.agent(mode, slot)
  spec.on_complete = function(values) said.values = values end
  wizard.start(spec, function(l) vim.list_extend(said, l) end)
  for _, a in ipairs(answers) do wizard.feed(a) end
  wizard.cancel()
  said.text = table.concat(said, "\n")
  return said
end

-- [2] and [3] the wizard
do
  roster({ { slot = 1, name = "zen" }, { slot = 2, name = "ichigo", title = "Strawberry" }, { slot = 5, name = "Zen" } })
  local function step(text) local _, n = text:gsub("is called", "") return n end
  local s = run("add", nil, { "3", "generic", "Ichigo" })
  ok("[2] a new agent with another's name is refused", s.text:find("! slot 2 is called Ichigo already", 1, true) ~= nil, s.text)
  s = run("add", nil, { "3", "generic", "gold", "STRAWBERRY", "zen", "Gold" })
  ok("[2] and with another's title, or a title that is another's name; its own name is no other's", step(s.text) == 2, s.text)
  s = run("add", nil, { "3", "generic", "", "" })
  ok("[2] with no name there is nothing to refuse", step(s.text) == 0, s.text)
  s = run("edit", 5, { "5", "generic", "Zen", "" })
  ok("[3] edited in its slot, an agent keeps the name it shares", step(s.text) == 0, s.text)
  s = run("edit", 5, { "6", "generic", "Zen" })
  ok("[3] written to another slot it is a second of that name", step(s.text) == 1, s.text)
  s = run("edit", 5, { "5", "generic", "ichigo" })
  ok("[3] and a third's name is refused", step(s.text) == 1, s.text)
end

-- start focuses a slot, and answers whether it runs and the errors it gave
local function start(slot)
  local before, errors = #notices, {}
  aa.open(true)
  aa.focus_slot(slot)
  for i = before + 1, #notices do
    if notices[i].level == vim.log.levels.ERROR then errors[#errors + 1] = notices[i].msg end
  end
  local term = aa.state.slot_terminals[slot]
  return term ~= nil and term:is_alive(), errors
end

-- [4] a name twice in the roster
do
  roster({ { slot = 2, name = "zen" }, { slot = 4, name = "Zen" } })
  aa.state.focused_slot = 2
  local runs, errors = start(2)
  ok("[4] the lower slot starts", runs and #errors == 0, vim.inspect(errors))
  runs, errors = start(4)
  ok("[4] the higher doesn't, with one error that names both slots and what to do", not runs and #errors == 1
    and errors[1]:find("slot 4 did not start: slot 2 is called Zen too", 1, true) ~= nil and errors[1]:find("agent rename 4", 1, true) ~= nil, vim.inspect(errors))
  if aa.state.slot_terminals[2] then aa.state.slot_terminals[2]:kill() end
  ok("[4] nor while the lower one isn't running", not start(4))
  ok("[4] renamed, it starts", aa.rename_slot(4, "ichigo") and start(4))
end

-- [5] the one that runs comes first
do
  local rows = roster({ { slot = 4, name = "zen" } })
  aa.state.focused_slot = 4
  ok("[5] an agent starts", start(4))
  rows[2] = { slot = 2, name = "zen", kind = "generic", cmd = { "cat" } } -- by hand, and read again
  local runs, errors = start(2)
  ok("[5] another of its name, in a lower slot, doesn't while it runs", not runs and #errors == 1 and errors[1]:find("slot 4", 1, true) ~= nil, vim.inspect(errors))
  rows[1].name = "gold"
  ok("[5] nor when the one that runs was renamed since: it goes on under the name it has", not start(2))
  aa.state.slot_terminals[4]:kill()
  aa.state.focused_slot = 2 -- else opening the panel starts slot 4 again, under its new name
  ok("[5] once that one has ended, it starts", start(2))
end

-- [6] no names
do
  roster({ { slot = 1 }, { slot = 2 }, { slot = 3, name = "" }, { slot = 4, name = "" } })
  aa.state.focused_slot = 1
  ok("[6] agents with no name start, however many", start(1) and start(2) and start(3) and start(4), vim.inspect(notices[#notices]))
end

-- [7] a start that waits
do
  local rows = roster({ { slot = 2, name = "ana" }, { slot = 3, name = "ichigo" } })
  aa.state.focused_slot = 2
  local second, errors
  meanwhile = function()
    rows[1].name, rows[2].name = "bob", "ana" -- by hand, and read again
    second, errors = start(3)
  end
  local first = start(2)
  ok("[7] another doesn't start under the name of one that is starting", first and second == false and #errors == 1
    and errors[1]:find("slot 3 did not start: slot 2 is called ana too", 1, true) ~= nil, vim.inspect({ first, second, errors }))

  rows = roster({ { slot = 2, name = "ana" }, { slot = 3, name = "ichigo" } })
  aa.state.focused_slot = 2
  local function broken()
    meanwhile = broken -- each time
    error("no terminal")
  end
  meanwhile = broken
  pcall(start, 2)
  meanwhile = nil
  first = aa.state.slot_terminals[2] ~= nil
  rows[1].name, rows[2].name = "bob", "ana"
  aa.state.focused_slot = 3
  second, errors = start(3)
  ok("[7] and once that start has failed, it does", not first and second, vim.inspect({ first, second, errors }))

  roster({ { slot = 2 } })
  aa.state.focused_slot = 2
  local started, inner = 0, nil
  meanwhile = function()
    meanwhile = function() started = started + 1 end
    inner = start(2)
  end
  ok("[7] a slot with no name has one start at a time too", start(2) and inner == false and started == 0, vim.inspect({ inner, started }))
  meanwhile = nil
end

-- [8] a name that is still in use
do
  roster({ { slot = 2, name = "ana" }, { slot = 3, name = "ichigo" } })
  aa.state.focused_slot = 2
  start(2)
  aa.rename_slot(2, "bob")
  local done, why = aa.rename_slot(3, "Ana")
  ok("[8] a rename to it is refused, with why", done == false and why == "slot 2's agent goes by Ana until it is started again: two agents can't have one name", tostring(why))
  local s = run("add", nil, { "4", "generic", "ana" })
  ok("[8] and the wizard refuses it", s.text:find("! slot 2's agent goes by ana until", 1, true) ~= nil, s.text)
  ok("[8] the agent's own slot may have it back", aa.rename_slot(2, "ana") and aa.rename_slot(2, "bob"))
  if aa.state.slot_terminals[2] then aa.state.slot_terminals[2]:kill() end
  ok("[8] once that agent has ended, it is free", aa.rename_slot(3, "ana") == true)
end

-- [9] the wizard's save, with what another hand did to the roster after the title was given
do
  local function saved(mode, slot, answers, hand)
    local said, spec = {}, specs.agent(mode, slot)
    wizard.start(spec, function(l) vim.list_extend(said, l) end)
    for _, a in ipairs(answers) do wizard.feed(a) end
    hand(aa.state.config.agents.bootstrap)
    for _ = 1, 30 do
      if not wizard.is_active() then break end
      wizard.feed("")
    end
    return not wizard.is_active() and table.concat(said, "\n") or "the wizard is still open"
  end
  local function added(row)
    return function(rows)
      row.kind, row.cmd = "generic", { "cat" }
      rows[#rows + 1] = row
    end
  end
  local function refused(text, why) return text:find("! " .. why, 1, true) ~= nil and text:find("nothing saved", 1, true) ~= nil end

  roster({ { slot = 2, name = "zen" } })
  local text = saved("add", nil, { "4", "generic", "ana", "" }, added({ slot = 3, name = "Ana" }))
  ok("[9] a name that another slot got meanwhile is not saved", refused(text, "slot 3 is called ana already") and at(4) == nil, text)

  roster({ { slot = 2, name = "zen" } })
  text = saved("add", nil, { "4", "generic", "ana", "" }, added({ slot = 4, name = "ichigo" }))
  ok("[9] a slot that was taken meanwhile is not written over", refused(text, "slot 4 is already taken") and at(4).name == "ichigo", text)

  local rows = roster({ { slot = 2, name = "zen" } })
  text = saved("edit", 2, { "2", "generic", "zen", "" }, function() rows[1].slot = 3 end)
  ok("[9] an agent moved away while it was edited is not made twice", refused(text, "slot 2 has changed since") and at(2) == nil and at(3).name == "zen", text)

  rows = roster({ { slot = 2, name = "zen" } })
  text = saved("edit", 2, { "2", "generic", "kim", "" }, function()
    rows[1].slot = 3
    added({ slot = 2, name = "bob" })(rows)
  end)
  ok("[9] nor is one written over that came into its slot", refused(text, "slot 2 has changed since") and at(2).name == "bob" and at(3).name == "zen", text)

  roster({ { slot = 2, name = "zen" }, { slot = 3, name = "Zen" } })
  text = saved("edit", 2, { "2", "generic", "zen", "" }, function() end)
  ok("[9] edited in its own slot with nothing changed, it is saved with the name it shares", text:find("Slot 2 updated", 1, true) ~= nil, text)
end

-- [10] slots while one is starting
do
  roster({ { slot = 2, name = "ana" }, { slot = 3, name = "ichigo" } })
  aa.state.focused_slot = 3
  start(3)
  local running, tried = aa.state.slot_terminals[3], {}
  aa.state.focused_slot = 2
  meanwhile = function()
    for name, f in pairs({
      ["moved"] = function() return aa.move_slot(2, 4) end,
      ["swapped"] = function() return aa.move_slot(3, 2, true) end,
      ["removed"] = function() return aa.remove_slot(2) end,
    }) do tried[name] = { f() } end
  end
  local runs = start(2)
  for _, name in ipairs({ "moved", "swapped", "removed" }) do
    local got = tried[name] or {}
    ok(("[10] a slot whose agent is starting is not %s"):format(name), got[1] == false and tostring(got[2]):find("slot 2's agent is starting", 1, true) ~= nil, vim.inspect(got))
  end
  ok("[10] and both agents are where they were", runs and aa.state.slot_terminals[3] == running and running:is_alive()
    and (at(2) or {}).name == "ana" and (at(3) or {}).name == "ichigo")
  ok("[10] once it runs, they may be", aa.move_slot(3, 2, true) and (at(2) or {}).name == "ichigo" and aa.remove_slot(3) and at(3) == nil)
end

vim.fn.delete(work, "rf")
io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
if fail > 0 then os.exit(1) end
