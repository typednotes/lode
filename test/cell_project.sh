#!/usr/bin/env bash
# S11: Test role isolation, verification, publication and worker execution.
set -euo pipefail
source "$(dirname "$0")/common.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/lode-cell-project.XXXXXX")"
work="$(cd "$work" && pwd -P)"
fixture_pid=
cleanup() {
  local status=$?
  if [[ -n "$fixture_pid" ]]; then
    kill "$fixture_pid" 2>/dev/null || true
    wait "$fixture_pid" 2>/dev/null || true
  fi
  if (( status != 0 )); then cat "$work"/*.err >&2 || true; fi
  if [[ ${LODE_E2E_KEEP:-0} == 1 ]]; then
    printf 'Cell test files: %s\n' "$work" >&2
  else
    rm -rf -- "$work"
  fi
}
trap cleanup EXIT

linen="$test_root/.lake/packages/linen"
revision="$(git -C "$linen" rev-parse HEAD)"
mkdir -p "$work/cache/linen" "$work/seed/project"
ln -s "$linen" "$work/cache/linen/$revision"
printf 'notes/\n' >"$work/seed/project/.gitignore"
printf 'REPOSITORY_INSTRUCTIONS_SENTINEL\n' >"$work/seed/project/AGENTS.md"
seed_remote "$work/seed" "$work/remote.git"
printf 'Compute the sum of two natural numbers. INTENT_SENTINEL\n' > "$work/intent"

cat >"$work/sum-body" <<'LEAN'
fun input => pure ⟨input.val.1 + input.val.2, rfl⟩
LEAN
cat >"$work/sum-wire" <<'LEAN'
pure <| Codecs.withArguments contractRef codecRef
  (((ArgumentCodec.one Nat).pair (.one Nat)).refine fun _ => .ok ⟨True.intro⟩)
  (fun _ result => toJson result.val)
  fun input json => do
    let total ← fromJson? (α := Nat) json
    if correct : total = input.val.1 + input.val.2 then return ⟨total, correct⟩
    else throw "incorrect sum"
LEAN
jq -n --rawfile body "$work/sum-body" --rawfile wire "$work/sum-wire" '
  {input:"Nat × Nat", output:"fun _ => Nat", effects:"pure",
   requires:"fun _ => True", ensures:"fun input result => result = input.1 + input.2"} as $spec |
  [$spec, {body:$body}, {body:$wire}, {matches:false,reason:"REVIEW_SENTINEL"},
   $spec, {body:$body}, {body:$wire}, {matches:true,reason:"Matches the requested addition."}]' > "$work/cell-replies.json"
jq -n --arg url "file://$work/remote.git" '
  {source: {$url, branch:"main",path:"project"}, agent:"cell", tools:["init_cell","write_cell","check","publish"]}' >"$work/run.json"

fixture_port="$(test_port)"
upstream="http://127.0.0.1:$fixture_port"
"$test_fixture" settings "$fixture_port" "$work" >"$work/fixture.err" 2>&1 &
fixture_pid=$!
wait_health "$upstream" "$fixture_pid" "$work/fixture.err"
run() {
  without_lode_env env LODE_WORKDIR="$work/state" LODE_MODEL_API=responses LODE_MODEL_NAME=cell-fixture \
    LODE_MODEL_BASE_URL="$upstream/cell/v1" LODE_MODEL_API_KEY=cell-fixture-key \
    LODE_PACKAGE_CACHE="$work/cache" LODE_LINEN_REV="$revision" LODE_CHECK_TIMEOUT=90 \
    LODE_MAX_STEPS="${3:-8}" "$built_lode" run --config "$1" < "$2"
}
run "$work/run.json" "$work/intent" 4 2>"$work/rejected.err" && fail 'review rejection succeeded'
grep -q 'out_of_fuel' "$work/rejected.err"
[[ "$(git -C "$work/remote.git" rev-list --count main)" == 1 ]]
rejected="$(sed -n 's/^\[lode\] checkout //p' "$work/rejected.err")/project"
[[ ! -e "$rejected/Cell/Contract.lean" ]]
mv "$work/cell-requests.jsonl" "$work/rejected-requests.jsonl"
run "$work/run.json" "$work/intent" 8 2>"$work/sum.err"
checkout="$(sed -n 's/^\[lode\] checkout //p' "$work/sum.err")"
contract="$checkout/project/Cell/Contract.lean"
worker="$checkout/project/.lake/build/bin/cell-worker"
[[ "$(git -C "$work/remote.git" rev-list --count main)" == 2 ]]
[[ "$(git -C "$work/remote.git" show main:project/.gitignore)" == $'notes/\n.lake/' ]]
git -C "$work/remote.git" show main:project/lake-manifest.json |
  jq -e --arg revision "$revision" '.packages | length == 1 and .[0].rev == $revision' >/dev/null
jq -es --rawfile intent "$work/intent" --rawfile contract "$contract" '
  length == 8 and
  all(.[]; .store == false and (has("tools") | not) and
    (tostring | (contains("REVIEW_SENTINEL") or contains("REPOSITORY_INSTRUCTIONS_SENTINEL")) | not)) and
  .[0] == .[4] and .[1] == .[5] and .[2] == .[6] and
  .[0].input == [{role:"user",content:$intent}] and
  (.[0].instructions | contains("structure Specification")) and
  all(.[1],.[2]; .input == [{role:"user",content:$contract}] and
    (tostring | contains("INTENT_SENTINEL") | not)) and
  all(.[3],.[7]; .input | length == 2 and .[0].content == $intent and
    (.[1].content | contains($contract) and contains("Cell/Implementation/Core.lean") and contains("Cell/Implementation/Wire.lean")))' \
    "$work/cell-requests.jsonl" >/dev/null
printf '%s\n' '{"jsonrpc":"2.0","method":"call","id":1,"params":[9,4]}' \
  '{"jsonrpc":"2.0","method":"call","id":2,"params":[9]}' |
  "$worker" | jq -es 'length == 2 and .[0].result == 13 and .[1].error.code == -32602' >/dev/null

# Prose in a formalization is rejected before the implementation role sees it.
jq --slurpfile replies "$work/cell-replies.json" '
  .model = {api:"scripted", script:[{text:($replies[0][0] +
    {definitions:"-- INTENT_SENTINEL"} | tojson)}]}' "$work/run.json" >"$work/prose.json"
expect_failure run "$work/prose.json" "$work/intent" 1 2>"$work/prose.err"
grep -q 'without prose comments' "$work/prose.err"
expect_failure grep -q '^\[lode\] cell_implementation' "$work/prose.err"

# A wire type cannot become the domain input through a Lean alias.
jq --slurpfile replies "$work/cell-replies.json" '
  .model = {api:"scripted", script:[{text:($replies[0][0] + {
    definitions:"abbrev Wrapped := Lean.Json", input:"Wrapped",
    ensures:"fun _ _ => True"} | tojson)}]}' "$work/run.json" >"$work/wire-type.json"
expect_failure run "$work/wire-type.json" "$work/intent" 1 2>"$work/wire-type.err"
grep -q 'uses transport declaration Lean.Json' "$work/wire-type.err"

# The contract, core, and transport instance stay in separate modules for effects too.
git clone -q --bare "$work/seed" "$work/directory.git"
jq --arg url "file://$work/directory.git" \
  --rawfile definitions "$test_root/test/fixtures/DirectoryContract.lean" \
  --rawfile core "$test_root/test/fixtures/DirectoryImplementation.lean" \
  --rawfile adapter "$test_root/test/fixtures/DirectoryWire.lean" '
  .source.url = $url | .model = {api:"scripted", script:([
    {definitions:$definitions,input:"Unit",output:"fun _ => Array Listing",effects:"currentDirectory",
     requires:"fun _ => True",ensures:"fun _ _ => True"},
    {definitions:$core,body:"fun _ => do\n  let entries ← CurrentDirectory.entries\n  return ⟨listFiles entries, True.intro⟩"},
    {definitions:$adapter,body:"pure <| Codecs.withArguments contractRef codecRef (ArgumentCodec.none.refine fun _ => .ok ⟨True.intro⟩) (fun _ result => toJson result.val) (fun _ json => return ⟨← fromJson? json, True.intro⟩)"},
    {matches:true,reason:"Immediate regular files use human-readable sizes."}]
    | map({text:tojson}))}' "$work/run.json" > "$work/directory.json"
printf '%s\n' 'List regular files in the current directory with human-readable sizes.' > "$work/directory-intent"
run "$work/directory.json" "$work/directory-intent" 4 2>"$work/directory.err"
directory_checkout="$(sed -n 's/^\[lode\] checkout //p' "$work/directory.err")/project"
directory_worker="$directory_checkout/.lake/build/bin/cell-worker"
mkdir -p "$work/entries/subdir"
printf '1234567' > "$work/entries/small file.txt"
head -c 1536 /dev/zero > "$work/entries/large.bin"
ln -s large.bin "$work/entries/link"
(cd "$work/entries" && printf '%s\n' '{"jsonrpc":"2.0","method":"call","id":1,"params":[]}' | "$directory_worker") |
  jq -e '(.result | sort_by(.name)) == [{name:"large.bin", size:"1.5 KiB"}, {name:"small file.txt", size:"7 B"}]' >/dev/null

# A launch policy can deny orchestration before the first model call.
jq '.tools = ["init_cell", "check", "publish"]' "$work/run.json" >"$work/denied.json"
expect_failure run "$work/denied.json" "$work/intent" 4 2>"$work/denied.err"
grep -q 'requires permission for write_cell' "$work/denied.err"

# A conflicting scaffold leaves existing project files intact.
printf 'original\n' > "$work/seed/project/Main.lean"
git -C "$work/seed" add project/Main.lean
git -C "$work/seed" -c user.name=Fixture -c user.email=fixture@lode.invalid   -c commit.gpgsign=false commit -qm 'Add conflicting worker'
git clone -q --bare "$work/seed" "$work/conflict.git"
jq --arg url "file://$work/conflict.git" '.source.url = $url' "$work/directory.json" >"$work/conflict.json"
expect_failure run "$work/conflict.json" "$work/directory-intent" 4 2>"$work/conflict.err"
grep -q 'init_cell: Main.lean already exists' "$work/conflict.err"
conflict="$(sed -n 's/^\[lode\] checkout //p' "$work/conflict.err")/project"
[[ ! -e "$conflict/lakefile.toml" && "$(cat "$conflict/Main.lean")" == original ]]
printf 'PASS: isolated Cell roles, review retry, publication gate, pure and directory workers, policy and conflicts\n'
