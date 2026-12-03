#!/usr/bin/env bash
# Export and verify every format from a published, subtree-scoped session (S10).
set -euo pipefail
source "$(dirname "$0")/common.sh"
work="$(mktemp -d /tmp/lode-out.XXXXXX)"
work="$(cd "$work" && pwd -P)"
export GNUPGHOME="$work/gnupg"
trap 'gpgconf --kill gpg-agent >/dev/null 2>&1 || true; rm -rf -- "$work"' EXIT

seed="$work/seed"
remote="$work/remote.git"
url="file://$remote"
fixture="$test_root/test/fixtures/AdditionWorker.lean"
mkdir -p "$seed/project"
printf 'not in the project archive\n' >"$seed/outside.txt"
cp "$test_root/lean-toolchain" "$seed/project/"
printf '.lake/\n' >"$seed/project/.gitignore"
cat >"$seed/project/lakefile.toml" <<'TOML'
name = "fixture"
defaultTargets = ["add"]
[[lean_exe]]
name = "add"
root = "Main"
TOML
seed_remote "$seed" "$remote"
jq -n --arg url "$url" --rawfile content "$fixture" '{
  source: {$url, branch: "main", path: "project"},
  tools: ["write", "publish"],
  model: {api: "scripted", script: [
    {calls: [{name:"write", arguments: {path:"Main.lean", $content}}]},
    {calls: [{name:"publish", arguments: {message:"Publish the addition worker"}}]},
    {text:"Published."}
  ]}
}' >"$work/request.json"

lode() { without_lode_env env LODE_WORKDIR="$work/state" "$built_lode" "$@"; }
printf 'Publish a program that adds two numbers.\n' | lode run --config "$work/request.json"
sessions=("$work"/state/sessions/*)
session="${sessions[0]##*/}"
export_session() { lode output "$session" "$@"; }
commit="$(git -C "$remote" rev-parse main)"

export_session --format git | jq -e --arg repository "$url" --arg commit "$commit" \
  '. == {format:"git", $repository, branch:"main", $commit, project:"project", path:null, manifestPin:null}' >/dev/null
archive="$(export_session --format source-package | jq -er .path)"
tar -xOzf "$archive" Main.lean | cmp "$fixture" -
[[ "$(tar -tzf "$archive" | LC_ALL=C sort)" == "$(printf '%s\n' .gitignore Main.lean lakefile.toml lean-toolchain)" ]]
expect_failure export_session --format source-package

worker="$(export_session --format executable --target add | jq -er .path)"
[[ "$("$worker" 2 3)" == 5 && "$("$worker" 0 8)" == 8 ]]
expect_failure export_session 2>"$work/default.err"
grep -q 'cell output requires --package' "$work/default.err"
expect_failure export_session --format executable --target ../bin --output "$work/invalid-target"
expect_failure export_session --format executable --target unknown --output "$work/missing-target"

fingerprint="$(make_signing_key)"
gpg --batch --export "$fingerprint" >"$work/public.gpg"
hash_text() { printf '%s' "$1" | sha256; }
toolchain="$(cat "$test_root/lean-toolchain")"
jq -n --arg repository "$url" --arg commit "$commit" \
  --arg intent "$(hash_text 'add two numbers')" --arg constraints "$(hash_text 'no effects in the addition')" \
  --arg contract "$(hash_text 'Nat × Nat → Nat')" --arg source "$(sha256 "$fixture")" \
  --arg dependencies "$(hash_text "$toolchain")" --arg link "$(hash_text 'lake add:exe')" \
  --arg leanToolchain "$toolchain" --arg target "$(uname -m)-$(uname -s | tr '[:upper:]' '[:lower:]')" \
  --arg codec "$(hash_text 'two JSON naturals in, one natural out')" '{
    revision: {intentSha256:$intent, constraintsSha256:$constraints, contractSha256:$contract,
               source: {$repository, $commit, project:"project", module:"Main", declaration:"add"}},
    inputs: {sourceSha256:$source, wrapperSha256:$source, dependenciesSha256:$dependencies, linkSha256:$link},
    runtime: {$leanToolchain, $target, runtimeAbi:"addition-test-v1",
              auditVersion:"addition-fixture-v1", codecSha256:$codec}
  }' >"$work/build.json"
export_session --target add --build-record "$work/build.json" --key "$fingerprint" >"$work/compiled.json"
compiled="$(jq -er 'select(.format == "cell").path' "$work/compiled.json")"
[[ "$(basename "$(dirname "$compiled")")" == cell ]]
[[ "$(sha256 "$compiled/manifest.json")" == "$(jq -er .manifestPin "$work/compiled.json")" ]]
jq '.revision.source.commit = ("f"*40)' "$work/build.json" >"$work/other-build.json"
expect_failure export_session --target add --build-record "$work/other-build.json" \
  --key "$fingerprint" --output "$work/wrong" 2>"$work/wrong.err"
grep -q 'does not match' "$work/wrong.err"
[[ ! -e "$work/wrong" ]]

package="$work/package"
pin="$(lode cell package "$work/build.json" "$worker" "$package" --key "$fingerprint" | jq -er .pin)"
jq --arg pin "$pin" '{ $pin, runtime, keyring: "public.gpg" }' "$work/build.json" >"$work/admission.json"
admit() { export_session --package "$package" --admission "$work/admission.json" "$@"; }
verified="$(admit --output "$work/verified" | jq -er --arg pin "$pin" 'select(.manifestPin == $pin).path')"
jq -e '.version == 2' "$verified/manifest.json" >/dev/null
cp "$verified/worker" "$work/native-worker"
chmod 700 "$work/native-worker"
printf '%s\n' '{"jsonrpc":"2.0","method":"call","id":7,"params":[9,4]}' |
  "$work/native-worker" | jq -e '.result == 13' >/dev/null
printf 'changed' >"$package/worker"
expect_failure admit --output "$work/bad"
[[ ! -e "$work/bad" ]]

printf '%s\n' '-- unpublished' >"${sessions[0]}/checkout/project/unpublished.lean"
expect_failure export_session --format git 2>"$work/pending.err"
grep -q 'publish pending changes' "$work/pending.err"
printf 'PASS: Git, scoped archive, executable, signed cell and refusal cases\n'
