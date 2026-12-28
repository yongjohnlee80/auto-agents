#!/usr/bin/env bash
# tests/opencode_service_mutants.sh — every rule that keeps an OpenCode agent off OpenCode's shared
# background server (auto-agents.opencode_service, the probe it asks, and the command a spawn starts
# with) must be load-bearing in tests/opencode_service_spec.lua. Copies the tree, applies ONE
# mutation, runs the spec, and requires it to FAIL; the unmutated copy must pass first, and each
# mutation must match exactly once. Run on the gate host only.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
SRC="$PWD"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
run_suite() { (cd "$1" && timeout 180 nvim --headless -u NONE -l tests/opencode_service_spec.lua 2>&1); }
cp -r "$SRC" "$WORK/base"
out="$(run_suite "$WORK/base")"
summary="$(printf '%s\n' "$out" | grep -oE '[0-9]+ passed, [0-9]+ failed' | tail -1)"
if [ -z "$summary" ] || [ "${summary##*, }" != "0 failed" ]; then
  echo "BASELINE NOT GREEN: ${summary:-no summary}"; printf '%s\n' "$out" | grep FAIL; exit 1
fi
echo "baseline: $summary"
F=lua/auto-agents/opencode_service.lua
P=lua/auto-agents/cli_probe.lua
I=lua/auto-agents/init.lua
# file|name|old|new — literal strings (\n = newline); must occur exactly once.
mutants=(
  "$F|unknown taken as an OpenCode before the flag|  if has == nil then\n    return nil,|  if has == nil then\n    do return {} end\n    return nil,"
  "$F|--server not skipped|    if a == M.FLAG or a == \"--server\" or vim.startswith(a, \"--server=\") then return {} end|    if a == M.FLAG then return {} end"
  "$F|--standalone already there not skipped|    if a == M.FLAG or a == \"--server\" or vim.startswith(a, \"--server=\") then return {} end|    if a == \"--server\" or vim.startswith(a, \"--server=\") then return {} end"
  "$F|another flag asked|M.FLAG = \"--standalone\"|M.FLAG = \"--no-daemon\""
  "$F|the probe's time not OpenCode's own|  local has, why = probe.takes_flag(cmd[1], M.FLAG, env, cwd, M.TIMEOUT_MS)|  local has, why = probe.takes_flag(cmd[1], M.FLAG, env, cwd, 5000)"
  "$P|kept by the binary alone, not the flag|    key = table.concat({ bin, tostring(st.mtime.sec), tostring(st.mtime.nsec), vim.trim(version), flag }, \"\\0\")|    key = table.concat({ bin, tostring(st.mtime.sec), tostring(st.mtime.nsec), vim.trim(version) }, \"\\0\")"
  "$P|kept by the binary alone, not its version|    key = table.concat({ bin, tostring(st.mtime.sec), tostring(st.mtime.nsec), vim.trim(version), flag }, \"\\0\")|    key = table.concat({ bin, tostring(st.mtime.sec), tostring(st.mtime.nsec), flag }, \"\\0\")"
  "$P|a failure kept|  local help, why = run(bin, \"--help\", env, cwd, ms)\n  if not help then return nil, why end|  local help, why = run(bin, \"--help\", env, cwd, ms)\n  if not help then if key then _known[key] = false end return nil, why end"
  "$P|the agent's env not used|    return vim.system({ bin, arg }, { cwd = cwd, env = env, text = true, timeout = ms }):wait()|    return vim.system({ bin, arg }, { cwd = cwd, text = true, timeout = ms }):wait()"
  "$P|unbounded|    return vim.system({ bin, arg }, { cwd = cwd, env = env, text = true, timeout = ms }):wait()|    return vim.system({ bin, arg }, { cwd = cwd, env = env, text = true }):wait()"
  "$I|a spawn never asks the OpenCode safeguard|  elseif M._opencode_safeguard(spec) then|  elseif false then"
  "$I|every kind guarded as OpenCode|  return spec.configured ~= false and spec.kind == \"opencode\" and type(spec.cmd) == \"table\" and spec.cmd[1] ~= nil|  return spec.configured ~= false and type(spec.cmd) == \"table\" and spec.cmd[1] ~= nil"
  "$I|a slot that is not configured guarded|  return spec.configured ~= false and spec.kind == \"opencode\" and|  return spec.kind == \"opencode\" and"
  "$I|the flag written into the slot's own command|  local cmd = vim.list_slice(spec.cmd)\n  vim.list_extend(cmd, extra)\n  return cmd|  local cmd = spec.cmd\n  vim.list_extend(cmd, extra)\n  return cmd"
  "$I|unknown starts anyway|  if not extra then return nil, why end|  if not extra then return spec.cmd end"
)
killed=0; survived=0; broken=0; i=0
for m in "${mutants[@]}"; do
  file="${m%%|*}"; rest="${m#*|}"; name="${rest%%|*}"; rest="${rest#*|}"; old="${rest%%|*}"; new="${rest#*|}"
  i=$((i + 1)); dir="$WORK/m$i"; cp -r "$SRC" "$dir"
  if ! python3 - "$dir/$file" "$old" "$new" <<'PY'
import sys
p = sys.argv[1]; old = sys.argv[2].replace("\\n", "\n"); new = sys.argv[3].replace("\\n", "\n")
s = open(p).read(); n = s.count(old)
if n != 1:
    print(f"    mutation matched {n} times"); sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
  then echo "NOT APPLIED  $name"; broken=$((broken + 1)); continue; fi
  out="$(run_suite "$dir")"
  summary="$(printf '%s\n' "$out" | grep -oE '[0-9]+ passed, [0-9]+ failed' | tail -1)"
  if [ -n "$summary" ] && [ "${summary##*, }" = "0 failed" ]; then echo "SURVIVED     $name"; survived=$((survived + 1))
  else echo "KILLED       $name  (${summary:-aborted})"; killed=$((killed + 1)); fi
done
echo "mutants: $killed killed, $survived survived, $broken not applied"
[ "$survived" -eq 0 ] && [ "$broken" -eq 0 ]
