#!/usr/bin/env bash
# Config precedence, Secrets, direct keys, OAuth and extensions (S1–S5, S7).
set -euo pipefail
source "$(dirname "$0")/common.sh"
clear_lode_env
work="$(mktemp -d "${TMPDIR:-/tmp}/lode-settings.XXXXXX")"
work="$(cd "$work" && pwd -P)"
fixture_pid=
lode_pid=
cleanup() {
  local status=$?
  for pid in "$lode_pid" "$fixture_pid"; do
    [[ -z "$pid" ]] || { kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; }
  done
  if (( status != 0 )); then
    cat "$work/lode.log" "$work/fixture.log" 2>/dev/null >&2 || true
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT

fixture_port="$(test_port)"
upstream="http://127.0.0.1:$fixture_port"
model="$upstream/v1"
port="$(test_port)"
base="http://127.0.0.1:$port"
callback="/v0/model-oauth/callback"
token=fixture-server-token
export LODE_TOKEN=$token LODE_SECRETS_TOKEN=fixture-vault-token
"$test_fixture" settings "$fixture_port" "$work" >"$work/fixture.log" 2>&1 &
fixture_pid=$!
wait_health "$upstream" "$fixture_pid" "$work/fixture.log"
cd "$work"
mkdir seed
cp "$test_root/lean-toolchain" seed/
printf 'def answer : Nat := 42\n' >seed/Demo.lean
printf 'name = "demo"\n[[lean_lib]]\nname = "Demo"\n' >seed/lakefile.toml
seed_remote "$work/seed" "$work/repo.git"
state="$work/state"
toolchain="$(cat seed/lean-toolchain)"
export LODE_SETTINGS="$work/settings.toml"
cat >"$LODE_SETTINGS" <<TOML
workdir = "$state"
allowLocal = true
toolchain = "$toolchain"
linenRev = "test-linen-pin"
[model]
provider = "scaleway"
name = "settings-fixture"
baseUrl = "$model"
[secrets]
baseUrl = "$upstream"
modelKeyPath = "lode/test-model"
TOML

"$built_lode" secrets store-model-key --dry-run
LODE_MODEL_API_KEY=fixture-api-key expect_failure "$built_lode" secrets store-model-key </dev/null
[[ ! -e vault.jsonl ]]
LODE_MODEL_API_KEY=fixture-api-key "$built_lode" secrets store-model-key --yes >store.log 2>&1
expect_failure grep -q fixture-api-key store.log
jq -e --arg model "$model" '. == {modelBaseUrl:$model,apiKey:"fixture-api-key"}' record.json >/dev/null
printf 'Check the project.\n' | "$built_lode" run --repo repo.git >answer
cmp answer <(printf 'Fixture reply.\n')
jq -e --arg toolchain "$toolchain" '
  .auth == "Bearer fixture-api-key" and .body.model == "settings-fixture" and
  any(.body.messages[]; .content | contains("test-linen-pin") and contains($toolchain))
' < <(tail -n1 inference.jsonl) >/dev/null

# These CLI calls share the real model server and check the relative repo and
# user-state defaults as well as operator-configured direct credentials.
mkdir home
printf 'task\n' | without_lode_env env HOME="$work/home" XDG_STATE_HOME="$work/home/.local/state" \
  LODE_MODEL_API=openai LODE_MODEL_NAME=fixture LODE_MODEL_BASE_URL="$model" \
  LODE_MODEL_API_KEY=stdio-secret-key "$built_lode" run --repo repo.git --agent plan >answer 2>progress
cmp answer <(printf 'Fixture reply.\n')
expect_failure grep -q stdio-secret-key answer progress
jq -e '.auth == "Bearer stdio-secret-key" and any(.body.messages[]; .content == "task\n")' \
  < <(tail -n1 inference.jsonl) >/dev/null
default_sessions=("$work"/home/.local/state/lode/sessions/*/session.json)
[[ -f "${default_sessions[0]}" ]]

# A USD budget reserves the input count and configured output cap before sending.
budget_call() {
  printf 'Read Demo.lean.\n' | without_lode_env env LODE_WORKDIR="$work/budget-state" \
    LODE_MODEL_API=responses LODE_MODEL_NAME="$2" LODE_MODEL_BASE_URL="$model" \
    LODE_MODEL_API_KEY=budget-fixture-key LODE_MODEL_MAX_TOKENS=256 \
    LODE_MAX_USD="$1" LODE_INPUT_USD_PER_MILLION=1 LODE_OUTPUT_USD_PER_MILLION=1 \
    "$built_lode" run --repo repo.git --agent plan >budget.out 2>budget.err
}
expect_failure budget_call 0.000265 budget-fixture
grep -q 'model budget exhausted' budget.err
[[ -s budget-counts.jsonl && ! -e budget-responses.jsonl ]]
expect_failure budget_call 0.000266 budget-fixture
grep -q 'model budget exhausted' budget.err
[[ $(wc -l < budget-responses.jsonl | tr -d '[:space:]') == 1 ]]
budget_call 0.000279 budget-fixture
cmp budget.out <(printf 'Budget reply.\n')
[[ $(wc -l < budget-responses.jsonl | tr -d '[:space:]') == 3 ]]
expect_failure budget_call 0.01 budget-retry-fixture
grep -q 'model API answered 503' budget.err
[[ $(wc -l < budget-responses.jsonl | tr -d '[:space:]') == 4 ]]

export LODE_PORT=$port LODE_SETTINGS="$work/invalid-fallback.toml" LODE_OAUTH_CLIENT_SECRET=fixture-client-secret
jq -n --arg workdir "$state" --arg model "$model" --arg upstream "$upstream" \
  --arg callback "$base$callback" '{
  port:1, $workdir, allowLocal:true, model:{provider:"baseten", name:"http-fixture", baseUrl:$model},
  secrets:{baseUrl:$upstream, modelKeyPath:"lode/test-model"},
  modelOAuth:{authorizationUrl:($upstream+"/authorize"), tokenUrl:($upstream+"/token"),
              redirectUri:$callback, clientId:"lode-fixture", scope:"inference offline_access"}
}' >settings.json
start() {
  "$built_lode" serve --settings "$work/settings.json" >>lode.log 2>&1 &
  lode_pid=$!
  wait_health "$base" "$lode_pid" "$work/lode.log"
}
start
spec="$(jq -nc --arg url "file://$work/repo.git" '{source:{$url,branch:"main"}}')"
session="$(api POST /v0/sessions 201 "$spec")"
jq -e '.model.name == "http-fixture"' <<<"$session" >/dev/null
id="$(jq -er .id <<<"$session")"
endpoint="/v0/sessions/$id"
key_url="$(jq -er .modelKeyUrl <<<"$session")"
wait_json "$endpoint" '.checkout == "ready"' >/dev/null
send() {
  api POST "$endpoint/messages" 202 '{"text":"Check again."}' >/dev/null
  wait_json "$endpoint/messages" '.running == false'
}
last_auth() {
  tail -n1 inference.jsonl | jq -e --arg value "Bearer $1" '.auth == $value' >/dev/null
}
finished() { send | jq -e '.entries[-1].kind == "run_finished"' >/dev/null; }

api PUT "$key_url" 401 '{"apiKey":"fixture-client-key"}' '' >/dev/null
api PUT "$key_url" 400 '{"apiKey":"bad\nkey"}' >/dev/null
api PUT "$key_url" 200 '{"apiKey":"fixture-client-key"}' | jq -e '.configured == true' >/dev/null
finished
last_auth fixture-client-key
api PUT "$key_url" 200 '{"apiKey":"fixture-declined-key"}' >/dev/null
send >declined.json
expect_failure grep -q fixture-declined-key declined.json
api PUT "$key_url" 200 '{"apiKey":null}' | jq -e '.configured == false' >/dev/null
jq '.apiKey = "fixture-vault-rotation"' record.json >rotated.json
mv rotated.json record.json
finished
last_auth fixture-vault-rotation

oauth="$(jq -er .modelOAuthUrl <<<"$session")"
api POST "$oauth" 401 '' '' >/dev/null
query() { tr '&' '\n' <<<"${1#*\?}" | sed -n "s/^$2=//p"; }
old="$(api POST "$oauth" 200 | jq -er .authorizationUrl)"
stale="$(query "$old" state)"
mkdir browser-bin
cat >browser-bin/open <<'SH'
#!/bin/sh
[ -z "$LODE_TOKEN" ] || exit 3
printf '%s\n' "$1" >"$BROWSER_FIXTURE"
SH
chmod 700 browser-bin/open
cp browser-bin/open browser-bin/xdg-open
PATH="$work/browser-bin:$PATH" BROWSER_FIXTURE="$work/browser-url" \
  "$built_lode" oauth "$base" "$id" --open >authorization-url
cmp browser-url authorization-url
url="$(cat authorization-url)"
[[ "$url" == "$upstream/authorize?"* ]]
[[ "$(query "$url" scope)" == inference%20offline_access ]]
[[ "$(query "$url" redirect_uri)" == "$(jq -nr --arg url "$base$callback" '$url|@uri')" ]]
[[ "$(query "$url" code_challenge_method)" == S256 ]]
query "$url" code_challenge >challenge
api GET "$callback?state=$stale&code=ab%2B012" 400 '' '' >/dev/null
valid="$callback?state=$(query "$url" state)&code=ab%2B012"
api GET "$valid&%73tate=$(query "$url" state)" 400 '' '' >/dev/null
curl -fsS -D headers "$base$valid" >/dev/null
grep -iq '^cache-control: no-store' headers
api GET "$valid" 400 '' '' >/dev/null
api GET "$endpoint" 200 | jq -e .modelOAuthConnected >/dev/null
finished
last_auth fixture-oauth-access
sleep 2
finished
last_auth fixture-oauth-rotated
jq -es '. == ["authorization_code","refresh_token"]' grants.jsonl >/dev/null

other="$(api POST /v0/sessions 201 "$(jq --arg wrong "$upstream/other" '.model.baseUrl=$wrong' <<<"$spec")")"
jq -e '.modelKeyUrl == null and .modelOAuthUrl == null' <<<"$other" >/dev/null
api PUT "/v0/sessions/$(jq -er .id <<<"$other")/model-key" 400 '{"apiKey":"blocked"}' >/dev/null
api PUT "$key_url" 200 '{"apiKey":"fixture-restart-key"}' >/dev/null

for allowed in false true; do
  launch="$(jq --argjson allowed "$allowed" '
    .message = "Find the Lean version." | .model = {api:"scripted",script:[
      {calls:[{name:"extension",arguments:{name:"lean_version",arguments:{}}}]},{text:"Done."}
    ]} | if $allowed then .tools=["extension"] else . end
  ' <<<"$spec")"
  sid="$(api POST /v0/sessions 201 "$launch" | jq -er .id)"
  wait_json "/v0/sessions/$sid/messages" '.running == false' | jq -e --argjson allowed "$allowed" '
    [.entries[] | select(.type == "tool_results") | .results[0]][0] |
    .isError != $allowed and (if $allowed then .content | contains("Lean (version") else true end)
  ' >/dev/null
done

expect_failure grep -Eq 'fixture-(client-key|declined-key|restart-key|vault-rotation|oauth-access|oauth-refresh|oauth-rotated|client-secret|vault-token)' \
  "$state/sessions/$id/"*.json*
kill "$lode_pid"
wait "$lode_pid" || true
lode_pid=
start
api GET "$endpoint" 200 | jq -e '.modelOAuthConnected == false' >/dev/null
finished
last_auth fixture-vault-rotation
printf 'PASS: settings, USD reservations, Secrets, key handoff, OAuth and compiled tool policy\n'
