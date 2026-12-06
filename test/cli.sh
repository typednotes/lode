#!/usr/bin/env bash
# Native stdio: real local Git and Lean, persisted sessions and stream contract.
set -euo pipefail
source "$(dirname "$0")/common.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/lode-cli.XXXXXX")"
work="$(cd "$work" && pwd -P)"
trap 'rm -rf -- "$work"' EXIT
cd "$work"
mkdir seed
cp "$test_root/lean-toolchain" seed/
printf 'name = "demo"\ndefaultTargets = ["Demo"]\n[[lean_lib]]\nname = "Demo"\n' >seed/lakefile.toml
printf 'def Demo.answer : Nat := 42\n' >seed/Demo.lean
seed_remote "$work/seed" "$work/remote.git"
url="file://$work/remote.git"
run() {
  without_lode_env env "LODE_WORKDIR=$work/state" LODE_TOKEN=stdio-secret \
    LODE_MODEL_API_KEY=stdio-secret-key "$@"
}
status() {
  local want=$1 got=0
  shift
  run "$@" >stdout 2>stderr || got=$?
  [[ "$got" == "$want" ]] || fail "expected status $want, got $got: $(cat stderr)"
  [[ "$want" == 0 || ! -s stdout ]] || fail 'failure polluted stdout'
}
sid() {
  sed -n 's/^\[lode\] session \([0-9a-f]\{32\}\)$/\1/p' stderr | head -n1
}
config() {
  local extra=${3-'{}'}
  jq -n --arg url "$url" --argjson script "$(jq -nc "$2")" --argjson extra "$extra" \
    '{source: {$url, branch:"main"}, model:{api:"scripted",$script}} + $extra' >"$1.json"
}
call_lode() { status "$1" "$built_lode" "${@:2}"; }

for command in '--help' 'run --help'; do
  read -ra args <<<"$command"
  call_lode 0 "${args[@]}"
  grep -q stdin stdout
  grep -q 'LODE_RUN_TIMEOUT defaults to 3600' stdout
  [[ ! -s stderr ]]
done
call_lode 2 unknown
call_lode 2 run
call_lode 2 run --repo
call_lode 2 run --repo . --agent bad
config full '[
  {text:"Working.", calls:[
    {name:"write", arguments:{path:"Demo.lean",content:"def Demo.answer : Nat := 43\n"}},
    {name:"check",arguments:{}},{name:"publish",arguments:{message:"CLI smoke test"}}]},
  {text:"Published 43."},{text:"Resumed."}
]'
printf 'Update the answer.\nThen publish. ✓\n' >task
call_lode 0 run --config full.json <task
cmp stdout <(printf 'Published 43.\n')
grep -q Working stderr
grep -q 'Build succeeded' stderr
grep -q Published stderr
[[ "$(git -C remote.git show main:Demo.lean)" == 'def Demo.answer : Nat := 43' ]]
[[ "$(git -C remote.git log -1 --format=%s main)" == 'CLI smoke test' ]]
session="$(sid)"
log="$work/state/sessions/$session/log.jsonl"
jq -es --rawfile task task 'map(select(.type == "user"))[0].text == $task' "$log" >/dev/null
call_lode 0 run --resume "$session" <task
cmp stdout <(printf 'Resumed.\n')
jq -es 'map(select(.kind == "run_finished")) | length == 2' "$log" >/dev/null

before=("$work"/state/sessions/*)
call_lode 2 run --config full.json </dev/null
call_lode 2 run --config full.json < <(printf ' \n')
call_lode 2 run --config full.json < <(printf '\377')
head -c 1048577 /dev/zero | tr '\000' x >large-input
call_lode 2 run --config full.json <large-input
after=("$work"/state/sessions/*)
[[ "${#before[@]}" == "${#after[@]}" ]]
call_lode 1 run --resume 00000000000000000000000000000000 <task

config denied '[{calls:[{name:"write",arguments:{path:"denied.txt",content:"no"}}]},{text:"Recovered."}]' '{"tools":[]}'
call_lode 0 run --config denied.json <task
cmp stdout <(printf 'Recovered.\n')
grep -Fq '[tool error] write' stderr
grep -q 'denied by the session tool policy' stderr
[[ ! -e "$work/state/sessions/$(sid)/checkout/denied.txt" ]]
config fuel '[{calls:[{name:"read", arguments:{path:"Demo.lean"}}]},{text:"Recovered after fuel."}]'
status 1 env LODE_MAX_STEPS=1 "$built_lode" run --config fuel.json <task
grep -q out_of_fuel stderr
call_lode 0 run --resume "$(sid)" <task
cmp stdout <(printf 'Recovered after fuel.\n')
status 0 env LODE_MAX_STEPS=unlimited "$built_lode" run --config fuel.json <task
cmp stdout <(printf 'Recovered after fuel.\n')
config timed '[{calls:[{name:"bash",arguments:{command:"sleep 5; touch past-deadline"}}]},{text:"Unexpected completion."}]'
status 1 env LODE_RUN_TIMEOUT=1 "$built_lode" run --config timed.json <task
grep -q run_timeout stderr
[[ ! -e "$work/state/sessions/$(sid)/checkout/past-deadline" ]]
config no-key '[]' '{"model":{"api":"openai","name":"fixture","baseUrl":"https://example.com/v1"}}'
call_lode 1 run --config no-key.json <task
grep -q 'no model credentials' stderr
jq '.source.branch = "missing"' full.json >bad.json
call_lode 1 run --config bad.json <task
config message '[]' '{"message":"not from stdin"}'
call_lode 1 run --config message.json <task
printf 'PASS: CLI streams, UTF-8 input, Git publication, policy, run limits and persisted resume\n'
