#!/usr/bin/env bash
# A caller-owned signature bypasses formalization and survives publication.
set -euo pipefail
source "$(dirname "$0")/common.sh"
temp_root="${TMPDIR:-/tmp}"
work="$(mktemp -d "${temp_root%/}/lode-signature.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
linen="${LODE_TEST_LINEN:-$test_root/.lake/packages/linen}"
revision="$(git -C "$linen" rev-parse HEAD)"
mkdir -p "$work/seed/project" "$work/cache/linen"
printf '.lake/\n' > "$work/seed/project/.gitignore"
seed_remote "$work/seed" "$work/repo.git"
ln -s "$linen" "$work/cache/linen/$revision"
cat > "$work/signature.lean" <<'LEAN'
import Linen.System.Cell

abbrev Cell.signature : System.Cell.Signature where
  Input := Nat
  Output := fun _ => String
  effects := []
LEAN
jq -n --arg url "file://$work/repo.git" '
  {source:{url:$url,branch:"main",path:"project"}, agent:"cell-lean",
   model:{api:"scripted",script:([
    {body:"fun x => pure ⟨toString x.val, True.intro⟩"},
    {body:"pure <| Codecs.withArguments contractRef codecRef ((ArgumentCodec.one Nat).refine fun _ => .ok ⟨True.intro⟩) (fun _ x => toJson x.val) (fun _ j => return ⟨← fromJson? j, True.intro⟩)"},
    {matches:true,reason:"The adapter exposes strings.",examples:[{params:[0],expected:"0"},{params:[42],expected:"42"}]}]
    | map({text:tojson}))}}' > "$work/config.json"
if ! without_lode_env env LODE_WORKDIR="$work/state" LODE_LINEN_REV="$revision" \
  LODE_PACKAGE_CACHE="$work/cache" LODE_MAX_STEPS=3 "$built_lode" run --config "$work/config.json" \
  < "$work/signature.lean" 2> "$work/log"; then
  cat "$work/log" >&2
  exit 1
fi
grep -q '^\[lode\] cell_contract_check$' "$work/log"
grep -q '^\[lode\] cell_published:' "$work/log"
expect_failure grep -q '^\[lode\] cell_specification' "$work/log"
lines=$(wc -l < "$work/signature.lean" | tr -d '[:space:]')
git -C "$work/repo.git" show main:project/Cell/Contract.lean | head -n "$lines" | cmp - "$work/signature.lean"
printf 'PASS: caller-owned bare Lean signature generated an executable adapter in three calls\n'
