#!/usr/bin/env bash
# Opt-in comparison of one local, fixture-only tool turn and persisted resume.
set -euo pipefail
source "$(dirname "$0")/common.sh"
command -v pi >/dev/null || fail 'Install Pi to run the opt-in parity check.'
work="$(mktemp -d "${TMPDIR:-/tmp}/lode-pi.XXXXXX")"
work="$(cd "$work" && pwd -P)"
port="$(test_port)"
upstream="http://127.0.0.1:$port"
"$test_fixture" pi "$port" "$work/requests.jsonl" >"$work/fixture.log" 2>&1 &
fixture_pid=$!
cleanup() {
  local status=$?
  kill "$fixture_pid" 2>/dev/null || true
  wait "$fixture_pid" 2>/dev/null || true
  if (( status != 0 )); then cat "$work/fixture.log" >&2; fi
  rm -rf -- "$work"
}
trap cleanup EXIT
wait_health "$upstream" "$fixture_pid" "$work/fixture.log"
mkdir "$work"/{seed,pi,pi-sessions}
printf 'Parity fixture\n' >"$work/seed/README.md"
seed_remote "$work/seed" "$work/remote.git"
jq -n --arg url "$upstream/v1" '{
  providers:{fixture:{baseUrl:$url,api:"openai-completions",apiKey:"local-fixture",
    models:[{id:"fixture",maxTokens:2048,contextWindow:65536}]}}
}' >"$work/pi/models.json"
task='Write the Lean fixture.'
resume='Resume the fixture session.'
fixture_source='def add (a b : Nat) : Nat := a + b'
run_lode() {
  without_lode_env env LODE_WORKDIR="$work/state" LODE_MODEL_API=openai LODE_MODEL_NAME=fixture \
    LODE_MODEL_BASE_URL="$upstream/v1" LODE_MODEL_API_KEY=local-fixture "$built_lode" run "$@"
}
[[ "$(printf '%s' "$task" | run_lode --repo "$work/remote.git")" == 'Wrote the fixture.' ]]
sessions=("$work"/state/sessions/*)
cmp "${sessions[0]}/checkout/Addition.lean" <(printf '%s\n' "$fixture_source")
[[ "$(printf '%s' "$resume" | run_lode --resume "${sessions[0]##*/}")" == 'Resumed the fixture.' ]]

# Pi sees only the disposable model registry and cannot open paid connections
# through inherited API keys or extensions.
run_pi() (
  cd "$work/seed"
  env -i "PATH=$PATH" "HOME=$work" "PI_CODING_AGENT_DIR=$work/pi" PI_OFFLINE=1 PI_TELEMETRY=0 \
    pi -p --offline --no-approve --no-extensions --no-mcp --no-skills --no-context-files --tools write \
    --model fixture/fixture --session-dir "$work/pi-sessions" "$@"
)
[[ "$(run_pi -- "$task")" == 'Wrote the fixture.' ]]
cmp "$work/seed/Addition.lean" <(printf '%s\n' "$fixture_source")
[[ "$(run_pi --continue -- "$resume")" == 'Resumed the fixture.' ]]
jq -es --arg task "$task" '
  length == 6 and
  all(group_by(.stream)[]; map(.role) == ["user","tool","user"] and
    (.[2].messages | tostring | contains("call_write") and contains($task)))
' "$work/requests.jsonl" >/dev/null
printf 'PASS: Lode and Pi write the same file, deliver the tool result and resume persisted history\n'
