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
  {matches:true, reason:"Matches the requested addition.",
   examples:[{params:[19,23],expected:42},{params:[0,0],expected:0}]} as $approval |
  [$spec, {fixtureTruncated:true}, {body:$body}, {body:$wire}, {matches:false,reason:"REVIEW_SENTINEL"},
   $spec, {body:$body}, {body:$wire}, ($approval | .examples[1].expected = 999),
   $spec, {body:$body}, {body:$wire}, $approval]' > "$work/cell-replies.json"
jq -n --arg url "file://$work/remote.git" '
  {source: {$url, branch:"main",path:"project"}, agent:"cell", tools:["init_cell","write_cell","check","publish"]}' >"$work/run.json"

fixture_port="$(test_port)"
upstream="http://127.0.0.1:$fixture_port"
"$test_fixture" settings "$fixture_port" "$work" >"$work/fixture.err" 2>&1 &
fixture_pid=$!
wait_health "$upstream" "$fixture_pid" "$work/fixture.err"
run() {
  without_lode_env env LODE_WORKDIR="$work/state" LODE_MODEL_API=responses LODE_MODEL_NAME=cell-fixture \
    LODE_MODEL_BASE_URL="$upstream/cell/v1" LODE_MODEL_API_KEY=cell-fixture-key LODE_MODEL_MAX_TOKENS=32768 \
    LODE_PACKAGE_CACHE="$work/cache" LODE_LINEN_REV="$revision" LODE_CHECK_TIMEOUT=90 \
    LODE_MAX_STEPS="${3:-8}" "$built_lode" run --config "$1" < "$2"
}
run "$work/run.json" "$work/intent" 9 2>"$work/rejected.err" && fail 'validation failure succeeded'
grep -q 'cell_phase_retry: cell_implementation reached 8192 output tokens. Retrying with 16384.' "$work/rejected.err"
grep -q 'cell_review_rejected' "$work/rejected.err"
grep -q 'cell_validation_rejected: Example 2: expected 999, got 0' "$work/rejected.err"
grep -q 'out_of_fuel' "$work/rejected.err"
[[ "$(git -C "$work/remote.git" rev-list --count main)" == 1 ]]
rejected="$(sed -n 's/^\[lode\] checkout //p' "$work/rejected.err")/project"
[[ ! -e "$rejected/Cell/Contract.lean" ]]
mv "$work/cell-requests.jsonl" "$work/rejected-requests.jsonl"
run "$work/run.json" "$work/intent" 13 2>"$work/sum.err"
grep -q 'cell_validation_passed: 2 executable example(s) matched' "$work/sum.err"
checkout="$(sed -n 's/^\[lode\] checkout //p' "$work/sum.err")"
contract="$checkout/project/Cell/Contract.lean"
worker="$checkout/project/.lake/build/bin/cell-worker"
[[ "$(git -C "$work/remote.git" rev-list --count main)" == 2 ]]
[[ "$(git -C "$work/remote.git" show main:project/.gitignore)" == $'notes/\n.lake/' ]]
git -C "$work/remote.git" show main:project/lake-manifest.json |
  jq -e --arg revision "$revision" '.packages | length == 1 and .[0].rev == $revision' >/dev/null
jq -es --rawfile intent "$work/intent" --rawfile contract "$contract" '
  length == 13 and
  all(.[]; .store == false and (has("tools") | not) and
    (tostring | (contains("REVIEW_SENTINEL") or contains("REPOSITORY_INSTRUCTIONS_SENTINEL") or
      contains("TRUNCATED_SENTINEL")) | not)) and
  .[0] == .[5] and .[5] == .[9] and .[1] == .[6] and .[6] == .[10] and
  .[3] == .[7] and .[7] == .[11] and
  (.[1].max_output_tokens == 8192 and .[2] == (.[1] | .max_output_tokens = 16384)) and
  .[0].input == [{role:"user",content:$intent}] and
  (.[0].instructions | contains("structure Specification")) and
  all(.[1],.[2],.[3]; .input == [{role:"user",content:$contract}] and
    (tostring | contains("INTENT_SENTINEL") | not)) and
  all(.[4],.[8],.[12]; .input | length == 2 and .[0].content == $intent and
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

# Repeated invalid contracts stop with the useful failure, even with fuel left.
jq --slurpfile replies "$work/cell-replies.json" '
  ($replies[0][0] + {definitions:"abbrev Wrapped := Lean.Json", input:"Wrapped",
    ensures:"fun _ _ => True"} | tojson) as $invalid |
  .model = {api:"scripted", script:[{text:$invalid},{text:$invalid}]}' "$work/run.json" >"$work/wire-type.json"
expect_failure run "$work/wire-type.json" "$work/intent" 3 2>"$work/wire-type.err"
grep -q 'uses transport declaration Lean.Json' "$work/wire-type.err"
grep -q 'cell_specification repair repeated a rejected draft' "$work/wire-type.err"

# Repair the contract, implementation, and adapter before executing binary heap sort.
mv "$work/cell-requests.jsonl" "$work/sum-requests.jsonl"
git clone -q --bare "$work/seed" "$work/heap.git"
jq --arg url "file://$work/heap.git" '.source.url = $url' "$work/run.json" >"$work/heap.json"
printf '%s\n' 'Heap sort a list of sortable objects. HEAP_INTENT_SENTINEL' >"$work/heap-intent"
cat >"$work/heap-wire" <<'LEAN'
pure <| Codecs.withArguments contractRef codecRef
  ((ArgumentCodec.one (List SortableObject)).refine fun _ => .ok ⟨True.intro⟩)
  (fun _ result => toJson result.val)
  fun input json => do
    let sorted ← fromJson? (α := List SortableObject) json
    if correct : sorted = heapSortByKey input.val then return ⟨sorted, correct⟩
    else throw "incorrect heap-sort result"
LEAN
jq -n --rawfile definitions "$test_root/test/fixtures/HeapSortContract.lean" --rawfile wire "$work/heap-wire" '
  {input:"List Lean.Json", output:"fun _ => List Lean.Json", effects:"pure",
   requires:"fun _ => True", ensures:"fun _ _ => True"} as $transport |
  {key:7,payload:"seven"} as $seven | {key:0,payload:"zero"} as $zero | {key:-4,payload:"minus four"} as $minus |
  {body:"fun input => pure ⟨heapSortByKey input.val, rfl⟩"} as $core |
  [$transport,
   ($transport + {definitions:"structure GenericInput where\n  Element : Type\n  items : List Element",
     input:"GenericInput", output:"fun input => List input.Element"}),
   ($transport + {definitions:$definitions, input:"List SortableObject", output:"fun _ => List SortableObject",
     ensures:"fun input result => result = heapSortByKey input"}),
   ($core + {definitions:"private theorem rejectedCore : (if True then (1 : Nat) else 0) = 1 := if_pos True.intro"}),
   $core,
   {body:"pure <| ArgumentCodec.one fromJson?"},
   {definitions:"deriving instance ToJson, FromJson for SortableObject",body:$wire},
   {matches:true,reason:"Heap sort by integer key preserves payloads.",examples:[
      {params:[[$seven,$zero,$seven,$minus]],expected:[$minus,$zero,$seven,$seven]},
      {params:[[]],expected:[]}]}]' >"$work/cell-replies.json"
run "$work/heap.json" "$work/heap-intent" 8 2>"$work/heap.err"
grep -q '^\[lode\] cell_implementation_repair$' "$work/heap.err"
grep -q '^\[lode\] cell_adapter_repair$' "$work/heap.err"
grep -q 'cell_validation_passed: 2 executable example(s) matched' "$work/heap.err"
heap_checkout="$(sed -n 's/^\[lode\] checkout //p' "$work/heap.err")"
heap_contract="$heap_checkout/project/Cell/Contract.lean"
jq -es --rawfile intent "$work/heap-intent" --rawfile contract "$heap_contract" '
  length == 8 and
  all(.[]; .store == false and (has("tools") | not)) and
  .[0].input == [{role:"user",content:$intent}] and
  (.[1].input | length == 2 and (.[0].content | contains("List Lean.Json")) and
    (.[1].content | contains("uses transport declaration Lean.Json"))) and
  (.[2].input | length == 2 and (.[0].content | contains("structure GenericInput")) and
    (.[1].content | contains("Type mismatch") and contains("Type 1"))) and
  all(.[1],.[2],.[3],.[4],.[5],.[6]; tostring | contains("HEAP_INTENT_SENTINEL") | not) and
  all(.[3],.[5]; .input == [{role:"user",content:$contract}]) and
  (.[4].input | length == 3 and .[0].content == $contract and
    (.[1].content | contains("rejectedCore")) and
    (.[2].content | contains("if_pos") and contains("ite_eq_left"))) and
  (.[6].input | length == 3 and .[0].content == $contract and
    (.[1].content | contains("ArgumentCodec.one fromJson?")) and
    (.[2].content | contains("Application type mismatch"))) and
  (.[6] | tostring | contains("rejectedCore") | not) and
  (.[7].input[0].content == $intent)' "$work/cell-requests.jsonl" >/dev/null
[[ "$(git -C "$work/heap.git" rev-list --count main)" == 2 ]]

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
    {matches:true,reason:"Immediate regular files use human-readable sizes.",examples:[
      {params:[],files:[{name:"small file.txt",sizeBytes:7}],expected:[{name:"small file.txt",size:"7 B"}]},
      {params:[],files:[{name:"large.bin",sizeBytes:1536}],expected:[{name:"large.bin",size:"1.5 KiB"}]}]}]
    | map({text:tojson}))}' "$work/run.json" > "$work/directory.json"
printf '%s\n' 'List regular files in the current directory with human-readable sizes.' > "$work/directory-intent"
run "$work/directory.json" "$work/directory-intent" 4 2>"$work/directory.err"
grep -q 'cell_validation_passed: 2 executable example(s) matched' "$work/directory.err"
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
printf 'PASS: isolated Cell roles, output-limit retry, independent module repairs, executable validation, publication gate, pure and directory workers, policy and conflicts\n'
