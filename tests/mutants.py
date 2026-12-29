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

KEY = '    key = table.concat({ bin, tostring(st.mtime.sec), tostring(st.mtime.nsec), vim.trim(version), table.concat(launch, "\\0", 2) }, "\\0")'
HELP = '  local help, why = run(argv, "--help", env, cwd, ms, label)\n  if not help then return nil, why end'
SYSTEM = '    return vim.system(cmd, { cwd = cwd, env = env, text = true, timeout = ms }):wait()'
OWN = '  return a == M.FLAG or vim.startswith(a, M.FLAG .. "=") or a == "--server" or vim.startswith(a, "--server=")'
NAMED = '    if named(a) and not folder(a, cwd) then at[#at + 1] = i end'
KIND = '      if explicit or kind == "before" then return {} end'
ITS = '    if l:find("^%s*opencode%s+[<%[]") then its = true end'
BEFORE = '    if l:find("^%s*opencode%s+%[project%]") then before = true end'
SAYS = '    if says(script) then return {} end'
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

# (suite, file, name, the assertion it must fail (the start of its name), old, new)
MATRICES = {
    "opencode_service": [
        (SERVICE, OS, "unknown taken as an OpenCode before the flag", "[2] help fails: refused",
         '    if not help then\n      return nil, ("can\'t tell whether OpenCode takes',
         '    if not help then\n      do return {} end\n      return nil, ("can\'t tell whether OpenCode takes'),
        (SERVICE, OS, "a help that isn't OpenCode's started as it is", "[9] a launcher whose help isn't OpenCode's is refused",
         '  return nil, ("can\'t tell whether its command runs an OpenCode that takes',
         '  do return {} end\n  return nil, ("can\'t tell whether its command runs an OpenCode that takes'),
        (SERVICE, OS, "the command's first word read, not the OpenCode it runs", "[9] a command behind a launcher is read through it",
         NAMED, '    if false then at[#at + 1] = i end'),
        (SERVICE, OS, "a path's file name not read", "[9] behind a launcher, a path to opencode is the word named opencode",
         'local function named(a) return vim.fs.basename(a) == "opencode" and not a:find("=", 1, true) end', 'local function named(a) return a == "opencode" end'),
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
         'probe.help(words, env, cwd, M.TIMEOUT_MS, function(h)', 'probe.help(words, env, cwd, 5000, function(h)'),
        (SERVICE, OS, "an OpenCode before the flag given it", "[1] an OpenCode before it gets nothing",
         KIND, '      if explicit then return {} end'),
        (SERVICE, OS, "a -- not seen", "[10] with an OpenCode that takes the flag: refused, saying to put it before the --",
         DASHES, '    if false then return false, true end'),
        (SERVICE, OS, "a --standalone after the -- taken for the flag", "[10] a --standalone after the -- is no option: refused all the same",
         DASHES, '    if cmd[i] == "--" and not vim.tbl_contains(cmd, M.FLAG) then return false, true end'),
        (SERVICE, OS, "a launcher's own -- taken for OpenCode's", "[10] a launcher's own -- before opencode is not the end of OpenCode's options",
         '      local explicit, ended = said(cmd, i + 1)', '      local explicit, ended = said(cmd, 2)'),
        (SERVICE, OS, "an OpenCode before the flag refused for its --", "[10] with an OpenCode before the flag: started as it is",
         KIND, '      if explicit then return {} end\n      if ended then return nil, "its command ends its options" end\n      if kind == "before" then return {} end'),
        (SERVICE, OS, "a shell's command line read as the command's own words", "[11] a shell's command line (bash -lc opencode): refused",
         '  local script = line(cmd)\n', '  local script = nil\n'),
        (SERVICE, OS, "a word after the shell's line taken for the flag", "[11] a --standalone after the line is the shell's word: refused",
         SAYS, '    if says(script) or vim.tbl_contains(cmd, M.FLAG) then return {} end'),
        (SERVICE, OS, "the flag inside the shell's line not seen", "[11] a line that says --standalone starts as it is",
         SAYS, '    if false then return {} end'),
        (SERVICE, OS, "a flag in the line's comment taken for the flag", "[11] a flag in the line's comment: refused",
         '    elseif c == "#" and word == nil then\n      break', '    elseif c == "#" and word == nil and n < 0 then\n      break'),
        (SERVICE, OS, "a flag of another command in the line taken for OpenCode's", "[11] a flag that is another command's: refused",
         '    elseif c == "\\n" or c == ";" or c == "|" or c == "&" or c == "(" or c == ")" then\n      endcommand()',
         '    elseif c == "\\n" or c == ";" or c == "|" or c == "&" or c == "(" or c == ")" then\n      endword()'),
        (SERVICE, OS, "a flag before the word named opencode taken for its own", "[11] a flag before the word named opencode: refused",
         '      if not at then\n        if named(w) then at = i end\n      elseif w == "--" then',
         '      if own(w) then return true end\n      if not at then\n        if named(w) then at = i end\n      elseif w == "--" then'),
        (SERVICE, OS, "a flag after OpenCode's own -- in the line taken for the flag", "[11] a flag after OpenCode's own --: refused",
         '      elseif w == "--" then\n        break\n      elseif own(w) then\n        return true', '      elseif own(w) then\n        return true'),
        (SERVICE, OS, "an operator inside quotes ends the line's command", "[11] a line with an operator and a # inside quotes starts as it is",
         '      local j = text:find("\'", i + 1, true) or (n + 1)\n      word = (word or "") .. text:sub(i + 1, j - 1)\n      i = j',
         '      word = (word or "")'),
        (SERVICE, OS, "a -c inside a cluster not seen", "[11] a -c that is not its cluster's last letter (bash -cx): refused",
         'o:find("^%-%l*c%l*$") ~= nil', 'o:find("^%-%l*c$") ~= nil'),
        (SERVICE, OS, "an assignment whose value names opencode read as the OpenCode", "[14] an assignment whose value names opencode is no candidate",
         ' and not a:find("=", 1, true) end', ' end'),
        (SERVICE, OS, "a shell's line looked for among its first options only", "[11] after an option of the shell's that takes a word (fish -C): refused",
         '      for j = i + 1, #cmd do\n        local o = cmd[j]\n        if named(o) then break end',
         '      for j = i + 1, #cmd do\n        local o = cmd[j]\n        if named(o) or not o:find("^[-+]") then break end'),
        (SERVICE, OS, "a shell of another family not a shell", "[11] a shell of another family (tcsh -c): refused",
         '  csh = true, tcsh = true, nu = true,', '  csh = true, nu = true,'),
        (SERVICE, OS, "-Command not a shell's line", "[11] pwsh's -Command: refused",
         '    return #l >= 2 and ("-command"):sub(1, #l) == l', '    return l == "-c"'),
        (SERVICE, OS, "PowerShell's options read as a POSIX shell's cluster", "[11] pwsh's -command after an option with a c in it starts as it is",
         '  if shell == "pwsh" or shell == "powershell" then', '  if shell == "no such shell" then'),
        (SERVICE, OS, "a -- before the line taken for the line", "[11] a line after a -- starts as it is",
         '          if cmd[k] == "--" then k = k + 1 end\n', ''),
        (SERVICE, OS, "OpenCode's own -c taken for a shell's", "[11] OpenCode's own -c, after a launcher's argument named as a shell is, is no shell's line",
         '        if named(o) then break end -- from here on', '        if false then break end -- from here on'),
        (SERVICE, OS, "an environment word that names a shell taken for one", "[11] an environment word that names the user's shell is no shell",
         '    if SHELLS[shell] and not a:find("=", 1, true) then', '    if SHELLS[shell] then'),
        (SERVICE, OS, "a refusal shows the words a help was read through", "[14] and the launcher's own words are not in that message either",
         '    :format(M.FLAG, WHAT, probe.shown(words), M.FLAG)', '    :format(M.FLAG, WHAT, table.concat(words, " "), M.FLAG)'),
        (SERVICE, OS, "--command=line not a shell's line", "[11] fish's --command=line starts as it is",
         '        if vim.startswith(o, "--command=") then return o:sub(#"--command=" + 1) end', '        if false then return "" end'),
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
        (SERVICE, OS, "a folder named opencode read as the OpenCode", "[13] a folder named opencode before the command is an argument",
         NAMED, '    if named(a) then at[#at + 1] = i end'),
        (SERVICE, OS, "a folder not seen from the agent's folder", "[13] nor is one given from the agent's folder",
         '  return vim.fn.isdirectory(a:sub(1, 1) == "/" and a or vim.fs.joinpath(cwd, a)) == 1', '  return vim.fn.isdirectory(a) == 1'),
        (SERVICE, OS, "only the first word named opencode read", "[13] a launcher's own argument named opencode is passed over for the next word, whose OpenCode takes the flag",
         "    -- another program's help: this word was that program's own argument, and the next one is read", '    break'),
        (SERVICE, OS, "with no word named opencode, a launcher's -- hides the flag", "[13] with no word named opencode, a --standalone after the launcher's -- starts as it is",
         '      if own(cmd[i]) then return {} end', '      if cmd[i] == "--" then break end\n      if own(cmd[i]) then return {} end'),
        (SERVICE, OS, "with no word named opencode, a -- not seen", "[13] with no such word and a -- in the command, the flag can't be added",
         '      if anywhere then explicit, ended = false, vim.tbl_contains(cmd, "--") end', '      if anywhere then explicit, ended = false, false end'),
        (SERVICE, OS, "after opencode itself, a later word named opencode is read", "[13] a command that starts with opencode is read as that one alone",
         '  if at[1] == 1 then at = { 1 } end', '  if false then at = { 1 } end'),
        (SERVICE, P, "kept by the binary alone, not its version", "[4] the newer folder",
         KEY, KEY.replace('vim.trim(version), ', '')),
        (SERVICE, P, "kept by the binary alone, not the launcher's words", "[9] and kept by the launcher's words",
         KEY, KEY.replace(', table.concat(launch, "\\0", 2)', '')),
        (SERVICE, P, "the agent's env not used", "[4] a profile picking the newer",
         SYSTEM, SYSTEM.replace('env = env, ', '')),
        (SERVICE, P, "unbounded", "[2] help hangs: bounded by the probe's time",
         SYSTEM, SYSTEM.replace(', timeout = ms', '')),
        (SERVICE, P, "the launcher's words not run", "[9] a command behind a launcher is read through it",
         '  vim.list_extend(argv, launch, 2)\n', ''),
        (SERVICE, P, "a kept help its asker can't use is answered", "[15] an empty help, then its own help at the same version: the flag (the refused help wasn't kept)",
         '    if kept ~= nil and (not accept or accept(kept)) then return kept end', '    if kept ~= nil then return kept end'),
        (SERVICE, OS, "the safeguard accepts any help", "[15] another program's help, then its own help at the same version: the flag (the refused help wasn't kept)",
         'probe.help(words, env, cwd, M.TIMEOUT_MS, function(h) return reads(h) ~= nil end)', 'probe.help(words, env, cwd, M.TIMEOUT_MS, function() return true end)'),
        (SERVICE, P, "a failed read shows the launcher's words", "[14] and the launcher's own words are not in the message: no environment value, no option's value",
         '  return launch[1] .. " … " .. vim.fs.basename(launch[#launch])', '  return table.concat(launch, " ")'),
        (SERVICE, P, "a path's folders shown in a refusal", "[14] a path to the OpenCode is named by its file name, not its folders",
         '  return launch[1] .. " … " .. vim.fs.basename(launch[#launch])', '  return launch[1] .. " … " .. launch[#launch]'),
        (SERVICE, I, "the command a spawn starts with never asks the OpenCode safeguard", "[8] an opencode slot starts with --standalone after its own arguments",
         '  elseif M._opencode_safeguard(spec) then', '  elseif false then'),
        (SERVICE, I, "every kind guarded as OpenCode", "[6] another kind never",
         '  return spec.configured ~= false and spec.kind == "opencode" and type(spec.cmd) == "table" and spec.cmd[1] ~= nil',
         '  return spec.configured ~= false and type(spec.cmd) == "table" and spec.cmd[1] ~= nil'),
        (SERVICE, I, "a slot that is not configured guarded", "[6] a slot that is not configured never",
         '  return spec.configured ~= false and spec.kind == "opencode" and', '  return spec.kind == "opencode" and'),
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
        (SPAWN, I, "the slot's mark not held while it starts", "[7] a second focus of the slot during its start returns without raising, and starts nothing",
         HELD, HELD.replace('M.state.slot_spawning[slot] = true', 'M.state.slot_spawning[slot] = nil')),
        (SPAWN, I, "a start that raises keeps the slot's mark", "[8] and its next start goes through, with the flag",
         HELD, HELD.replace('  M.state.slot_spawning[slot] = nil', '  if ok then M.state.slot_spawning[slot] = nil end')),
    ],
    "codex_daemon": [
        (CODEX, CD, "unknown taken as a Codex before the flag", "[2] help fails: refused",
         '  if has == nil then\n    return nil,', '  if has == nil then\n    do return {} end\n    return nil,'),
        (CODEX, CD, "the probe's time not Codex's own", "[2] help hangs: bounded by the probe's time",
         '  return probe.takes_flag(program, M.FLAG, env, cwd, M.TIMEOUT_MS)', '  return probe.takes_flag(program, M.FLAG, env, cwd, 5000)'),
        (CODEX, CD, "--remote not skipped", "[5] one attached with --remote adds nothing",
         '    if a == M.FLAG or a == "--remote" or vim.startswith(a, "--remote=") then return {} end', '    if a == M.FLAG then return {} end'),
        (CODEX, P, "a failure kept", "[3] fails, then answering: the flag (the failure wasn't kept)",
         HELP, '  local help, why = run(argv, "--help", env, cwd, ms, label)\n  if not help then if key then _known[key] = "" end return nil, why end'),
        (CODEX, P, "kept by the binary alone, not its version", "[4] the newer folder",
         KEY, KEY.replace('vim.trim(version), ', '')),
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
