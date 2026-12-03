#!/usr/bin/env bash
# Real Lean language server plus controlled pipe, authority and projection cases.
set -euo pipefail
source "$(dirname "$0")/common.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/lode-lsp.XXXXXX")"
work="$(cd "$work" && pwd -P)"
trap 'rm -rf -- "$work"' EXIT

checkout="$work/checkout"
project="$checkout/lean"
mkdir -p "$project"/{.git,.lake,dir.lean} "$work/"{bin,checkout-evil}
cp "$test_root/lean-toolchain" "$project/"
printf 'name = "lspfixture"\n[[lean_lib]]\nname = "Demo"\n' >"$project/lakefile.toml"
cat >"$project/Demo.lean" <<'LEAN'
/-- Increment a natural number. -/
def lspTarget (n : Nat) : Nat := n + 1
def lspUse := lspTarget 4
theorem lspGoal : True := by
  trivial
def emojiUse := ("😀", lspTarget 1)
LEAN
printf 'def bad : Nat := "not a Nat"\n' >"$project/Bad.lean"
printf 'def outsideSecret := 42\n' >"$work/Outside.lean"
printf 'def siblingSecret := 43\n' >"$work/checkout-evil/Secret.lean"
printf '\377' >"$project/invalid.lean"
head -c 1048577 /dev/zero | tr '\000' ' ' >"$project/oversize.lean"
{ printf '/-'; head -c 400000 /dev/zero | tr '\000' x; printf '%s\n' '-/'; } >"$project/Large.lean"
mkfifo "$project/pipe.lean"
cp "$project/Demo.lean" "$project/spaces résumé.lean"
cp "$project/Demo.lean" "$project/.git/Hidden.lean"
cp "$project/Demo.lean" "$project/.lake/Hidden.lean"
ln -s "$work/Outside.lean" "$project/escape.lean"
ln -s "$project/Demo.lean" "$project/inside.lean"
ln -s "$project/.lake/Hidden.lean" "$project/bookkeeping.lean"

export LSP_MARKER="$work/started" LSP_REAL_LAKE="$(command -v lake)" \
  LSP_FIXTURE="$test_fixture"
export LSP_OUTSIDE_URI="file://$work/Outside.lean" LSP_SYMLINK_URI="file://$project/escape.lean" \
  LSP_SIBLING_URI="file://$work/checkout-evil/Secret.lean"
export LODE_TOKEN=forbidden LODE_MODEL_API_KEY=forbidden LODE_LUN_TOKEN=forbidden LODE_LIAISON_URL=forbidden
cat >"$work/bin/lake" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$$" >"$LSP_MARKER"
[[ $# == 1 && "$1" == serve ]] || { touch "$LSP_MARKER.bad"; exit 1; }
[[ -z "${LODE_TOKEN+x}${LODE_MODEL_API_KEY+x}${LODE_LUN_TOKEN+x}${LODE_LIAISON_URL+x}" ]] ||
  { touch "$LSP_MARKER.bad"; exit 1; }
if [[ "$LSP_TEST_MODE" == real ]]; then exec "$LSP_REAL_LAKE" "$@"; fi
sleep 60 &
printf '%s\n' "$!" >>"$LSP_MARKER"
exec "$LSP_FIXTURE" lsp-fixture
SH
chmod 700 "$work/bin/lake"
export PATH="$work/bin:$PATH"
count=0
call() {
  local operation=$1 path=$2 line=$3 character=$4 mode=$5 extra=$6 args=$7
  rm -f -- "$LSP_MARKER" "$LSP_MARKER.bad"
  jq -nc --arg root "$checkout" --arg operation "$operation" --arg path "$path" \
    --argjson line "$line" --argjson character "$character" --argjson extra "$extra" --argjson args "$args" '{
      $root, project:["lean"], timeoutMs:30000, policy:["lsp"], agent:["lsp"],
      arguments:({$operation,$path} + (if $operation == "diagnostics" then {} else {$line,$character} end) + $args)
    } + $extra' | LSP_TEST_MODE="$mode" "$test_fixture" lsp-dispatch >"$work/reply.json"
  [[ ! -e "$LSP_MARKER.bad" ]] || fail 'wrong Lake arguments or leaked environment'
  if [[ -f "$LSP_MARKER" ]]; then
    while IFS= read -r pid; do
      for _ in $(seq 100); do
        # A zombie holds no pipes; an adopted descendant may not yet be reaped.
        status="$(ps -p "$pid" -o stat= 2>/dev/null || true)"
        [[ -z "$status" || "$status" == Z* ]] && break
        sleep .02
      done
      [[ -z "$status" || "$status" == Z* ]] || fail "leaked Lake process $pid"
    done <"$LSP_MARKER"
  fi
  count=$((count + 1))
}
ok() {
  call "$1" "${2:-Demo.lean}" "${3:-2}" "${4:-16}" "${5:-real}" '{}' '{}'
  [[ -s "$LSP_MARKER" ]] || fail 'query bypassed Lake'
  jq -e 'select(.isError == false) | .content | fromjson | .result' "$work/reply.json" >"$work/result"
}
denied() {
  local mode=$1 operation=$2 path=$3 line=$4 character=$5 extra=$6 args=$7
  call "$operation" "$path" "$line" "$character" "$mode" "$extra" "$args"
  jq -e '.isError and (.content | utf8bytelength <= 50000)' "$work/reply.json" >/dev/null
  if [[ "$mode" == real ]]; then [[ ! -e "$LSP_MARKER" ]] || fail 'forbidden query spawned Lake'; fi
}
check() { jq -e "$1" "$work/result" >/dev/null; }

ok diagnostics Bad.lean; check 'any(.[]; .severity == 1 and (.message | contains("Nat")))'
ok diagnostics; check '. == []'
ok hover; check '.text | contains("lspTarget") and contains("Nat")'
ok definition; check 'any(.locations[]; .path=="lean/Demo.lean" and .range.start.line==1)'
ok completion Demo.lean 2 18; check 'any(.items[]; .label=="lspTarget")'
ok goals Demo.lean 4 2; check 'any(.goals[]; contains("True"))'
ok hover Demo.lean 5 26; check '.text | contains("lspTarget")'
ok hover inside.lean; check '.text | contains("lspTarget")'
ok hover 'spaces résumé.lean'; check '.text | contains("lspTarget")'
ok definition Demo.lean 1 21; check '.omitted > 0'
graph() {
  printf 'def parent (n : Nat) : %s := %s\ndef child (n : String) : Nat := n.length\ndef graph (n : Nat) : Nat := child (parent n)\n' \
    "$1" "$2" >"$project/Graph.lean"
}
graph Nat n; ok diagnostics Graph.lean; check 'any(.[]; .severity == 1)'
graph String 'toString n'; ok diagnostics Graph.lean; check '. == []'
graph Nat 'toString n'; ok diagnostics Graph.lean; check 'any(.[]; .severity == 1)'

for extra in '{"policy":[]}' '{"agent":["read"]}' '{"aborted":true}' '{"project":["..","checkout-evil"]}'; do
  denied real hover Demo.lean 2 16 "$extra" '{}'
done
for args in '{"method":"workspace/executeCommand"}' '{"uri":"file:///tmp/A.lean"}' '{"params":{}}' \
  '{"text":"#eval IO.println 1"}' '{"command":"false"}'; do
  denied real hover Demo.lean 2 16 '{}' "$args"
done
denied real rpc Demo.lean 2 16 '{}' '{}'
for path in "$work/Outside.lean" ../Outside.lean A/../Demo.lean file:///tmp/A.lean A%2fB.lean escape.lean \
  invalid.lean oversize.lean dir.lean pipe.lean missing.lean .git/Hidden.lean .lake/Hidden.lean bookkeeping.lean \
  "$(printf '%4097s' '' | tr ' ' x).lean"; do
  denied real hover "$path" 2 16 '{}' '{}'
done
denied real hover Demo.lean 9999 16 '{}' '{}'
denied real hover Demo.lean 2 -1 '{}' '{}'
denied real hover Demo.lean 5 19 '{}' '{}'
for mode in oversize long_header duplicate bad_json bad_utf8 nested exponent number server_command wrong_id \
  wrong_version mixed_envelope mixed_result flood wire_budget; do
  denied "$mode" hover Demo.lean 2 16 '{"timeoutMs":3000}' '{}'
done
for mode in timeout partial write_block stderr_flood; do
  denied "$mode" diagnostics Large.lean 0 0 '{"timeoutMs":200}' '{}'
  jq -e '.content | contains("timed out")' "$work/reply.json" >/dev/null
done
denied timeout hover Demo.lean 2 16 '{"timeoutMs":10000,"abortAfterMs":200}' '{}'
jq -e '.content | contains("aborted")' "$work/reply.json" >/dev/null
ok definition Demo.lean 2 16 definition_projection
check '.omitted == 8 and (.locations | length == 1)'
ok completion Demo.lean 2 16 completion_projection
check '(.items[0] | keys) == ["detail","kind","label"]'
ok diagnostics Demo.lean 2 16 diagnostics_projection
check 'map(.message) == ["first","second"] and (tostring | contains("Secret") | not)'
ok hover Demo.lean 2 16 hover_projection
check '.text | (contains("Secret") | not) and contains("omitted")'
denied result_budget completion Demo.lean 2 16 '{"timeoutMs":3000}' '{}'
printf 'PASS: %s dispatcher calls, real Lean queries, framing, projection and cleanup\n' "$count"
