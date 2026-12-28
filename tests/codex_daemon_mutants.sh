#!/usr/bin/env bash
# tests/codex_daemon_mutants.sh — every rule of auto-agents.codex_daemon (item 14 B: a Codex agent
# with no crew setup is kept off Codex's shared daemon) and of the probe it asks must be
# load-bearing in tests/codex_daemon_spec.lua. The matrix and its scoring are in tests/mutants.py:
# a kill counts only when the suite ran to its summary and the assertion the mutant names failed; a
# run with no summary is invalid and fails the matrix. Run on the gate host only.
cd "$(dirname "$0")/.." || exit 1
exec python3 tests/mutants.py codex_daemon
