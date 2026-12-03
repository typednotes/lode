# Shared helpers for local process integration tests. Source after set -euo pipefail.
test_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
built_lode="$test_root/.lake/build/bin/lode"
test_fixture="$test_root/.lake/build/bin/lode-test-fixture"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

expect_failure() {
  if "$@"; then fail "unexpected success: $*"; fi
}

# Keep operator configuration and credentials out of disposable sessions.
clear_lode_env() {
  local name
  for name in "${!LODE_@}"; do unset "$name"; done
}

without_lode_env() (
  clear_lode_env
  "$@"
)

seed_remote() {
  local seed=$1 remote=$2
  git -C "$seed" init -q -b main
  git -C "$seed" add .
  git -C "$seed" -c user.name=Fixture -c user.email=fixture@lode.invalid \
    -c commit.gpgsign=false commit -qm 'Seed fixture'
  git clone -q --bare "$seed" "$remote"
}

sha256() { shasum -a 256 "$@" | awk '{print $1}'; }

make_signing_key() {
  mkdir -m 700 "$GNUPGHOME"
  gpg --batch --passphrase '' --quick-generate-key \
    'Lode fixture <fixture@lode.invalid>' ed25519 sign 1d >&2
  gpg --batch --with-colons --list-secret-keys | awk -F: '$1 == "fpr" && !found++ {print $10}'
}

# The socket helper has no fixed port and needs no interpreter besides Lean.
test_port() { "$test_fixture" port; }

wait_health() {
  local url=$1 pid=$2 log=$3
  for _ in $(seq 100); do
    curl --max-time 1 -fsS "$url/_health" >/dev/null 2>&1 && return
    kill -0 "$pid" 2>/dev/null || break
    sleep .05
  done
  cat "$log" >&2
  fail "did not become ready: $url"
}

# api METHOD PATH STATUS [JSON [TOKEN]] uses the caller's base and token.
api() {
  local status path=$2 data=() auth=()
  [[ $# -lt 4 || -z "$4" ]] || data=(--data-binary "$4")
  local credential="${5-${token:-}}"
  [[ -z "$credential" ]] || auth=(-H "Authorization: Bearer $credential")
  status="$(curl --max-time 35 -sS -X "$1" -H 'Content-Type: application/json' \
    "${auth[@]+"${auth[@]}"}" "${data[@]+"${data[@]}"}" -o "$work/http-body" -w '%{http_code}' "$base$path")"
  [[ "$status" == "$3" ]] || fail "$1 $path: wanted $3, got $status: $(cat "$work/http-body")"
  cat "$work/http-body"
}

wait_json() {
  local body i
  for i in $(seq 200); do
    body="$(api GET "$1" 200)"
    if jq -e "$2" >/dev/null <<<"$body"; then printf '%s\n' "$body"; return; fi
    sleep .05
  done
  fail "condition $2 not met for $1: $body"
}
