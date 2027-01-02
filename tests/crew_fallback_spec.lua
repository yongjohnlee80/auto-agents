--- Tests for auto-agents.crew's part in AutoDoc's fallback (r15 P4): mail the crew couldn't get
--- received in time comes back to this Neovim, the recipient's host, as jobs (mail.fallbacks),
--- which it types nowhere (auto-agents.hand), tells the user of, and reported
--- (mail.fallback_done). Run with:
---   nvim --headless -u NONE -l tests/crew_fallback_spec.lua
---
--- A fake autodoc.session answers as the test says; the typing is a fake type_once that, as the real
--- one, types a key once and answers true for a key typed before.
---   [1] a daemon before protocol 42 is never asked for jobs
---   [2] a daemon of 42 is asked once the scope is held: scope, run token, epoch, the wait
---   [3] a job is typed nowhere: it is reported unknown, and the user is told whose mail waits
---   [4] a job offered again (its report lost) is reported again, and told of once
---   [5] the message of an agent that reads no mail, which the daemon has withdrawn, is shown to the user
---   [6] a daemon without the verb, or a lost epoch, ends the asking; any other failure asks again

local script_path = debug.getinfo(1).source:sub(2)
local project_root = vim.fn.fnamemodify(script_path, ":p:h:h")
vim.opt.runtimepath:prepend(project_root)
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

local crew = require("auto-agents.crew")

-- ── fakes ───────────────────────────────────────────────────────────────────

local function new_world(opts)
  opts = opts or {}
  local w = { calls = {}, notices = {}, timers = {}, subs = {}, answer = {} }
  w.client = {
    can = function() return true end,
    hello = function() return { store_id = "store-1", protocol = opts.protocol or 42 } end,
    addr = function() return "/run/autodoc.sock" end,
  }
  w.session = {
    is_ready = function() return true end,
    client = function() return w.client end,
    call = function(method, params, cb)
      w.calls[#w.calls + 1] = { method = method, params = vim.deepcopy(params) }
      local a = w.answer[method]
      local res, err
      if type(a) == "function" then res, err = a(params) else res, err = a, nil end
      cb(res, err)
    end,
    workspace_of = function() return nil end,
    primary_workspace = function() return nil end,
    workspace = function() return nil end,
    workspaces = function(cb) cb({}, nil) end,
  }
  w.events = {
    register_topics = function() end,
    publish = function() end,
    subscribe = function(topic, fn) w.subs[topic] = fn; return topic end,
    unsubscribe = function(topic) w.subs[topic] = nil end,
  }
  w.tick = function()
    local due = w.timers
    w.timers = {}
    for _, fn in ipairs(due) do fn() end
  end
  w.of = function(method)
    local out = {}
    for _, c in ipairs(w.calls) do if c.method == method then out[#out + 1] = c end end
    return out
  end
  w.answer["crew.claim"] = { epoch = 5 }
  w.answer["crew.renew"] = {}
  w.answer["crew.release"] = {}
  w.answer["mail.fallback_done"] = {}
  w.answer["mail.fallbacks"] = function()
    local jobs = w.jobs or {}
    w.jobs = nil
    return { jobs = jobs }
  end
  assert(crew.setup({
    session = w.session, events = w.events, env = { AUTOVIM_PROJECT = "alpha" }, project_key = "k1", proc = "",
    notify = function(msg) w.notices[#w.notices + 1] = msg end,
    after = function(_, fn) w.timers[#w.timers + 1] = fn end,
    wait = function(_, cond) return cond() end,
  }))
  return w
end

local function job(id, tries)
  return { id = id, lease = "lease-" .. id, tries = tries or 0, codename = "gold", from = "jarvis",
    message = { subject = "a subject", body = "hello gold" },
    text = "Mail from jarvis (by your host: the crew couldn't deliver it). Answer with autodoc mail send jarvis.\na subject\nhello gold" }
end

local function done_of(w, id)
  for _, c in ipairs(w.of("mail.fallback_done")) do
    if c.params[4] == id then return c.params end
  end
  return nil
end

-- ── cells ───────────────────────────────────────────────────────────────────

do
  local w = new_world({ protocol = 41 })
  ok("[1] a daemon before 42 is never asked for jobs", #w.of("mail.fallbacks") == 0, vim.inspect(w.calls))
end

do
  local w = new_world()
  local asks = w.of("mail.fallbacks")
  local p = asks[1] and asks[1].params or {}
  ok("[2] asked once the scope is held: scope, run, epoch, the wait",
    #asks == 1 and p[1] == "autovim:alpha" and type(p[2]) == "string" and #p[2] > 0 and p[3] == 5 and p[4] == crew.FALLBACK_WAIT_MS,
    vim.inspect(asks))
end

do
  local w = new_world()
  w.jobs = { job("j1") }
  w.tick() -- the next ask brings the job
  local d = done_of(w, "j1")
  ok("[3] reported unknown, which is no delivery, under its lease, scope, run and epoch",
    d ~= nil and d[1] == "autovim:alpha" and d[3] == 5 and d[5] == "lease-j1" and d[6] == "unknown", vim.inspect(d))
  local n = w.notices[#w.notices] or ""
  ok("[3] the user is told whose mail waits, from whom, and that it may be at a question",
    n:find("gold hasn't read its mail from jarvis", 1, true) ~= nil and n:find("may be showing a question", 1, true) ~= nil, n)
  ok("[3] no key is named, and the daemon's text, which says how an agent answers, isn't shown",
    n:find("Enter", 1, true) == nil and n:find("hello gold", 1, true) == nil, n)
  local before = #w.of("mail.fallbacks")
  w.tick()
  ok("[3] the next ask is re-armed off the answer", #w.of("mail.fallbacks") == before + 1)
end

do
  local w = new_world()
  w.jobs = { job("j2") }
  w.tick()
  local told = #w.notices
  w.jobs = { job("j2", 1) } -- its report was lost: offered again
  w.tick()
  local n = 0
  for _, c in ipairs(w.of("mail.fallback_done")) do if c.params[4] == "j2" and c.params[6] == "unknown" then n = n + 1 end end
  ok("[4] a job offered again is reported again, and the user told of it once", n == 2 and #w.notices == told and told > 0,
    vim.inspect({ n, w.notices }))
end

do
  local w = new_world()
  local cwd = vim.fn.tempname()
  vim.fn.mkdir(cwd, "p")
  crew.defer({ codename = "gold", kind = "generic", cwd = cwd, path = crew.context_path(cwd, "gold") })
  w.jobs = { job("j3") }
  w.tick()
  local n = w.notices[#w.notices] or ""
  ok("[5] for an agent that reads no mail the message is the user's, its text shown",
    n:find("gold reads no mail", 1, true) ~= nil and n:find("hello gold", 1, true) ~= nil and n:find("\n", 1, true) == nil, n)
end

-- after a failure answer, how many more asks the next ticks make (the renewals keep ticking)
local function asks_after(w, failure)
  w.answer["mail.fallbacks"] = function() return nil, failure end
  w.tick() -- the pending re-ask, answered with the failure
  local n = #w.of("mail.fallbacks")
  for _ = 1, 3 do w.tick() end
  return #w.of("mail.fallbacks") - n, n
end

do
  local more, n = asks_after(new_world(), { code = crew.CODE_METHOD_NOT_FOUND, message = "unknown method" })
  ok("[6] a daemon without the verb ends the asking", n == 2 and more == 0, vim.inspect({ n = n, more = more }))
  more, n = asks_after(new_world(), { code = crew.CODE_STALE_EPOCH, message = "stale epoch" })
  ok("[6] a lost epoch ends the asking (the next claim starts it again)", n == 2 and more == 0, vim.inspect({ n = n, more = more }))
  more, n = asks_after(new_world(), { code = -32000, message = "store busy" })
  ok("[6] any other failure asks again", n == 2 and more >= 1, vim.inspect({ n = n, more = more }))
end

crew.stop()
io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
if fail > 0 then os.exit(1) end
os.exit(0)
