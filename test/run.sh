#!/usr/bin/env bash
# Offline integration tests. Pure Lean guards are run separately by `lake test`.
set -euo pipefail
source "$(dirname "$0")/common.sh"
cd "$test_root"
usage() {
  cat <<'HELP'
Usage: bash test/run.sh [--pi]

Build the local fixture executables and run the Bash/Lean integration suite.
By default only deterministic local services are used. With --pi, run just
the opt-in parity comparison against an installed Pi, still with a local model.

Examples:
  bash test/run.sh
  bash test/run.sh --pi
HELP
}
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --pi)
    [[ $# == 1 ]] || { usage >&2; exit 2; }
    lake build --wfail lode lode-test-fixture
    bash test/pi_parity.sh
    exit ;;
  '') [[ $# == 0 ]] || { usage >&2; exit 2; } ;;
  *) usage >&2; exit 2 ;;
esac
bash test/project-runner.sh
lake build --wfail lode lode-test-fixture
for suite in e2e cli settings automatic lsp output cell_artifact cell_project cell_signature cell_scheduled liaison native; do
  printf '\n== %s ==\n' "$suite"
  bash "test/$suite.sh"
done
"$test_fixture" mcp
