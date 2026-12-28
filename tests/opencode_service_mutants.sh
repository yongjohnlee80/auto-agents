#!/usr/bin/env bash
# tests/opencode_service_mutants.sh — every rule that keeps an OpenCode agent off OpenCode's shared
# background server (auto-agents.opencode_service, the probe it asks, the command a spawn starts
# with, and a slot's real start) must be load-bearing in tests/opencode_service_spec.lua and
# tests/opencode_spawn_spec.lua. The matrix and its scoring are in tests/mutants.py: a kill counts
# only when the suite ran to its summary and the assertion the mutant names failed; a run with no
# summary is invalid and fails the matrix. Run on the gate host only.
cd "$(dirname "$0")/.." || exit 1
exec python3 tests/mutants.py opencode_service
