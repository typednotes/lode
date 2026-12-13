#!/usr/bin/env bash
# Author and run a random scheduled Cell through the standard standalone worker.
set -euo pipefail
source "$(dirname "$0")/common.sh"
linen="${LODE_TEST_LINEN:-$test_root/.lake/packages/linen}"
[[ -f "$linen/Linen/Control/Monad/Effect/Random.lean" ]] ||
  fail 'the scheduled Cell test requires Linen with standalone randomness'
linen="$(cd "$linen" && pwd -P)"
revision="$(git -C "$linen" rev-parse HEAD)"
work="$(mktemp -d "${TMPDIR:-/tmp}/lode-scheduled.XXXXXX")"
work="$(cd "$work" && pwd -P)"
follower=''
cleanup() {
  if [[ -n "$follower" ]]; then
    kill "$follower" 2>/dev/null || true
    wait "$follower" 2>/dev/null || true
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT
mkdir -p "$work/seed" "$work/cache/linen"
printf '.lake/\n' >"$work/seed/.gitignore"
seed_remote "$work/seed" "$work/repo.git"
ln -s "$linen" "$work/cache/linen/$revision"

cat >"$work/definitions" <<'LEAN'
open Control.Observable
abbrev Request := Nat × Cursor PeriodicState
abbrev Answer := Step String PeriodicState
def plan (input : Request) : Step Nat PeriodicState :=
  periodicTurn 1000 input.1 input.2
abbrev Valid (input : Request) (answer : Answer) : Prop :=
  let turn := plan input
  answer.state = turn.state ∧ answer.nextCallAt = turn.nextCallAt ∧
    (answer.values = turn.values.map (fun _ => "iris") ∨
      answer.values = turn.values.map (fun _ => "cedar"))
LEAN
cat >"$work/core" <<'LEAN'
fun input => do
  let turn := plan input.val
  if h : turn.values = [] then
    return ⟨⟨[], turn.state, turn.nextCallAt⟩, rfl, rfl, .inl (by rw [h]; rfl)⟩
  let index ← Random.index 1
  if index.val = 0 then
    return ⟨⟨turn.values.map (fun _ => "iris"), turn.state, turn.nextCallAt⟩, rfl, rfl, .inl rfl⟩
  else
    return ⟨⟨turn.values.map (fun _ => "cedar"), turn.state, turn.nextCallAt⟩, rfl, rfl, .inr rfl⟩
LEAN
cat >"$work/wire" <<'LEAN'
pure <| Codecs.withArguments contractRef codecRef
  ((ArgumentCodec.pair (ArgumentCodec.one Nat)
      (ArgumentCodec.one (Control.Observable.Cursor Control.Observable.PeriodicState))).refine
    fun _ => .ok ⟨True.intro⟩)
  (fun _ output => toJson output.val)
  (fun input json => do
    let step : Answer ← fromJson? json
    if h : Valid input.val step then return ⟨step, h⟩
    else throw "invalid scheduled turn")
LEAN
jq -n --arg url "file://$work/repo.git" --rawfile definitions "$work/definitions" \
  --rawfile core "$work/core" --rawfile wire "$work/wire" '
  def turn($words; $tick; $wake):
    {values:$words,state:{origin:0,tick:$tick},nextCallAt:$wake};
  {source:{url:$url,branch:"main"},agent:"cell",model:{api:"scripted",script:([
    {scheduled:true,$definitions,input:"Request",output:"fun _ => Answer",effects:"random",
     requires:"fun _ => True",ensures:"Valid"},
    {body:$core},
    {body:$wire},
    {matches:true,reason:"Samples one word from the declared vocabulary at each due turn.",examples:[
      {params:[0,"start"],expected:turn([];0;1000)},
      {params:[1000,{resume:{state:{origin:0,tick:0}}}],
       expectedOneOf:[turn(["iris"];1;2000),turn(["cedar"];1;2000)]},
      {params:[4350,{resume:{state:{origin:0,tick:1}}}],
       expectedOneOf:[turn(["iris"];4;5000),turn(["cedar"];4;5000)]}]}]
    | map({text:tojson}))}}' >"$work/config.json"
if ! without_lode_env env LODE_WORKDIR="$work/state" LODE_LINEN_REV="$revision" \
  LODE_PACKAGE_CACHE="$work/cache" LODE_MAX_STEPS=4 "$built_lode" run --config "$work/config.json" \
  <<< 'Emit a random choice of iris or cedar once per second and keep going until stopped.' 2>"$work/log"; then
  cat "$work/log" >&2
  fail 'random scheduled Cell did not publish'
fi
grep -q 'cell_validation_passed: 3 executable example(s) matched' "$work/log"
git -C "$work/repo.git" show main:Cell/Contract.lean | grep -q '^import Linen.Control.Monad.Effect.Random$'
printf 'PASS: Lode authored, compiled, independently checked and published a random scheduled Cell\n'

cli="$linen/.lake/build/bin/linen"
if [[ -x "$cli" ]]; then
  workers=("$work"/state/sessions/*/checkout/.lake/build/bin/cell-worker)
  mkfifo "$work/values"
  "$cli" cell follow-local "${workers[0]}" '[]' >"$work/values" &
  follower=$!
  exec 9<"$work/values"
  for _ in 1 2 3; do
    IFS= read -r -t 10 value <&9 || fail 'scheduled stream stopped before the third emission'
    [[ "$value" == '"iris"' || "$value" == '"cedar"' ]] || fail "unexpected word: $value"
  done
  exec 9<&-
  printf 'PASS: Linen followed the compiled worker across three live ticks\n'
fi
