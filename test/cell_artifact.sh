#!/usr/bin/env bash
# Verify native cell manifests and OpenPGP without the user's keyring (S9).
set -euo pipefail
source "$(dirname "$0")/common.sh"
work="$(mktemp -d /tmp/lode-sign.XXXXXX)"
export GNUPGHOME="$work/gnupg"
trap 'gpgconf --kill gpg-agent >/dev/null 2>&1 || true; rm -rf -- "$work"' EXIT

cd "$work"
printf 'compiled addition fixture\000\377' >payload
jq -n --arg toolchain "$(cat "$test_root/lean-toolchain")" '
  {intentSha256: ("a"*64), constraintsSha256: ("b"*64), contractSha256: ("c"*64),
   source: {repository: "https://github.com/typednotes/lode", commit: ("f"*40),
            module: "Cell.Addition", declaration: "Cell.add"},
   leanToolchain: $toolchain, target: "x86_64-linux", runtimeAbi: "fixture-v1"}
' >identity.json
"$built_lode" cell manifest identity.json payload >manifest.json
jq -e --arg sha "$(sha256 payload)" --argjson bytes "$(wc -c <payload | tr -d '[:space:]')" \
  '.artifactSha256 == $sha and .artifactBytes == $bytes' manifest.json >/dev/null
"$built_lode" cell verify manifest.json payload
jq '.source.commit = "main"' identity.json >wrong-identity.json
expect_failure "$built_lode" cell manifest wrong-identity.json payload

fingerprint="$(make_signing_key)"
gpg --batch --export "$fingerprint" >compiler.gpg
"$built_lode" cell sign manifest.json payload --key "$fingerprint" >manifest.asc
"$built_lode" cell verify manifest.json payload --signature manifest.asc --keyring compiler.gpg

jq '.identity.runtimeAbi = "different-v1"' manifest.json >altered.json
expect_failure "$built_lode" cell verify altered.json payload --signature manifest.asc --keyring compiler.gpg
printf 'tampered payload' >payload
expect_failure "$built_lode" cell verify manifest.json payload
expect_failure "$built_lode" cell sign manifest.json payload --key "$fingerprint"
printf 'PASS: cell provenance, SHA-256, signed ABI metadata and tamper refusal\n'
