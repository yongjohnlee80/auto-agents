-- The guard: NOTHING IS TYPED INTO AN AGENT (auto-agents.hand). An agent's terminal may be showing a
-- question that a paste or an Enter answers, so no code here writes into a slot's. Run:
--   nvim --headless -u NONE -l tests/no_typing_spec.lua
--
-- It reads every file under lua/ and plugin/ for what can write into a terminal or press a key, and holds them to
-- ALLOWED. A new one is a decision to take, not a line to add here.
--   [1] the code has ALLOWED, and nothing more
--   [2] a slot's terminal has no method that writes
--   [3] the guard sees each way
local script_path = debug.getinfo(1).source:sub(2)
local root = vim.fn.fnamemodify(script_path, ":p:h:h")
vim.opt.runtimepath:prepend(root)
local core = vim.env.AUTO_CORE_ROOT or vim.fn.fnamemodify(root, ":h:h") .. "/auto-core.nvim/main"
vim.opt.runtimepath:prepend(core)
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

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

-- file: what it calls: how often
local ALLOWED = {
  -- keys for Neovim itself: leaving visual mode, and a literal <C-c> and the F-keys in the admin slot
  ["auto-agents/init.lua: feedkeys"] = 1,
  ["auto-agents/panel/admin.lua: feedkeys"] = 2,
  -- the user's own playground terminals, T1 to T4 (`term send`), which are no agent's slot: their
  -- writer, its error's words, and the admin slot's call of it
  ["auto-agents/term/init.lua: chan_send"] = 2,
  ["auto-agents/term/init.lua: send"] = 1,
  ["auto-agents/panel/admin.lua: send"] = 1,
  ["auto-agents/init.lua: send"] = 2, -- term_send, and its call of the writer
  ["plugin/auto-agents.lua: send"] = 2, -- :AutoAgentsTerm send and :AutoAgentsTermSend
}

local WAYS = {
  { "chan_send", "nvim_chan_send" }, { "chan_send", "chansend" }, { "chan_send", "jobsend" },
  { "feedkeys", "feedkeys" }, { "input", "nvim_input" }, { "paste", "nvim_paste" }, { "put", "nvim_put" },
  { "normal", "normal!? [aAiIoO]" }, { "rpc", "rpcnotify" }, { "rpc", "rpcrequest" }, { "tmux", "send%-keys" },
  { "send", "term_send" }, { "send", "%(\"auto%-agents%.term\"%)%.send" },
  { "send", "[tT]erm[%w_]*[:.]send%f[^%w_]" }, { "send", "slot_terminals%b[][:.]send%f[^%w_]" },
}

local function ways(text)
  local out = {}
  for line in (text .. "\n"):gmatch("(.-)\n") do
    line = line:gsub("^%s*%-%-.*$", ""):gsub("%s%-%-%s.*$", "")
    for _, w in ipairs(WAYS) do
      local _, n = line:gsub(w[2], "")
      if n > 0 then out[w[1]] = (out[w[1]] or 0) + n end
    end
  end
  return out
end

local found, files = {}, 0
for dir, as in pairs({ lua = "", plugin = "plugin/" }) do
  for name, kind in vim.fs.dir(root .. "/" .. dir, { depth = 20 }) do
    if kind == "file" and name:sub(-4) == ".lua" then
      files = files + 1
      for way, n in pairs(ways(table.concat(vim.fn.readfile(root .. "/" .. dir .. "/" .. name), "\n"))) do
        found[as .. name .. ": " .. way] = n
      end
    end
  end
end
ok("[1] the whole tree was read", files > 50, tostring(files))
ok("[1] nothing writes into a terminal or presses a key but what is listed", vim.deep_equal(found, ALLOWED), vim.inspect(found))

for _, provider in ipairs({ "native", "none" }) do
  local P = require("auto-agents.terminal." .. provider)
  local inst = P.new and P.new({ cmd = { "true" }, cwd = root }) or nil
  ok("[2] " .. provider .. ": a slot's terminal can't be written to", type(inst) == "table" and inst.is_alive ~= nil and inst.send == nil,
    vim.inspect(inst))
end

for what, line in pairs({
  chan_send = "vim.api.nvim_chan_send(self.jobid, text)", feedkeys = "vim.fn.feedkeys(k, 't')", input = "vim.api.nvim_input('<CR>')",
  paste = "vim.api.nvim_paste(text, true, -1)", put = "vim.api.nvim_put(lines, 'c', true, true)", send = "  if not term:send(bytes) then",
  normal = 'vim.cmd("normal! A" .. text)', rpc = "vim.rpcnotify(ch, 'nvim_input', k)", tmux = 'vim.system({ "tmux", "send-keys", k })',
}) do
  ok("[3] the guard sees " .. what, ways(line)[what] == 1, vim.inspect(ways(line)))
end
ok("[3] and a slot's by its table, and chansend", ways("M.state.slot_terminals[1]:send(x)").send == 1 and ways("vim.fn.chansend(c, x)").chan_send == 1)
ok("[3] not what a comment says", next(ways("-- nvim_chan_send is not used")) == nil)

io.stdout:write(("\n%d passed, %d failed\n"):format(pass, fail))
if fail > 0 then os.exit(1) end
os.exit(0)
