#!/usr/bin/env bash
# tests/crew_fallback_mutants.sh — every rule of "nothing is typed into an agent" (auto-agents.hand, v0.4.9) must be
# load-bearing in tests/crew_fallback_spec.lua, fallback_spec.lua, hand_spec.lua, no_typing_spec.lua,
# crew_sessions_spec.lua, diff_verdict_routing_spec.lua or diff_ui_spec.lua.
#
# Copies the tree, applies ONE mutation, runs the spec, and requires it to
# FAIL. The unmutated copy must pass first, and each mutation must match
# exactly once (a no-op mutant would read as killed on an unrelated red).
#
# The specs fake the daemon and the terminals, but crew.lua loads beside auto-core: AUTO_CORE_ROOT, as for
# tests/run-all.sh. Run on VM43:
#   AUTO_CORE_ROOT=<auto-core checkout> bash tests/crew_fallback_mutants.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
SRC="$PWD"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
: "${AUTO_CORE_ROOT:?set AUTO_CORE_ROOT to an auto-core checkout}"
export AUTO_CORE_ROOT
LOG_DIR="${MUTANT_LOG_DIR:-$WORK/logs}"
mkdir -p "$LOG_DIR"

# the specs; the summary is the worst of them (a mutant is killed by any)
run_suite() {
  (cd "$1" && for spec in tests/crew_fallback_spec.lua tests/fallback_spec.lua tests/hand_spec.lua tests/no_typing_spec.lua tests/crew_sessions_spec.lua tests/diff_verdict_routing_spec.lua tests/diff_ui_spec.lua; do
    output="$(timeout 180 nvim --headless -u NONE -l "$spec" 2>&1)"; rc=$?
    printf '%s\n' "$output"
    if ! grep -qE '^(Passed: )?[0-9]+( passed)?, (Failed: )?[0-9]+( failed)?$' <<< "$output" ||
      { [ "$rc" -ne 0 ] && ! grep -q '^  FAIL' <<< "$output"; }; then
      echo "MUTATION_ABORT $spec exit=$rc"
      echo "0 passed, 1 failed"
    fi
  done) | sed -E 's/^Passed: ([0-9]+), Failed: ([0-9]+)$/\1 passed, \2 failed/' | awk '/[0-9]+ passed, [0-9]+ failed/ { split($0, a, ", "); n = a[2] + 0; if (n > worst) worst = n; seen = 1; next } { print }
    END { if (seen) printf "%d passed, %d failed\n", 0, worst }'
}

cp -r "$SRC" "$WORK/base"
out="$(run_suite "$WORK/base")"
printf '%s\n' "$out" > "$LOG_DIR/baseline.log"
summary="$(printf '%s\n' "$out" | grep -oE '[0-9]+ passed, [0-9]+ failed' | tail -1)"
if [ -z "$summary" ] || [ "${summary##*, }" != "0 failed" ]; then
  echo "BASELINE NOT GREEN: ${summary:-no summary}"; printf '%s\n' "$out" | grep FAIL; exit 1
fi
echo "baseline: $summary"

C=lua/auto-agents/crew.lua
F=lua/auto-agents/fallback.lua
# file|name|old|new — literal strings (\n = newline); must occur exactly once.
H="lua/auto-agents/hand.lua"
Q="lua/auto-agents/diff/queue.lua"
U="lua/auto-agents/diff/ui.lua"
N="lua/auto-agents/terminal/native.lua"
I="lua/auto-agents/init.lua"
mutants=(
  "$C|an older daemon asked: the protocol gate dropped|  return (tonumber(h.protocol) or 0) >= M.FALLBACK_PROTOCOL and (not c.can or c:can(\"mail.fallbacks\"))|  return true"
  "$C|a lost epoch asked again|      if c == M.CODE_METHOD_NOT_FOUND or c == M.CODE_STALE_EPOCH then return end|      if c == M.CODE_METHOD_NOT_FOUND then return end"
  "$C|never asked again after a job|    later(st, a, 0, function() poll_fallbacks(st, a) end) -- off this answer: the next poll waits on the daemon|    local _ = a"
  "$C|a job reported delivered|job.id, job.lease, \"unknown\" }|job.id, job.lease, \"delivered\" }"
  "$C|a job reported under another lease|job.id, job.lease, \"unknown\" }|job.id, job.id, \"unknown\" }"
  "$C|the user not told of a job|    st.notify(require(\"auto-agents.hand\").waiting(job, kind), vim.log.levels.WARN)|    local _ = kind"
  "$C|told each time a job is offered|  if not st.told[job.id] then|  if true then"
  "$C|the agent's kind not looked up|h.codename == job.codename then kind = h.kind end end|h.codename == job.id then kind = h.kind end end"
  "$C|agy's bridge told of to nobody|          st.notify((\"%s's mail bridge isn't running|          local _ = select(1, (\"%s's mail bridge isn't running"
  "$C|told of agy's bridge though it runs|e.scope == st.scope and e.why == \"no_endpoint\" then|e.scope == st.scope then"
  "$H|a kind that reads no mail sent mail|  if not (session and M.READS_MAIL[session.kind]) then|  if not session then"
  "$H|one with no session sent mail|  if not (session and M.READS_MAIL[session.kind]) then|  if session and not M.READS_MAIL[session.kind] then"
  "$H|a refusal said to be in its mail|    if ok and sent == true then|    if ok then"
  "$H|an unknown outcome taken for a refusal|  if ok and sent ~= \"retry\" then return by_hand|  if true then return by_hand"
  "$H|an unknown outcome leaves no text|  local where = copy(text) -- NOTE|  local where = \"gone\" -- NOTE"
  "$H|the text not left to the user|  local where = copy(text)\n  notify((\"%s: %s|  local where = \"on the clipboard\"\n  notify((\"%s: %s"
  "$H|every send one key|  return (\"hand-%s-%d-%d\"):format(ok and inst or tostring(vim.fn.getpid()), vim.uv.hrtime(), _n)|  return \"hand\""
  "$H|an ended agent handed to|  if not (term and term:is_alive()) then return false|  if not term then return false"
  "$H|nothing handed over as something|or msg.body == \"\" then|then"
  "$H|a clipboard that took nothing trusted|  if vim.fn.has(\"clipboard\") == 1 then|  if true then return \"on the clipboard\" end\n  if false then"
  "$H|a withdrawn message's text not shown|:format(who, from, M.line(job.text, M.MAX_LEFT))|:format(who, from, \"\")"
  "$H|a codename shown as it came|from, who = M.line(job.from), M.line(job.codename)|from, who = M.line(job.from), job.codename"
  "$Q|a reason lost with its mail|    if comment ~= nil and comment ~= \"\" then require|    if false then require"
  "$Q|told of a verdict with no reason|    if comment ~= nil and comment ~= \"\" then require|    if true then require"
  "$Q|a mailed verdict told as lost|    if ok and sent == true then return end|    local _ = ok"
  "$Q|reject says nothing of its mail|  return mailed|  return true"
  "$U|a reason in its verdict's mail handed over too|            if mailed then return end|            local _ = mailed"
  "$U|any originator taken for mailed|            if mailed then return end|            if req.originator then return end"
  "$U|what no one got isn't kept|require(\"auto-agents.hand\").keep(body)|\"gone\""
  "$F|told again for the same id|  if _told[key] then return true end|  local _ = _told"
  "$F|told of an agent that isn't here|  if not (term and term:is_alive()) then return false, (\"no slot runs %s\"):format(name) end|  local _ = term"
  "$F|told of one whose program ended|  if not (term and term:is_alive()) then|  if not term then"
  "$F|another Neovim's agent told of|    if ok and inst ~= instance then return false, \"another Neovim's agent\" end|    local _ = inst"
  "$F|kept as told with nothing told|  if what == \"\" then return false, \"nothing to tell\" end|  local _ = what"
  "$N|a slot's terminal written to again|function Instance:kill(_signal)|function Instance:send(text) vim.api.nvim_chan_send(self.jobid, text) return true end\n\nfunction Instance:kill(_signal)"
  "$I|a key pressed into a slot|---Sorted list of slot numbers that have a bootstrap entry|function M.press(slot) M.state.slot_terminals[slot]:send(\"x\") end\n\n---Sorted list of slot numbers that have a bootstrap entry"
)

killed=0; survived=0; broken=0; i=0
for m in "${mutants[@]}"; do
  file="${m%%|*}"; rest="${m#*|}"
  name="${rest%%|*}"; rest="${rest#*|}"
  old="${rest%%|*}"; new="${rest#*|}"
  i=$((i + 1)); dir="$WORK/m$i"
  cp -r "$SRC" "$dir"
  if ! python3 - "$dir/$file" "$old" "$new" <<'PY'
import sys
p = sys.argv[1]
old = sys.argv[2].replace("\\n", "\n")
new = sys.argv[3].replace("\\n", "\n")
s = open(p).read()
n = s.count(old)
if n != 1:
    print(f"    mutation matched {n} times"); sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
  then
    echo "NOT APPLIED  $name"; broken=$((broken + 1)); continue
  fi
  out="$(run_suite "$dir")"
  printf '%s\n' "$out" > "$LOG_DIR/m$i.log"
  summary="$(printf '%s\n' "$out" | grep -oE '[0-9]+ passed, [0-9]+ failed' | tail -1)"
  if grep -q '^MUTATION_ABORT' <<< "$out" ||
    { [ "${summary##*, }" != "0 failed" ] && ! grep -q '^  FAIL' <<< "$out"; }; then
    echo "INVALID      $name (no completed behavioral proof)"
    broken=$((broken + 1))
  elif [ -n "$summary" ] && [ "${summary##*, }" = "0 failed" ]; then
    echo "SURVIVED     $name"; survived=$((survived + 1))
  else
    echo "KILLED       $name  (${summary:-aborted})"
    printf '%s\n' "$out" | grep -E '^  FAIL' | head -3 | sed 's/^/               /'
    killed=$((killed + 1))
  fi
done
echo "mutants: $killed killed, $survived survived, $broken not applied"
[ "$survived" -eq 0 ] && [ "$broken" -eq 0 ]
