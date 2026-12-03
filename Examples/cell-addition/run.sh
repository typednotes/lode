#!/usr/bin/env bash
# Publish an addition cell with Lode, then build and call it from a fresh clone.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
binary="$root/.lake/build/bin/lode"
linen="$root/.lake/packages/linen"
output=
usage() {
  cat <<HELP
Usage: bash Examples/cell-addition/run.sh [--output NEW_DIR]

Run the scripted addition-cell walkthrough. No network service or model key is
needed once Lode has been built. Temporary results are removed on exit.

  --output NEW_DIR  Keep the entire workspace, including Git and build outputs
  -h, --help        Show this help

Lode:  $binary
Linen: $linen
Example: bash Examples/cell-addition/run.sh --output output/cell-addition
HELP
}
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --output) [[ $# == 2 && -n "$2" ]] || { usage >&2; exit 2; }; output=$2 ;;
  '') [[ $# == 0 ]] || { usage >&2; exit 2; } ;;
  *) usage >&2; exit 2 ;;
esac
[[ -x "$binary" && -d "$linen" ]] || {
  printf 'Build Lode and its dependencies first: lake build lode\n' >&2
  exit 1
}
for tool in git lake jq shasum; do
  command -v "$tool" >/dev/null || { printf 'Missing required command: %s\n' "$tool" >&2; exit 1; }
done
if [[ -n "$output" ]]; then
  mkdir -- "$output"
  work="$(cd "$output" && pwd -P)"
else
  work="$(mktemp -d "${TMPDIR:-/tmp}/lode-addition.XXXXXX")"
  work="$(cd "$work" && pwd -P)"
  trap 'rm -rf -- "$work"' EXIT
fi

# 1. Seed a local Lean project with the intent and constraints. The bare clone
# is Lode's publication target; no network Git remote is involved.
seed="$work/seed"
remote="$work/project.git"
project="$work/project"
mkdir -p "$seed" "$work/changes/Cell"
cp "$root/lean-toolchain" "$seed/"
printf '.lake/\n' >"$seed/.gitignore"
printf 'Generate an addition cell and a separate Lean program that uses it.\n' >"$seed/intent.txt"
printf 'Both inputs and the result are natural numbers. The effect row is empty.\n' >"$seed/constraints.txt"
{
  cat <<'TOML'
name = "addition-example"
defaultTargets = ["cell-addition"]

[[require]]
name = "linen"
TOML
  printf 'path = %s\n' "$(jq -n --arg path "$linen" '$path')"
  cat <<'TOML'

[[lean_lib]]
name = "Cell"
roots = ["Cell.Contract", "Cell.Addition"]

[[lean_exe]]
name = "cell-addition"
root = "Main"
TOML
} >"$seed/lakefile.toml"
git -C "$seed" init -q -b main
git -C "$seed" add .
git -C "$seed" -c user.name=Example -c user.email=example@lode.invalid \
  -c commit.gpgsign=false commit -qm 'Seed addition project'
git clone -q --bare "$seed" "$remote"

# 2. Supply deterministic model replies. The implementation and consumer are
# fed to Lode as write calls, not copied directly into the tracked project.
cat >"$work/changes/Cell/Contract.lean" <<'LEAN'
import Linen.Control.Monad.Effect

namespace Cell
open Control.Monad.Effect

/-- Two natural-number inputs, one result and no effects. -/
abbrev Addition := Nat → Nat → Eff [] Nat

end Cell
LEAN
cat >"$work/changes/Cell/Addition.lean" <<'LEAN'
import Cell.Contract

namespace Cell
open Control.Monad.Effect

/-- Add two natural numbers without requesting effects. -/
def add : Addition := fun left right => pure (left + right)

theorem add_correct (left right : Nat) : (add left right).run = left + right := rfl

end Cell
LEAN
cat >"$work/changes/Main.lean" <<'LEAN'
import Cell.Addition

open Control.Monad.Effect

/-- Print the sum computed by the imported cell. -/
def main : List String → IO UInt32
  | [left, right] => do
    if let (some left, some right) := (left.toNat?, right.toNat?) then
      IO.println (Cell.add left right).run
      return 0
    IO.eprintln "Both inputs must be natural numbers."
    return 2
  | _ => do
    IO.eprintln "Usage: cell-addition LEFT RIGHT"
    return 2
LEAN
jq -n --arg url "file://$remote" \
  --rawfile contract "$work/changes/Cell/Contract.lean" \
  --rawfile addition "$work/changes/Cell/Addition.lean" \
  --rawfile program "$work/changes/Main.lean" '
  def write($path; $content): {name: "write", arguments: {$path, $content}};
  {
    source: {url: $url, branch: "main"},
    tools: ["write", "check", "publish"],
    model: {api: "scripted", script: [
      {calls: [write("Cell/Contract.lean"; $contract),
               write("Cell/Addition.lean"; $addition),
               write("Main.lean"; $program), {name: "check", arguments: {}}]},
      {calls: [{name: "publish", arguments: {message: "Implement and use addition"}}]},
      {text: "Published the addition cell and its consumer."}
    ]}
  }' >"$work/session.json"

# 3. Run Lode and check every tool result, not just its closing message.
lode() (
  local name
  for name in "${!LODE_@}"; do unset "$name"; done
  LODE_WORKDIR="$work/state" "$binary" "$@"
)
cat "$seed/intent.txt" "$seed/constraints.txt" | lode run --config "$work/session.json"
jq -es '
  [.[] | select(.type == "tool_results") | .results[]] |
  map(.name) == ["write", "write", "write", "check", "publish"] and
  all(.[]; .isError == false)
' "$work"/state/sessions/*/log.jsonl >/dev/null

# 4. Clone the published project independently and compile the proof, static
# cell library and consumer from what actually landed on the branch.
git clone -q --branch main "$remote" "$project"
(cd "$project" && lake build --wfail Cell:static cell-addition)

# 5. Record the identity and verify that the manifest matches the actual bytes.
digest() { shasum -a 256 "$1" | awk '{print $1}'; }
artifacts=("$project"/.lake/build/lib/lib*_Cell.a)
[[ ${#artifacts[@]} == 1 && -f "${artifacts[0]}" ]] || {
  printf 'Could not locate the built Cell archive in %s\n' "$project/.lake/build/lib" >&2
  exit 1
}
artifact="${artifacts[0]}"
jq -n --arg intent "$(digest "$project/intent.txt")" \
  --arg constraints "$(digest "$project/constraints.txt")" \
  --arg contract "$(digest "$project/Cell/Contract.lean")" \
  --arg repository "file://$remote" --arg commit "$(git -C "$project" rev-parse HEAD)" \
  --arg toolchain "$(cat "$project/lean-toolchain")" \
  --arg target "$(uname -m)-$(uname -s | tr '[:upper:]' '[:lower:]')" '{
    intentSha256: $intent, constraintsSha256: $constraints, contractSha256: $contract,
    source: {$repository, $commit, module: "Cell.Addition", declaration: "Cell.add"},
    leanToolchain: $toolchain, target: $target, runtimeAbi: "lean-static-library-example-v1"
  }' >"$work/identity.json"
lode cell manifest "$work/identity.json" "$artifact" >"$work/manifest.json"
lode cell verify "$work/manifest.json" "$artifact"

# 6. Run the independent consumer. The theorem covers all inputs; these runs
# additionally check the executable's argument parsing and output path.
for example in '2 3 5' '0 8 8' '123456789 987654321 1111111110'; do
  read -r left right expected <<<"$example"
  actual="$("$project/.lake/build/bin/cell-addition" "$left" "$right")"
  [[ "$actual" == "$expected" ]] || { printf 'Expected %s, got %s\n' "$expected" "$actual" >&2; exit 1; }
  printf '%s + %s = %s\n' "$left" "$right" "$actual"
done
if [[ -n "$output" ]]; then printf 'Results: %s\n' "$work"; fi
