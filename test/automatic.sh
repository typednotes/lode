#!/usr/bin/env bash
# Background checkout, immutable retry keys and question pause/resume.
set -euo pipefail
source "$(dirname "$0")/common.sh"
clear_lode_env
work="$(mktemp -d "${TMPDIR:-/tmp}/lode-automatic.XXXXXX")"
work="$(cd "$work" && pwd -P)"
port="$(test_port)"
base="http://127.0.0.1:$port"
token=automatic-fixture
mkdir "$work/seed" "$work/bin"
printf 'Automatic interaction fixture\n' >"$work/seed/README.md"
seed_remote "$work/seed" "$work/remote.git"
export FIXTURE_GIT="$(command -v git)" FIXTURE_DIR="$work"
cat >"$work/bin/git" <<'SH'
#!/usr/bin/env bash
# Deliberately keep checkout pending until the client has tested retries.
for argument in "$@"; do
  if [[ "$argument" == clone ]]; then
    touch "$FIXTURE_DIR/clone-entered"
    for _ in $(seq 200); do
      [[ -f "$FIXTURE_DIR/release" ]] && break
      sleep .05
    done
    [[ -f "$FIXTURE_DIR/release" ]] || exit 1
    break
  fi
done
exec "$FIXTURE_GIT" "$@"
SH
chmod 700 "$work/bin/git"
PATH="$work/bin:$PATH" LODE_PORT=$port LODE_ALLOW_LOCAL=1 LODE_TOKEN=$token LODE_WORKDIR="$work/state" \
  "$built_lode" >"$work/lode.log" 2>&1 &
lode_pid=$!
cleanup() {
  local status=$?
  touch "$work/release"
  kill "$lode_pid" 2>/dev/null || true
  wait "$lode_pid" 2>/dev/null || true
  if (( status != 0 )); then cat "$work/lode.log" >&2; fi
  rm -rf -- "$work"
}
trap cleanup EXIT
wait_health "$base" "$lode_pid" "$work/lode.log"

spec="$(jq -nc --arg url "file://$work/remote.git" '{
  source:{$url,branch:"main"},background:true,requestKey:"same-immutable-request",
  model:{api:"scripted",script:[
    {calls:[{name:"ask_user",arguments:{text:"How should prices be rounded?",options:["up","down"],freeText:false}},
            {name:"write",arguments:{path:"must-not-exist.txt",content:"unsafe continuation"}}]},
    {calls:[{name:"write",arguments:{path:"after-answer.txt",content:"confirmed"}}]},{text:"Done"}
  ]}
}')"
session="$(api POST /v0/sessions 201 "$spec")"
id="$(jq -er 'select(.backgroundCheckout).id' <<<"$session")"
path="/v0/sessions/$id"
for _ in $(seq 100); do [[ -e "$work/clone-entered" ]] && break; sleep .05; done
[[ -e "$work/clone-entered" ]]
api GET "$path" 200 | jq -e '.state == "opening"' >/dev/null
api POST /v0/sessions 201 "$spec" | jq -e --arg id "$id" '.id == $id' >/dev/null
changed="$(jq '.source.path = "other"' <<<"$spec")"
api POST /v0/sessions 502 "$changed" | jq -e '.error | contains("different immutable session contract")' >/dev/null
touch "$work/release"
wait_json "$path" '.state == "idle"' >/dev/null
message='{"text":"Generate the fixture","messageKey":"first-intent"}'
api POST "$path/messages" 202 "$message" >/dev/null
question="$(wait_json "$path" '.state == "waiting"' | jq -er .question.id)"
checkout="$work/state/sessions/$id/checkout"
[[ ! -e "$checkout/must-not-exist.txt" ]]
answer() {
  api POST "$path/answer" "$1" "$(jq -nc --arg id "$question" --arg answer "$2" '{$id,$answer}')" >/dev/null
}
answer 409 invented
answer 202 up
final="$(wait_json "$path" '.state == "idle"')"
jq -e '.question == null' <<<"$final" >/dev/null
[[ "$(cat "$checkout/after-answer.txt")" == confirmed ]]
answer 409 down
api POST "$path/messages" 202 "$message" >/dev/null
jq -e --argjson before "$(jq -er .entries <<<"$final")" '.entries == $before' \
  < <(api GET "$path" 200) >/dev/null

cancel="$(jq '.requestKey="cancel-question" | .model.script=[
 {calls:[{name:"ask_user",arguments:{text:"Continue?",options:["yes"],freeText:false}}]},
 {calls:[{name:"write",arguments:{path:"after-cancel.txt",content:"must not execute"}}]}
]' <<<"$spec")"
id="$(api POST /v0/sessions 201 "$cancel" | jq -er .id)"
path="/v0/sessions/$id"
wait_json "$path" '.state == "idle"' >/dev/null
api POST "$path/messages" 202 '{"text":"Ask then wait"}' >/dev/null
question="$(wait_json "$path" '.state == "waiting"' | jq -er .question.id)"
api POST "$path/abort" 202 '{}' >/dev/null
answer 409 yes
[[ ! -e "$work/state/sessions/$id/checkout/after-cancel.txt" ]]
printf 'PASS: nonblocking checkout, idempotency, question continuation and cancellation\n'
