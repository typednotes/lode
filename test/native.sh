#!/usr/bin/env bash
# Native provider wire formats, replay, policy narrowing and restart.
set -euo pipefail
source "$(dirname "$0")/common.sh"
binary="${1:-$built_lode}"
clear_lode_env
work="$(mktemp -d "${LODE_TEST_TMP:-${TMPDIR:-/tmp}}/lode-native.XXXXXX")"
work="$(cd "$work" && pwd -P)"
fixture_pid=
lode_pid=
cleanup() {
  local status=$?
  for pid in "$lode_pid" "$fixture_pid"; do
    [[ -z "$pid" ]] || { kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; }
  done
  if (( status != 0 )); then
    cat "$work/native-errors.log" "$work/lode.log" "$work/fixture.log" 2>/dev/null >&2 || true
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT

fixture_port="$(test_port)"
upstream="http://127.0.0.1:$fixture_port"
"$test_fixture" native "$fixture_port" "$work" >"$work/fixture.log" 2>&1 &
fixture_pid=$!
wait_health "$upstream" "$fixture_pid" "$work/fixture.log"
port="$(test_port)"
base="http://127.0.0.1:$port"
token=fixture
export LODE_TOKEN=$token LODE_ALLOW_LOCAL=1 LODE_WORKDIR="$work/state" LODE_PORT=$port LODE_LIAISON_URL=$upstream
mkdir "$work/seed"
printf 'fixture\n' >"$work/seed/fixture.txt"
seed_remote "$work/seed" "$work/remote.git"
start() {
  "$binary" >>"$work/lode.log" 2>&1 &
  lode_pid=$!
  wait_health "$base" "$lode_pid" "$work/lode.log"
}
start

credentials() {
  jq -nc --arg provider "$1" --arg id "${2:-initial}" --arg orgId "${3:-org}" \
    --arg account "${4:-user/conn}" --arg action "${5:-inference.generate}" '{
    $account,cost:3,warrant:{$id,$orgId,tag:"00",caveats:[
      {kind:"expiresAt",value:"9999999999"},{kind:"capability",$provider,$action},
      {kind:"resource",value:"conn"},{kind:"budget",value:"1000"},{kind:"runId",value:("changing-run-"+$id)}
    ]}
  }'
}
create() {
  local request
  request="$(jq -nc --arg url "file://$work/remote.git" --arg name "$2" --arg api "$3" \
    --argjson credentials "$(credentials "$1")" --argjson context "${4:-200000}" '{
      source:{$url,branch:"main"},tools:["todo"],model:{
        $api,$name,baseUrl:"https://fixture.invalid/v1",maxTokens:256,contextWindow:$context,$credentials
      }
    }')"
  api POST /v0/sessions 201 "$request" | jq -er .id
}
send() { api POST "/v0/sessions/$1/messages" 202 "$(jq -nc --arg text "$2" '{$text}')" >/dev/null; }
finished() { wait_json "/v0/sessions/$1/messages?wait=1" '.running == false and .entries[-1].kind == "run_finished"'; }
requests() {
  jq -cs --arg id "$1" 'map(select(.call.context.sessionId == $id))' "$work/native.jsonl"
}

while read -r provider model protocol; do
  id="$(create "$provider" "$model" "$protocol")"
  send "$id" 'Implement the fixture'
  finished "$id" | jq -e '
    ([.entries[] | select(.type=="tool_results") | .results][0] |
      length == 12 and .[0].isError == false and all(.[1:][]; .isError)) and
    any(.entries[]; .type == "user" and (.text | contains("cut off")))
  ' >/dev/null
  checkout="$work/state/sessions/$id/checkout"
  [[ ! -e "$checkout/DENIED" && ! -e "$checkout/DENIED_BASH" ]]
  cmp "$checkout/fixture.txt" "$work/seed/fixture.txt"
  api GET "/v0/sessions/$id" 200 | jq -e '
    .tools == ["todo"] and .todos[0].content == "checked" and
    .usage == {input:18,output:6,cacheRead:12,cacheWrite:0}
  ' >/dev/null
  requests "$id" | jq -e --arg model "$model" 'length == (if $model=="chat-test" then 4 else 3 end)' >/dev/null
  printf 'PASS: %s/%s native replay, policy, usage and continuation\n' "$provider" "$model"
done <<'CASES'
anthropic claude-test anthropic
groq chat-test openai
openai gpt-6-test responses
gemini gemini-test gemini
radius radius-test pi
opencode-go minimax-m3 anthropic
opencode-go qwen3.8-max anthropic
opencode qwen3.8-max openai
opencode-go muse-spark-1.3-contributor responses
github-copilot gpt-5-mini openai
github-copilot gpt-6 responses
github-copilot claude-test anthropic
CASES

id="$(create openai gpt-6-test responses 8000)"
send "$id" 'Compact this conversation'
finished "$id" | jq -e 'any(.entries[]; .type=="compaction")' >/dev/null

id="$(create groq refresh-test openai)"
path="/v0/sessions/$id"
send "$id" 'Wait for refresh'
for _ in $(seq 200); do [[ -s "$work/entered" ]] && break; sleep .05; done
[[ "$(cat "$work/entered")" == "$id" ]]
api POST "$path/messages" 202 "$(jq -nc --argjson model "$(credentials groq fresh)" \
  '{text:"Narrow now",tools:[],credentials:{$model}}')" >/dev/null
touch "$work/release"
finished "$id" | jq -e '
  [.entries[] | select(.type=="tool_results") | .results][0] | length == 12 and all(.[]; .isError)
' >/dev/null
requests "$id" | jq -e '.[0].warrant.id=="initial" and all(.[1:][]; .warrant.id=="fresh")' >/dev/null
for invalid in '["todo"]' '["unknown"]' null; do
  api POST "$path/messages" 400 "$(jq -nc --argjson tools "$invalid" '{text:"Widen",$tools}')" >/dev/null
done
put_credentials() {
  local expected=$1
  shift
  api PUT "$path/credentials" "$expected" "$(jq -nc --argjson model "$(credentials "$@")" '{$model}')" >/dev/null
}
put_credentials 400 groq initial other
put_credentials 400 groq initial org other/conn
put_credentials 400 openai
put_credentials 400 groq initial org user/conn read
api PUT "$path/credentials" 400 "$(jq -nc --argjson model "$(credentials groq new)" '{$model,tools:["bash"]}')" >/dev/null
api POST "$path/messages" 400 "$(jq -nc --argjson model "$(credentials groq unapplied)" \
  '{text:"Bad agent",agent:"invalid",credentials:{$model}}')" >/dev/null
send "$id" 'Verify unchanged credentials'
finished "$id" >/dev/null
requests "$id" | jq -e '.[-1].warrant.id=="fresh"' >/dev/null
api GET "$path" 200 | jq -e '.tools == []' >/dev/null

kill "$lode_pid"
wait "$lode_pid" || true
lode_pid=
start
api GET "$path" 200 | jq -e '.tools == []' >/dev/null
put_credentials 200 groq restored
api POST "$path/messages" 400 '{"text":"Restore todo","tools":["todo"]}' >/dev/null
api GET "$path" 200 | jq -e '.tools == []' >/dev/null
[[ ! -s "$work/native-errors.log" ]]
printf 'PASS: compaction, credential refresh, policy narrowing and restart\n'
