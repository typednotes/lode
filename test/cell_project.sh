#!/usr/bin/env bash
# S11: Exercise the scaffold, build, publication, and worker protocol offline.
set -euo pipefail
source "$(dirname "$0")/common.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/lode-cell-project.XXXXXX")"
work="$(cd "$work" && pwd -P)"
trap 'rm -rf -- "$work"' EXIT

linen="$test_root/.lake/packages/linen"
revision="$(git -C "$linen" rev-parse HEAD)"
mkdir -p "$work/cache/linen" "$work/seed/project"
ln -s "$linen" "$work/cache/linen/$revision"
printf 'notes/\n' >"$work/seed/project/.gitignore"
seed_remote "$work/seed" "$work/remote.git"
url="file://$work/remote.git"
printf 'Compute the sum of two input numbers.\n' > "$work/intent"
cat >"$work/contract" <<'LEAN'
import Linen.System.Cell

namespace Cell
open Lean System.Cell

/-- The worker returns the sum of its inputs without effects. -/
abbrev spec : Contract where
  shape := ⟨Nat × Nat, fun _ => Nat, []⟩
  Ensures input result := result = input.1 + input.2

abbrev signature := spec.signature

/-- Ordered JSON arguments are adapted to the typed pair. -/
def codecs : IO (Codecs signature) := do
  let digest ← Digest.ofBytes "cell scaffold test".toUTF8
  let arguments := ((ArgumentCodec.one Nat).pair (.one Nat)).refine fun _ => .ok ⟨True.intro⟩
  return Codecs.withArguments ⟨digest⟩ ⟨digest⟩ arguments (fun _ result => toJson result.val)
    fun input json => do
      let total ← fromJson? (α := Nat) json
      if correct : total = input.val.1 + input.val.2 then return ⟨total, correct⟩
      else throw "incorrect sum"

end Cell
LEAN
cat >"$work/implementation" <<'LEAN'
import Cell.Contract

namespace Cell
open Control.Monad.Effect

/-- Add both natural numbers. -/
def run : signature.Run := fun input => pure ⟨input.val.1 + input.val.2, rfl⟩

/-- Running the cell agrees with natural-number addition. -/
theorem run_spec (left right : Nat) : (run ⟨(left, right), True.intro⟩).run.val = left + right := rfl

end Cell
LEAN
jq -n --arg url "$url" --rawfile contract "$work/contract" --rawfile body "$work/implementation" '
  def call($name; $arguments): {$name, $arguments};
  {source: {$url, branch:"main",path:"project"}, tools:["init_cell","write_cell","check","publish"],
   model:{api:"scripted", script:[{calls:[call("init_cell"; {}),call("init_cell"; {}),
     call("write_cell"; {$contract,implementation:$body}),
     call("check"; {targets:["cell-worker"]}),
     call("publish"; {message:"Publish cell"})]}, {text:"Done."}]}}' >"$work/run.json"
run() {
  without_lode_env env LODE_WORKDIR="$work/state" \
    LODE_PACKAGE_CACHE="$work/cache" LODE_LINEN_REV="$revision" LODE_CHECK_TIMEOUT=90 \
    "$built_lode" run --config "$1" < "${2:-$work/intent}"
}
run "$work/run.json"
sessions=("$work"/state/sessions/*)
jq -es --rawfile intent "$work/intent" '
  any(.[]; .type == "user" and .text == $intent) and
  ([.[] | select(.type == "tool_results") | .results[]] |
    length == 5 and all(.[]; .isError == false))' "${sessions[0]}/log.jsonl" >/dev/null
[[ "$(git -C "$work/remote.git" show main:project/.gitignore)" == $'notes/\n.lake/' ]]
git -C "$work/remote.git" show main:project/lake-manifest.json |
  jq -e --arg revision "$revision" '.packages | length == 1 and .[0].rev == $revision' >/dev/null
worker="${sessions[0]}/checkout/project/.lake/build/bin/cell-worker"
printf '%s\n' '{"jsonrpc":"2.0","method":"call","id":1,"params":[9,4]}' \
  '{"jsonrpc":"2.0","method":"call","id":2,"params":[9]}' |
  "$worker" | jq -es 'length == 2 and .[0].result == 13 and .[1].error.code == -32602' >/dev/null

# A standalone directory Cell runs its metadata effects relative to the caller's directory.
git clone -q --bare "$work/seed" "$work/directory.git"
jq --arg url "file://$work/directory.git" \
  --rawfile contract "$test_root/test/fixtures/DirectoryContract.lean" \
  --rawfile implementation "$test_root/test/fixtures/DirectoryImplementation.lean" '
  .source.url = $url | .model.script[0].calls[2].arguments = {$contract, $implementation}' \
  "$work/run.json" > "$work/directory.json"
printf '%s\n' 'List regular files in the current directory with human-readable sizes.' > "$work/directory-intent"
run "$work/directory.json" "$work/directory-intent" 2>"$work/directory.err"
directory_checkout="$(sed -n 's/^\[lode\] checkout //p' "$work/directory.err")/project"
directory_worker="$directory_checkout/.lake/build/bin/cell-worker"
[[ -x "$directory_worker" ]] || { cat "$work/directory.err" >&2; exit 1; }
git -C "$work/directory.git" show main:project/Cell/Implementation.lean |
  cmp - "$test_root/test/fixtures/DirectoryImplementation.lean"
mkdir -p "$work/entries/subdir"
printf '1234567' > "$work/entries/small file.txt"
head -c 1536 /dev/zero > "$work/entries/large.bin"
ln -s large.bin "$work/entries/link"
(cd "$work/entries" && printf '%s\n' '{"jsonrpc":"2.0","method":"call","id":1,"params":[]}' | "$directory_worker") |
  jq -e '(.result | sort_by(.name)) == [{name:"large.bin", size:"1.5 KiB"}, {name:"small file.txt", size:"7 B"}]' >/dev/null

# A conflict in the last generated source file must leave the project untouched.
jq '.tools = ["init_cell","write"] |
  .model.script = [{calls:[{name:"write",arguments:{path:"Main.lean",content:"original"}},
  {name:"init_cell",arguments:{}}]}, {text:"Conflict detected."}]' "$work/run.json" |
  jq --arg url "file://$work/conflict.git" '.source.url = $url' >"$work/conflict.json"
git clone -q --bare "$work/seed" "$work/conflict.git"
run "$work/conflict.json" 2>"$work/conflict.err"
grep -q 'init_cell: Main.lean already exists' "$work/conflict.err"
conflict="$(sed -n 's/^\[lode\] checkout //p' "$work/conflict.err")/project"
[[ ! -e "$conflict/lakefile.toml" && "$(cat "$conflict/Main.lean")" == original ]]
printf 'PASS: cell scaffold, build, publication, pure and directory worker calls, and conflict refusal\n'
