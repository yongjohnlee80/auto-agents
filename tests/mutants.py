#!/usr/bin/env python3
"""tests/mutants.py <matrix>: every rule named in a matrix below must be load-bearing in its suite.

For each mutant: copy the tree, apply ONE change (its old text must occur exactly once), run the
suite, and score it.

  KILLED            the suite ran to its summary, counted a failure, and the assertion the mutant
                    names is among its FAIL lines
  KILLED ELSEWHERE  it failed, but not at the assertion named
  SURVIVED          the suite passed
  INVALID           no summary: the suite aborted, timed out or did not load. Never a kill.
  NOT APPLIED       the old text did not occur exactly once

The unchanged copy must pass first, each suite exiting 0 with nothing failed. The matrix passes only
when every mutant is KILLED. Run on the gate host only (tests/<matrix>_mutants.sh).
"""
import concurrent.futures, os, re, shutil, subprocess, sys, tempfile

OS = "lua/auto-agents/opencode_service.lua"
CD = "lua/auto-agents/codex_daemon.lua"
P = "lua/auto-agents/cli_probe.lua"
I = "lua/auto-agents/init.lua"
SERVICE = "tests/opencode_service_spec.lua"
SPAWN = "tests/opencode_spawn_spec.lua"
CODEX = "tests/codex_daemon_spec.lua"

READ = '  return run(argv, "--help", env, cwd, ms, M.shown(launch))'
KEPT = ('  M._k = M._k or {}\n  local kk = bin .. "\\0" .. table.concat(launch, "\\0", 2)\n'
        '  if M._k[kk] ~= nil then return M._k[kk] end\n'
        '  local help, why = run(argv, "--help", env, cwd, ms, M.shown(launch))\n'
        '  if help then M._k[kk] = help end\n  return help, why')
SYSTEM = '    return vim.system(cmd, { cwd = cwd, env = env, text = true, timeout = ms }):wait()'
OWN = '  return a == M.FLAG or vim.startswith(a, M.FLAG .. "=") or a == "--server" or vim.startswith(a, "--server=")'
KIND = '  if explicit or kind == "before" then return {} end'
SHELL = '  if SHELLS[name] then'
ENVWORDS = '    while cmd[i] and cmd[i]:find("=", 1, true) and not option(cmd[i]) do i = i + 1 end'
MISE = '  elseif first == "mise" and (cmd[2] == "exec" or cmd[2] == "x") then'
PROGRAM = '  if not a or option(a) or a:find("=", 1, true) then return 1 end'
UNREAD = '      :format(M.FLAG, WHAT, why, direct and ("put %s in its command"):format(M.FLAG) or FORMS)'
FOREIGN = '      :format(M.FLAG, WHAT, probe.shown(launch), direct and ("put %s in its command"):format(M.FLAG) or FORMS)'
ITS = '    if l:find("^%s*opencode%s+[<%[]") then its = true end'
BEFORE = '    if l:find("^%s*opencode%s+%[project%]") then before = true end'
DASHES = '    if cmd[i] == "--" then return false, true end'
HELD = ('  M.state.slot_spawning[slot] = true\n'
        '  local ok, bufnr = pcall(start_main_slot_terminal, slot, winid)\n'
        '  M.state.slot_spawning[slot] = nil')
REFUSED = ('    require("auto-agents.crew_server").stop(server)\n'
           '    require("auto-agents.crew").finish(crew_session, "start_failed")\n'
           '    if editor_token then require("auto-agents.editor_socket").forget(spec.name, editor_token) end\n'
           '    vim.notify(("%s did not start: %s"):format(spec.name or spec.kind, tostring(kwhy)), vim.log.levels.ERROR,\n'
           '      { title = "auto-agents" })\n'
           '    return nil\n'
           '  end\n'
           '  spec.cmd = kept')

ROSTER_SPEC = "tests/roster_spec.lua"
ROSTER = "lua/auto-agents/roster.lua"
WIZARD = "lua/auto-agents/panel/wizard_specs.lua"

# (suite, file, name, the assertion it must fail (the start of its name), old, new)
MATRICES = {
    "opencode_service": [
        (SERVICE, OS, "unknown taken as an OpenCode before the flag", "[2] help fails: refused",
         '  if not help then\n    return nil, ("can\'t tell whether OpenCode takes',
         '  if not help then\n    do return {} end\n    return nil, ("can\'t tell whether OpenCode takes'),
        (SERVICE, OS, "a help that isn't OpenCode's started as it is", "[9] a launcher whose help isn't OpenCode's is refused",
         '  if not kind then\n    return nil, ("can\'t tell whether its command runs an OpenCode that takes',
         '  if not kind then\n    do return {} end\n    return nil, ("can\'t tell whether its command runs an OpenCode that takes'),
        (SERVICE, OS, "env not read through: the command's first word asked", "[9] a command behind a launcher is read through it",
         '  if first == "env" then', '  if false then'),
        (SERVICE, OS, "a path's file name not read", "[5] a path to opencode that says --standalone adds nothing, no probe",
         '  local name = vim.fs.basename(cmd[at])', '  local name = cmd[at]'),
        (SERVICE, OS, "--server not skipped", "[5] one that names its server with --server adds nothing",
         OWN, '  return a == M.FLAG or vim.startswith(a, M.FLAG .. "=") or vim.startswith(a, "--server=")'),
        (SERVICE, OS, "--server=URL not skipped", "[5] nor one that says --server=URL",
         OWN, '  return a == M.FLAG or vim.startswith(a, M.FLAG .. "=") or a == "--server"'),
        (SERVICE, OS, "--standalone already there not skipped", "[5] a command with --standalone already adds nothing, no probe",
         OWN, '  return vim.startswith(a, M.FLAG .. "=") or a == "--server" or vim.startswith(a, "--server=")'),
        (SERVICE, OS, "--standalone=true not the flag", "[10] --standalone=true is the flag too",
         OWN, '  return a == M.FLAG or a == "--server" or vim.startswith(a, "--server=")'),
        (SERVICE, OS, "another flag asked", "[1] an OpenCode that takes --standalone gets it",
         'M.FLAG = "--standalone"', 'M.FLAG = "--no-daemon"'),
        (SERVICE, OS, "the probe's time not OpenCode's own", "[2] help hangs: bounded by the probe's time",
         'probe.help(launch, env, cwd, M.TIMEOUT_MS)', 'probe.help(launch, env, cwd, 5000)'),
        (SERVICE, OS, "an OpenCode before the flag given it", "[1] an OpenCode before it gets nothing",
         KIND, '  if explicit then return {} end'),
        (SERVICE, OS, "a -- not seen", "[10] with an OpenCode that takes the flag: refused, saying to put it before the --",
         DASHES, '    if false then return false, true end'),
        (SERVICE, OS, "a --standalone after the -- taken for the flag", "[10] a --standalone after the -- is no option: refused all the same",
         DASHES, '    if cmd[i] == "--" and not vim.tbl_contains(cmd, M.FLAG) then return false, true end'),
        (SERVICE, OS, "a launcher's own -- taken for OpenCode's", "[10] a launcher's own -- before opencode is not the end of OpenCode's options",
         '  local explicit, ended = said(cmd, at + 1)', '  local explicit, ended = said(cmd, 2)'),
        (SERVICE, OS, "an OpenCode before the flag refused for its --", "[10] with an OpenCode before the flag: started as it is",
         KIND, '  if explicit then return {} end\n  if ended then return nil, "its command ends its options" end\n  if kind == "before" then return {} end'),
        (SERVICE, OS, "a shell asked as a program", "[11] a shell's line with no flag (bash -lc opencode): refused",
         SHELL, '  if false then'),
        (SERVICE, OS, "a shell started when its words say the flag", "[11] a --standalone after the line, the shell's own word: refused",
         SHELL, '  if SHELLS[name] and not vim.tbl_contains(cmd, M.FLAG) then'),
        (SERVICE, OS, "a shell started when its line says the flag", "[11] a line that says the flag (bash -lc 'opencode --standalone'): refused",
         SHELL, '  if SHELLS[name] and not cmd[#cmd]:find(M.FLAG, 1, true) then'),
        (SERVICE, OS, "a shell behind a launcher not seen", "[11] a shell behind env: refused",
         SHELL, '  if SHELLS[vim.fs.basename(cmd[1])] then'),
        (SERVICE, OS, "a shell at a path not a shell", "[11] a shell at a path: refused",
         SHELL, '  if SHELLS[cmd[at]] then'),
        (SERVICE, OS, "a shell of another family not a shell", "[11] a shell of another family: refused",
         '  csh = true, tcsh = true, nu = true,', '  csh = true, nu = true,'),
        (SERVICE, OS, "a program of another name taken at its word", "[11] a shell under another name with the flag after the word opencode: refused by its help",
         '  if explicit and direct then return {} end', '  if explicit then return {} end'),
        (SERVICE, OS, "a shell among OpenCode's own words taken for the command's", "[11] a shell among OpenCode's own words is no shell's command",
         SHELL, '  if SHELLS[name] or vim.iter(cmd):any(function(a) return SHELLS[a] == true end) then'),
        (SERVICE, OS, "an environment word that names a shell taken for one", "[11] an environment word that names the user's shell is no shell",
         SHELL, '  if SHELLS[name] or vim.iter(cmd):any(function(a) return a:find("=", 1, true) ~= nil and SHELLS[vim.fs.basename(a)] == true end) then'),
        (SERVICE, OS, "a help that mentions opencode taken for OpenCode's", "[12] a wrapper's help that mentions opencode and has a --standalone of its own: refused",
         ITS, '    if l:lower():find("opencode", 1, true) then its = true end'),
        (SERVICE, OS, "OpenCode's command in a sentence taken for its line", "[12] a help with OpenCode's command in a sentence: refused",
         ITS, '    if l:find("opencode%s+[<%[]") then its = true end'),
        (SERVICE, OS, "a mention of opencode taken for the older command", "[12] an OpenCode's line with neither the flag nor the older command: refused",
         BEFORE, '    if l:lower():find("opencode", 1, true) then before = true end'),
        (SERVICE, OS, "a flag's line alone taken for an OpenCode's help", "[9] another tool's help that names the flag is refused",
         '  if not its then return nil end', '  if false then return nil end'),
        (SERVICE, OS, "the flag in a sentence taken for a line of its own", "[12] the flag in a sentence is no line of its own",
         '    if (l .. " "):find("^%s*" .. vim.pesc(M.FLAG) .. "[%s,=]") then takes = true end', '    if l:find(M.FLAG, 1, true) then takes = true end'),
        (SERVICE, OS, "another launcher read through to the word named opencode", "[13] another launcher before opencode (go-in DIR opencode): read as the program",
         '  else\n    return 1\n  end', '  else\n    for k, a in ipairs(cmd) do\n      if vim.fs.basename(a) == "opencode" then return k end\n    end\n    return 1\n  end'),
        (SERVICE, OS, "an option of env's own passed over", "[13] env with an option that carries a value (env --chdir=/srv opencode): read as the program",
         ENVWORDS, '    while cmd[i] and cmd[i]:find("=", 1, true) do i = i + 1 end'),
        (SERVICE, OS, "an option where the program should be read as the program", "[13] env with an option of its own (env -i opencode): read as the program",
         PROGRAM, '  if not a or a:find("=", 1, true) then return 1 end'),
        (SERVICE, OS, "env's NAME=value words not passed over", "[14] an assignment whose value names opencode is no program",
         ENVWORDS, '    while false do i = i + 1 end'),
        (SERVICE, OS, "mise's tools not passed over", "[13] after mise exec, its tools and --, the program is read through them, whose OpenCode takes the flag",
         '    while cmd[i] and not option(cmd[i]) do i = i + 1 end', '    while false do i = i + 1 end'),
        (SERVICE, OS, "an option of mise's own before its -- passed over", "[13] mise exec with an option of its own before the --: read as the program",
         '    if cmd[i] ~= "--" then return 1 end', '    if false then return 1 end'),
        (SERVICE, OS, "another command of mise's read as exec", "[13] another command of mise's (mise run task -- opencode): read as the program",
         MISE, '  elseif first == "mise" and cmd[2] ~= nil then'),
        (SERVICE, OS, "mise x not read", "[13] after mise exec, its tools and --, the program is read through them, whose OpenCode is given no tool",
         MISE, '  elseif first == "mise" and cmd[2] == "exec" then'),
        (SERVICE, OS, "a launcher at a path not known", "[13] env at a path is env",
         '  local first = vim.fs.basename(cmd[1])', '  local first = cmd[1]'),
        (SERVICE, OS, "a program of another name refused though its help is OpenCode's", "[9] a launcher of another name that passes its arguments on is read as the OpenCode it runs",
         '  if not kind then\n', '  if not kind or not direct then\n'),
        (SERVICE, OS, "a program of another name told to put the flag in, when it can't be read", "[9] but a program of another name is asked even then",
         UNREAD, UNREAD.replace('direct and ("put %s in its command"):format(M.FLAG) or FORMS', '("put %s in its command"):format(M.FLAG)')),
        (SERVICE, OS, "an OpenCode that can't be read not told to put the flag in", "[2] help fails: refused, naming --standalone and what to do",
         UNREAD, UNREAD.replace('direct and ("put %s in its command"):format(M.FLAG) or FORMS', 'FORMS')),
        (SERVICE, OS, "another launcher told to put the flag in", "[9] the refusal names the launcher it read and what may stand before opencode",
         FOREIGN, FOREIGN.replace('direct and ("put %s in its command"):format(M.FLAG) or FORMS', '("put %s in its command"):format(M.FLAG)')),
        (SERVICE, OS, "a refusal shows the words a help was read through", "[14] and the words between are not in that message either",
         FOREIGN, FOREIGN.replace('probe.shown(launch)', 'table.concat(launch, " ")')),
        (SERVICE, OS, "a NAME=value that starts a command is read", "[14] a command that starts with a NAME=value: refused",
         '  if cmd[1]:find("=", 1, true) then', '  if false then'),
        (SERVICE, OS, "a NAME=value after mise's -- read as the program", "[14] a NAME=value where mise's program should be is never shown",
         PROGRAM, '  if not a or option(a) then return 1 end'),
        (SERVICE, P, "a help kept from one start to the next", "[4] a wrapper of one version line that picks by the folder, asked in the older folder first",
         READ, KEPT),
        (SERVICE, P, "the agent's env not used", "[4] a profile picking the newer",
         SYSTEM, SYSTEM.replace('env = env, ', '')),
        (SERVICE, P, "unbounded", "[2] help hangs: bounded by the probe's time",
         SYSTEM, SYSTEM.replace(', timeout = ms', '')),
        (SERVICE, P, "the launcher's words not run", "[9] a command behind a launcher is read through it",
         '  vim.list_extend(argv, launch, 2)\n', ''),
        (SERVICE, P, "a failed read shows the launcher's words", "[14] and the words between are not in the message: no environment name, no value",
         '  return launch[1] .. " … " .. vim.fs.basename(launch[#launch])', '  return table.concat(launch, " ")'),
        (SERVICE, P, "a path's folders shown in a refusal", "[14] a path to the OpenCode is named by its file name, not its folders",
         '  return launch[1] .. " … " .. vim.fs.basename(launch[#launch])', '  return launch[1] .. " … " .. launch[#launch]'),
        (SERVICE, I, "the command a spawn starts with never asks the OpenCode safeguard", "[8] an opencode slot starts with --standalone after its own arguments",
         '  elseif M._opencode_safeguard(spec) then', '  elseif false then'),
        (SERVICE, I, "every kind guarded as OpenCode", "[6] another kind never",
         '  return spec.kind == "opencode" or (spec.kind == "generic"', '  return spec.kind ~= "generic" or (spec.kind == "generic"'),
        (SERVICE, I, "a generic slot that starts opencode not guarded", "[6] a generic slot that starts opencode too: opencode",
         '(spec.kind == "generic" and require', '(false and require'),
        (SERVICE, OS, "opencode looked for among all of a command's words", "[6] one that only names it among its words never",
         'vim.fs.basename(cmd[program(cmd)]) == "opencode"', 'vim.tbl_contains(cmd, "opencode")'),
        (SERVICE, OS, "the tabs left as a value set has them", "[16] the rest is kept",
         '  cfg.tabs.mode = "off"', '  cfg.tabs.mode = cfg.tabs.mode or "off"'),
        (SERVICE, OS, "a list taken for settings", "[16] refused: []",
         'type(v) ~= "table" or vim.islist(v) then', 'type(v) ~= "table" then'),
        (SERVICE, OS, "-c not read as --continue", "[17] --continue and -c, anywhere among OpenCode's options",
         ' or a == "-c" or a == "--continue=true" then', ' or a == "--continue=true" then'),
        (SERVICE, OS, "a --session taken to win over --continue", "[17] beside a --session too",
         '    elseif TAKES[a] then\n      i, unknown', '    elseif a == "--session" then\n      return out\n    elseif TAKES[a] then\n      i, unknown'),
        (SERVICE, OS, "words after OpenCode's -- read as its options", "[17] not after the -- that ends OpenCode's options",
         '    elseif a == "--" then\n      ended', '    elseif false then\n      ended'),
        (SERVICE, OS, "another option's word read as -c", "[17] not when it is another option's word",
         '      i, unknown = i + 1, false', '      unknown = false'),
        (SPAWN, I, "the notice never shown", "[12] --continue among other OpenCode agents: one notice",
         '  if shared then vim.notify(shared', '  if false then vim.notify(shared'),
        (SPAWN, I, "the notice shown for any command", "[12] no start before this one was told of it",
         'if folder == nil or not require("auto-agents.opencode_service").continues(spec.cmd) then return nil end', 'if folder == nil then return nil end'),
        (SPAWN, I, "the agent itself among the others", "[12] and neither itself",
         'local other = s ~= slot and not running[s] and M._resolve_slot_spec(s)', 'local other = not running[s] and M._resolve_slot_spec(s)'),
        (SPAWN, I, "an agent of another kind among the others", "[12] alone in its folder: no notice",
         '    if other and folder ~= nil then out', '    if other then out'),
        (SPAWN, I, "the others' folders not looked at", "[12] and neither itself",
         '    elseif o.folder == folder then', '    else'),
        (SPAWN, I, "a folder's link taken for another folder", "[12] started again it is in the other",
         'return dir and (vim.uv.fs_realpath(dir) or vim.fs.normalize(dir)) or false', 'return dir and vim.fs.normalize(dir) or false'),
        (SPAWN, I, "an agent that runs looked up where it would start now", "[12] an agent that runs is where it was started",
         '      running[s] = true\n', ''),
        (SPAWN, I, "an agent that runs not counted", "[12] and still among those of the folder it was started in",
         'if s ~= slot and term.opencode then', 'if false then'),
        (SPAWN, I, "an agent that has ended taken for one that runs", "[12] one whose folder can't be told is not named",
         '    if term.is_alive and term:is_alive() then\n      running[s] = true', '    if term.is_alive then\n      running[s] = true'),
        (SPAWN, I, "an agent named whose folder can't be told", "[12] one whose folder can't be told is not named",
         '    if not folder or not o.folder then', '    if not folder then'),
        (SPAWN, I, "others named when its own folder can't be told", "[12] and when that can't be told, nobody is named",
         '    if not folder or not o.folder then', '    if not o.folder then'),
        (SERVICE, OS, "the directory a command names not read", "[18] the directory it names",
         '  if not named then return cwd end', '  do return cwd end'),
        (SERVICE, OS, "an option's word read as a directory", "[18] an option's word is no directory",
         '      i, unknown = i + 1, false', '      unknown = false'),
        (SERVICE, OS, "a word after an option not known taken for the directory", "[18] not told: a word after an option not known here",
         'out.unsure, unknown = out.unsure or unknown, false', 'unknown = false'),
        (SERVICE, OS, "a subcommand taken for a directory", "[18] not told: a word that is no folder",
         'return vim.fn.isdirectory(dir) == 1 and dir or nil', 'return dir'),
        (SPAWN, I, "a slot started with its tabs", "[1] and without OpenCode's tabs",
         '      env[oc.TABS_ENV] = tabs', '      _ = tabs'),
        (SPAWN, I, "settings that can't be read start all the same", "[10] settings that can't be read: nothing reaches the terminal",
         '      kept, kwhy = nil, twhy', '      _ = twhy'),
        (SERVICE, I, "a slot that is not configured guarded", "[6] a slot that is not configured never",
         '  if spec.configured == false or type(spec.cmd)', '  if type(spec.cmd)'),
        (SERVICE, I, "the flag written into the slot's own command", "[8] the slot's own command is left as it was",
         '  local cmd = vim.list_slice(spec.cmd)\n  vim.list_extend(cmd, extra)\n  return cmd',
         '  local cmd = spec.cmd\n  vim.list_extend(cmd, extra)\n  return cmd'),
        (SERVICE, I, "unknown gives the slot's command", "[8] unknown: no command to start with, and why",
         '  if not extra then return nil, why end', '  if not extra then return spec.cmd end'),
        (SPAWN, I, "a slot's start never asks the safeguard", "[1] with exactly one --standalone, last",
         '  local kept, kwhy = M._off_shared_server(spec, crew_setup, server, env, cwd)', '  local kept, kwhy = spec.cmd, nil'),
        (SPAWN, I, "a refused start still reaches the terminal", "[5] an OpenCode that can't be read: nothing reaches the terminal",
         REFUSED, REFUSED.replace('    return nil\n', '    kept = spec.cmd\n')),
        (SPAWN, I, "a refused start keeps its token", "[5] a token was minted for this start, and that one is forgotten",
         REFUSED, REFUSED.replace('    if editor_token then require("auto-agents.editor_socket").forget(spec.name, editor_token) end\n', '')),
        (SPAWN, I, "a refused start keeps its crew session", "[5] its crew session ends start_failed, once",
         REFUSED, REFUSED.replace('    require("auto-agents.crew").finish(crew_session, "start_failed")\n', '')),
        (SPAWN, I, "a refusal is no error", "[5] one error names the agent, the flag and what to do",
         REFUSED, REFUSED.replace('vim.log.levels.ERROR', 'vim.log.levels.WARN')),
        (SPAWN, OS, "a slot's shell asked as a program", "[9] and the shell was never run to find out",
         SHELL, '  if false then'),
        (SPAWN, I, "the slot's mark not looked at", "[7] a second focus of the slot during its start returns without raising, and starts nothing",
         '  if M.state.slot_spawning[slot] then return nil end\n', ''),
        (SPAWN, I, "a start that raises keeps the slot's mark", "[8] and its next start goes through, with the flag",
         HELD, HELD.replace('  M.state.slot_spawning[slot] = nil', '  if ok then M.state.slot_spawning[slot] = nil end')),
    ],
    "roster": [
        (ROSTER_SPEC, ROSTER, "case tells two names apart", "[1] a name in capitals another slot has is refused",
         's = vim.fn.tolower(vim.trim(s))', 's = vim.trim(s)'),
        (ROSTER_SPEC, ROSTER, "blanks tell two names apart", "[1] a name between blanks another slot has is refused",
         's = vim.fn.tolower(vim.trim(s))', 's = vim.fn.tolower(s)'),
        (ROSTER_SPEC, ROSTER, "another's title not looked at", "[1] a title another slot has is refused",
         '(M.same(e.name, text) or M.same(e.title, text))', 'M.same(e.name, text)'),
        (ROSTER_SPEC, ROSTER, "its own name taken for another's", "[1] its own, in other letters, is taken",
         'if e.slot ~= slot and (M.same', 'if (M.same'),
        (ROSTER_SPEC, ROSTER, "a blank name taken for a name", "[6] agents with no name start, however many",
         '  return s ~= "" and s or nil', '  return s'),
        (ROSTER_SPEC, ROSTER, "the higher slot first", "[4] the lower slot starts",
         'e.slot < slot and M.same(e.name, name)', 'e.slot ~= slot and M.same(e.name, name)'),
        (ROSTER_SPEC, ROSTER, "an agent that runs not looked at", "[5] another of its name, in a lower slot, doesn't while it runs",
         'if s ~= slot and M.same(its, name) then', 'if false then'),
        (ROSTER_SPEC, ROSTER, "one that has ended taken for one that runs", "[5] once that one has ended, it starts",
         'if term.agent_name and term.is_alive and term:is_alive() then', 'if term.agent_name then'),
        (ROSTER_SPEC, I, "a start's name not held while it waits", "[7] another doesn't start under the name of one that is starting",
         '  if spec.name then M.state.slot_spawning[slot] = spec.name end\n', ''),
        (ROSTER_SPEC, I, "the mark of a slot with no name not held", "[7] a slot with no name has one start at a time too",
         HELD, HELD.replace('M.state.slot_spawning[slot] = true', 'M.state.slot_spawning[slot] = nil')),
        (ROSTER_SPEC, I, "a failed start keeps its name", "[7] and once that start has failed, it does",
         HELD, HELD.replace('  M.state.slot_spawning[slot] = nil', '  if ok then M.state.slot_spawning[slot] = nil end')),
        (ROSTER_SPEC, ROSTER, "a name still in use given away", "[8] a rename to it is refused, with why",
         '    if s ~= slot and M.same(name, text) then', '    if false then'),
        (ROSTER_SPEC, ROSTER, "its own old name not given back", "[8] the agent's own slot may have it back",
         '    if s ~= slot and M.same(name, text) then', '    if M.same(name, text) then'),
        (ROSTER_SPEC, WIZARD, "the name not checked", "[2] a new agent with another's name is refused",
         '      validate = its_own("name"),\n', ''),
        (ROSTER_SPEC, WIZARD, "the title not checked", "[2] and with another's title",
         '      validate = its_own("title"),\n', ''),
        (ROSTER_SPEC, WIZARD, "an edit refused over a name it has", "[3] edited in its slot, an agent keeps the name it shares",
         'if existing and values.slot == slot and existing[field] == v then return true end', ''),
        (ROSTER_SPEC, WIZARD, "a name kept in another slot", "[3] written to another slot it is a second of that name",
         'if existing and values.slot == slot and existing[field]', 'if existing and existing[field]'),
        (ROSTER_SPEC, WIZARD, "the name not looked at again", "[9] a name that another slot got meanwhile is not saved",
         '        if free then free, why = its_own(field)(values[field], values) end\n', ''),
        (ROSTER_SPEC, WIZARD, "the slot not looked at again", "[9] a slot that was taken meanwhile is not written over",
         'local free, why = may_take(values.slot)', 'local free, why = true, nil'),
        (ROSTER_SPEC, WIZARD, "the edited row not looked at again", "[9] nor is one written over that came into its slot",
         'if mode == "edit" and find_entry(slot) ~= existing then', 'if false then'),
        (ROSTER_SPEC, I, "a starting slot moved", "[10] a slot whose agent is starting is not moved",
         '  local busy = starting(from, to)\n', '  local busy\n'),
        (ROSTER_SPEC, I, "a starting slot swapped with one that runs", "[10] a slot whose agent is starting is not swapped",
         '  local busy = starting(from, to)\n', '  local busy = starting(from)\n'),
        (ROSTER_SPEC, I, "a starting slot removed", "[10] a slot whose agent is starting is not removed",
         '  local busy = starting(slot)\n', '  local busy\n'),
        (ROSTER_SPEC, I, "a rename not checked", "[1] a name another slot has is refused",
         '      if why then return false, why end\n', ''),
        (ROSTER_SPEC, I, "a second of the name started", "[4] the higher doesn't",
         '  if namesake then\n', '  if false then\n'),
    ],
    "codex_daemon": [
        (CODEX, CD, "unknown taken as a Codex before the flag", "[2] help fails: refused",
         '  if has == nil then\n    return nil,', '  if has == nil then\n    do return {} end\n    return nil,'),
        (CODEX, CD, "the probe's time not Codex's own", "[2] help hangs: bounded by the probe's time",
         '  return probe.takes_flag(program, M.FLAG, env, cwd, M.TIMEOUT_MS)', '  return probe.takes_flag(program, M.FLAG, env, cwd, 5000)'),
        (CODEX, CD, "--remote not skipped", "[5] one attached with --remote adds nothing",
         '    if a == M.FLAG or a == "--remote" or vim.startswith(a, "--remote=") then return {} end', '    if a == M.FLAG then return {} end'),
        (CODEX, P, "a help kept from one start to the next", "[4] the newer folder",
         READ, KEPT),
        (CODEX, P, "the agent's env not used", "[4] a profile picking the newer",
         SYSTEM, SYSTEM.replace('env = env, ', '')),
        (CODEX, P, "unbounded", "[2] help hangs: bounded by the probe's time",
         SYSTEM, SYSTEM.replace(', timeout = ms', '')),
    ],
}

SUMMARY = re.compile(r"(\d+) passed, (\d+) failed")


def core_root(src):
    """auto-core's checkout, as tests/run-all.sh finds it: a copy of the tree has no sibling."""
    core = os.environ.get("AUTO_CORE_ROOT") or ""
    if not core:
        core = os.path.join(src, "..", "..", "auto-core.nvim", "main")
        if not os.path.isdir(core):
            core = os.path.join(src, "..", "..", "auto-core.nvim")
    return os.path.abspath(core) if os.path.isdir(core) else ""


def run_suite(tree, suite, env):
    """(exit code or None when it ran out of time, output)"""
    try:
        r = subprocess.run(["nvim", "--headless", "-u", "NONE", "-l", suite], cwd=tree, env=env, timeout=240,
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        return r.returncode, r.stdout.decode("utf-8", "replace")
    except subprocess.TimeoutExpired as e:
        return None, (e.stdout or b"").decode("utf-8", "replace")


def score(rc, out, expect):
    found = SUMMARY.findall(out)
    if not found:
        return "INVALID", "no summary, %s" % ("out of time" if rc is None else "exit %s" % rc)
    passed, failed = found[-1]
    said = "%s passed, %s failed" % (passed, failed)
    if failed == "0":
        return "SURVIVED", said
    if ("  FAIL  " + expect) in out:
        return "KILLED", said
    fails = [l.strip() for l in out.splitlines() if l.startswith("  FAIL  ")]
    return "KILLED ELSEWHERE", "%s; wanted %r, failed %r" % (said, expect, fails[:3])


def main():
    name = sys.argv[1] if len(sys.argv) > 1 else ""
    if name not in MATRICES:
        print("usage: tests/mutants.py %s" % "|".join(MATRICES)); return 2
    mutants = MATRICES[name]
    src = os.getcwd()
    env = dict(os.environ)
    core = core_root(src)
    if core:
        env["AUTO_CORE_ROOT"] = core
    work = tempfile.mkdtemp(prefix="mut.")
    ignore = shutil.ignore_patterns(".git")
    try:
        base = os.path.join(work, "base")
        shutil.copytree(src, base, symlinks=True, ignore=ignore)
        for suite in sorted({m[0] for m in mutants}):
            rc, out = run_suite(base, suite, env)
            found = SUMMARY.findall(out)
            if rc != 0 or not found or found[-1][1] != "0":
                print("BASELINE NOT GREEN: %s: exit %s, %s" % (suite, rc, ("%s passed, %s failed" % found[-1]) if found else "no summary"))
                print("\n".join(l for l in out.splitlines() if l.startswith("  FAIL  ") or "rror" in l)[:2000])
                return 1
            print("baseline: %s: %s passed, %s failed" % (suite, found[-1][0], found[-1][1]))

        def one(i):
            suite, rel, mname, expect, old, new = mutants[i]
            tree = os.path.join(work, "m%d" % i)
            shutil.copytree(src, tree, symlinks=True, ignore=ignore)
            path = os.path.join(tree, rel)
            text = open(path).read()
            if text.count(old) != 1 or old == new:
                return "NOT APPLIED", "the old text occurs %d times" % text.count(old)
            open(path, "w").write(text.replace(old, new))
            verdict = score(*run_suite(tree, suite, env), expect)
            shutil.rmtree(tree, ignore_errors=True)
            return verdict

        counts = {}
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            for i, (verdict, why) in enumerate(pool.map(one, range(len(mutants)))):
                counts[verdict] = counts.get(verdict, 0) + 1
                print("%-17s %s  (%s)" % (verdict, mutants[i][2], why))
        print("mutants: %d killed, %d survived, %d killed elsewhere, %d invalid, %d not applied" % tuple(
            counts.get(k, 0) for k in ("KILLED", "SURVIVED", "KILLED ELSEWHERE", "INVALID", "NOT APPLIED")))
        return 0 if counts.get("KILLED", 0) == len(mutants) else 1
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
