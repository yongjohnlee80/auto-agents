#!/usr/bin/env bash
# tests/roster_mutants.sh — every rule of one agent, one name (auto-agents.roster, where a name is given,
# and a slot's start) must be load-bearing in tests/roster_spec.lua. The matrix and its scoring are in
# tests/mutants.py. Run on the gate host only.
cd "$(dirname "$0")/.." || exit 1
exec python3 tests/mutants.py roster
