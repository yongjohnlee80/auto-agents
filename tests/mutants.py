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
HELP = '  local help, why = run(argv, "--help", env, cwd, ms)\n  if not help then return nil, why end'
SYSTEM = '    return vim.system(cmd, { cwd = cwd, env = env, text = true, timeout = ms }):wait()'
OWN = '    if a == M.FLAG or vim.startswith(a, M.FLAG .. "=") or a == "--server" or vim.startswith(a, "--server=") then'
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
         '  if not help then\n    return nil, ("can\'t tell whether OpenCode takes',
         '  if not help then\n    do return {} end\n    return nil, ("can\'t tell whether OpenCode takes'),
        (SERVICE, OS, "a help that isn't OpenCode's taken for an OpenCode before the flag", "[9] a launcher whose help isn't OpenCode's is refused",
         '  if not help:lower():find("opencode", 1, true) then\n    return nil,', '  if false then\n    return nil,'),
        (SERVICE, OS, "the command's first word read, not the OpenCode it runs", "[9] a command behind a launcher is read through it",
         '    if vim.fs.basename(a) == "opencode" then return vim.list_slice(cmd, 1, i), i + 1 end',
         '    if false then return vim.list_slice(cmd, 1, i), i + 1 end'),
        (SERVICE, OS, "a path's file name not read", "[9] behind a launcher, a path to opencode is the word named opencode",
         '    if vim.fs.basename(a) == "opencode" then', '    if a == "opencode" then'),
        (SERVICE, OS, "--server not skipped", "[5] one that names its server with --server adds nothing",
         OWN, '    if a == M.FLAG or vim.startswith(a, M.FLAG .. "=") or vim.startswith(a, "--server=") then'),
        (SERVICE, OS, "--server=URL not skipped", "[5] nor one that says --server=URL",
         OWN, '    if a == M.FLAG or vim.startswith(a, M.FLAG .. "=") or a == "--server" then'),
        (SERVICE, OS, "--standalone already there not skipped", "[5] a command with --standalone already adds nothing, no probe",
         OWN, '    if vim.startswith(a, M.FLAG .. "=") or a == "--server" or vim.startswith(a, "--server=") then'),
        (SERVICE, OS, "--standalone=true not the flag", "[10] --standalone=true is the flag too",
         OWN, '    if a == M.FLAG or a == "--server" or vim.startswith(a, "--server=") then'),
        (SERVICE, OS, "another flag asked", "[1] an OpenCode that takes --standalone gets it",
         'M.FLAG = "--standalone"', 'M.FLAG = "--no-daemon"'),
        (SERVICE, OS, "the probe's time not OpenCode's own", "[2] help hangs: bounded by the probe's time",
         '  local help, why = probe.help(words, env, cwd, M.TIMEOUT_MS)', '  local help, why = probe.help(words, env, cwd, 5000)'),
        (SERVICE, OS, "an OpenCode before the flag given it", "[1] an OpenCode before it gets nothing",
         '  if not help:find(M.FLAG, 1, true) then return {} end', '  if false then return {} end'),
        (SERVICE, OS, "a -- not seen", "[10] with an OpenCode that takes the flag: refused, saying to put it before the --",
         '    if a == "--" then\n      ended = true', '    if false then\n      ended = true'),
        (SERVICE, OS, "a --standalone after the -- taken for the flag", "[10] a --standalone after the -- is no option: refused all the same",
         '      ended = true -- the words after it are no options\n      break', '      ended = true -- the words after it are no options'),
        (SERVICE, OS, "a launcher's own -- taken for OpenCode's", "[10] a launcher's own -- before opencode is not the end of OpenCode's options",
         '  for i = after, #cmd do', '  for i = 2, #cmd do'),
        (SERVICE, OS, "an OpenCode before the flag refused for its --", "[10] with an OpenCode before the flag: started as it is",
         '  if not help:find(M.FLAG, 1, true) then return {} end',
         '  if ended then return nil, "its command ends its options" end\n  if not help:find(M.FLAG, 1, true) then return {} end'),
        (SERVICE, P, "kept by the binary alone, not its version", "[4] the newer folder",
         KEY, KEY.replace('vim.trim(version), ', '')),
        (SERVICE, P, "kept by the binary alone, not the launcher's words", "[9] and kept by the launcher's words",
         KEY, KEY.replace(', table.concat(launch, "\\0", 2)', '')),
        (SERVICE, P, "a failure kept", "[3] fails, then answering: the flag (the failure wasn't kept)",
         HELP, '  local help, why = run(argv, "--help", env, cwd, ms)\n  if not help then if key then _known[key] = "" end return nil, why end'),
        (SERVICE, P, "the agent's env not used", "[4] a profile picking the newer",
         SYSTEM, SYSTEM.replace('env = env, ', '')),
        (SERVICE, P, "unbounded", "[2] help hangs: bounded by the probe's time",
         SYSTEM, SYSTEM.replace(', timeout = ms', '')),
        (SERVICE, P, "the launcher's words not run", "[9] a command behind a launcher is read through it",
         '  vim.list_extend(argv, launch, 2)\n', ''),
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
    ],
    "codex_daemon": [
        (CODEX, CD, "unknown taken as a Codex before the flag", "[2] help fails: refused",
         '  if has == nil then\n    return nil,', '  if has == nil then\n    do return {} end\n    return nil,'),
        (CODEX, CD, "the probe's time not Codex's own", "[2] help hangs: bounded by the probe's time",
         '  return probe.takes_flag(program, M.FLAG, env, cwd, M.TIMEOUT_MS)', '  return probe.takes_flag(program, M.FLAG, env, cwd, 5000)'),
        (CODEX, CD, "--remote not skipped", "[5] one attached with --remote adds nothing",
         '    if a == M.FLAG or a == "--remote" or vim.startswith(a, "--remote=") then return {} end', '    if a == M.FLAG then return {} end'),
        (CODEX, P, "a failure kept", "[3] fails, then answering: the flag (the failure wasn't kept)",
         HELP, '  local help, why = run(argv, "--help", env, cwd, ms)\n  if not help then if key then _known[key] = "" end return nil, why end'),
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
