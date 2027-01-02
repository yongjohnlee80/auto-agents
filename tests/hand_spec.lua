-- Headless tests for auto-agents.hand: what the user hands an agent goes as their mail, or is left on
-- the clipboard, and is typed nowhere (auto-agents v0.4.9). Run:
--   nvim --headless -u NONE -l tests/hand_spec.lua
--
--   [1] an agent with a live crew session of a kind that reads mail: one send, from the user, its own key
--   [2] no session, or a kind that reads no mail: nothing sent, the text on the clipboard, and it is said
--   [3] the mail refuses it: the clipboard. Its outcome unknown: said so, and the clipboard
--   [4] no running agent, or nothing to hand over: false and why, nobody told, nothing copied
--   [5] no daemon to send by: the clipboard
--   [6] with no clipboard it is in Neovim's own register, and that is said
--   [7] no notice names a key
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
local function term()
  return setmetatable({ is_alive = function() return alive end }, {
    __index = function(_, k) error("something reached for the terminal's " .. tostring(k)) end })
end
package.loaded["auto-agents"] = {
  state = { slot_terminals = { [1] = term(), [2] = term(), [3] = term() } },
  slot_name = function(n) return ({ "cody", "shelly", "late" })[n] end,
}
local hand = require("auto-agents.hand")
local w, all = nil, {}
local function world(answer)
  w = { sent = {}, told = {}, copied = {} }
  hand._deps = {
    notify = function(msg) w.told[#w.told + 1] = msg; all[#all + 1] = msg end,
    copy = function(text) w.copied[#w.copied + 1] = text; return "on the clipboard" end,
    run = function(fn, done) done(true, fn()) end,
    crew = {
      session_of = function(name)
        return ({ cody = { id = "s1", kind = "codex" }, shelly = { id = "s2", kind = "generic" } })[name]
      end,
      crew_send = function(name, key, msg, how)
        w.sent[#w.sent + 1] = { name = name, key = key, msg = msg, how = how }
        return answer
      end,
    },
  }
end
local BODY = "look\nat this"

do
  world(true)
  local done = hand.to_agent(1, { subject = "S", body = BODY })
  local a = w.sent[1] or { msg = {} }
  ok("[1] sent once, whole, as a message from the user", done == true and #w.sent == 1 and a.name == "cody" and a.msg.body == BODY
    and a.msg.subject == "S" and a.msg.kind == "message" and a.how == nil, vim.inspect(w.sent))
  ok("[1] the user is told, and the clipboard left alone", #w.told == 1 and w.told[1]:find("cody has it in its mail", 1, true) ~= nil
    and #w.copied == 0, vim.inspect(w.told))
  hand.to_agent(1, { body = BODY })
  ok("[1] handed over again it is another send", #w.sent == 2 and w.sent[1].key ~= w.sent[2].key and w.sent[1].key ~= "", vim.inspect(w.sent))
end

for slot, want in pairs({ [2] = { "shelly", "it takes no mail" }, [3] = { "late", "it has no mail session, or none yet" } }) do
  local name, why = want[1], want[2]
  world(true)
  local done = hand.to_agent(slot, { subject = "S", body = BODY })
  ok("[2] " .. name .. ": nothing sent, the text on the clipboard, and said", done == true and #w.sent == 0 and w.copied[1] == BODY
    and #w.told == 1 and w.told[1]:find(name .. ": " .. why, 1, true) ~= nil and w.told[1]:find("on the clipboard", 1, true) ~= nil,
    vim.inspect(w))
end

for _, answer in ipairs({ false, vim.NIL }) do
  world(answer ~= vim.NIL and answer or nil)
  hand.to_agent(1, { body = BODY })
  ok("[3] refused (" .. tostring(answer) .. "): on the clipboard, and said", #w.sent == 1 and w.copied[1] == BODY and #w.told == 1
    and w.told[1]:find("didn't take it", 1, true) ~= nil, vim.inspect(w))
end
world("retry")
hand.to_agent(1, { body = BODY })
ok("[3] outcome unknown: said so, the text on the clipboard, not sent again", #w.sent == 1 and w.copied[1] == BODY
  and w.told[1]:find("isn't known whether cody got it", 1, true) ~= nil, vim.inspect(w))
world(true)
hand._deps.run = function(_, done) done(false, "raised") end
hand.to_agent(1, { body = BODY })
ok("[3] a send that raised is no known outcome either", w.copied[1] == BODY and w.told[1]:find("isn't known", 1, true) ~= nil, vim.inspect(w))

do
  world(true)
  alive = false
  local a, why = hand.to_agent(1, { body = BODY })
  alive = true
  local b = hand.to_agent(7, { body = BODY })
  local c = hand.to_agent(1, { body = "" })
  ok("[4] false and why, nobody told, nothing sent or copied", a == false and why:find("no running agent", 1, true) ~= nil and b == false
    and c == false and #w.told + #w.sent + #w.copied == 0, vim.inspect({ why, w }))
end

do
  world(true)
  hand._deps.run = nil
  package.loaded["auto-core.todo.daemon"] = nil
  package.preload["auto-core.todo.daemon"] = function() error("no auto-core") end
  hand.to_agent(1, { body = BODY })
  package.preload["auto-core.todo.daemon"] = nil
  ok("[5] no daemon to send by: the clipboard", #w.sent == 0 and w.copied[1] == BODY and w.told[1]:find("can't be reached", 1, true) ~= nil,
    vim.inspect(w))
end

do
  world(true)
  hand._deps.copy = nil
  vim.fn.setreg('"', "before")
  local has = vim.fn.has
  vim.fn.has = function(f) if f == "clipboard" then return 0 end return has(f) end
  hand.to_agent(2, { body = BODY })
  vim.fn.has = has
  ok("[6] with no clipboard: in Neovim's own register, and said", vim.fn.getreg('"') == BODY
    and w.told[1]:find("unnamed register", 1, true) ~= nil, vim.inspect({ vim.fn.getreg('"'), w.told }))
end

all[#all + 1] = hand.waiting({ codename = "cody", from = "jarvis\n" }, "codex")
all[#all + 1] = hand.waiting({ codename = "co\27[31mdy", from = "jarvis" }, "codex")
ok("[7] a codename is cleaned as the sender is", all[#all]:find("co dy hasn't read", 1, true) ~= nil, vim.inspect(all[#all]))
all[#all + 1] = hand.waiting({ codename = "shelly", from = "jarvis", text = "hi\nthere" }, "generic")
local named = vim.tbl_filter(function(m) return m:find("Enter", 1, true) or m:lower():find("press", 1, true) or m:find("\n") end, all)
ok("[7] no notice names a key, and each is one line", #all > 8 and #named == 0, vim.inspect(named))

io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
if fail > 0 then os.exit(1) end
os.exit(0)
