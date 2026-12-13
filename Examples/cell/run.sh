#!/usr/bin/env bash
set +x
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
lode="$root/.lake/build/bin/lode"
linen="$root/.lake/packages/linen"
model=gpt-6.2-sol
output_tokens=32768
output=''
custom_linen=false
usage() {
  cat <<HELP
Usage: bash Examples/cell/run.sh [--output NEW_DIR] [--linen CHECKOUT]

Describe a computation on stdin. Lode uses OpenAI to generate, build and publish a Lean cell.
On a terminal, enter the specification and press Ctrl-D when finished.
Uses OPENAI_API_KEY and optional LODE_MODEL_NAME from $root/.env.
The default model is $model.
Without a settings file, the example allows up to $output_tokens output tokens per reply.
Set LODE_MODEL_MAX_TOKENS to change the cap, or model.maxTokens in LODE_SETTINGS.
LODE_RUN_TIMEOUT sets the elapsed-time limit in seconds (default 3600, 0 disables it).
LODE_MAX_STEPS adds a step cap. Use unlimited to select no step cap.
LODE_MAX_USD selects a USD limit with the configured input and output token rates.

  --output NEW_DIR  Save the run here (default: output/cell.XXXXXX)
  --linen CHECKOUT  Use this clean Linen checkout's exact HEAD (default: $root/.lake/packages/linen).
  -h, --help        Show this help

Example: printf '%s\n' 'Return the length of the input text.' | bash Examples/cell/run.sh
HELP
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --output)
      [[ -n "${2:-}" ]] || { usage >&2; exit 2; }
      output="$2"; shift ;;
    --linen)
      [[ -n "${2:-}" ]] || { usage >&2; exit 2; }
      linen="$2"; custom_linen=true; shift ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done
[[ -x "$lode" ]] || { printf 'Run lake build lode first.\n' >&2; exit 1; }
[[ -e "$linen/.git" && -f "$linen/Linen/System/Cell/Standalone.lean" ]] ||
  { printf 'Expected a Linen checkout at %s.\n' "$linen" >&2; exit 1; }
linen="$(cd "$linen" && pwd -P)"
linen_rev="$(git -C "$linen" rev-parse HEAD)"
if $custom_linen && [[ -n "$(git -C "$linen" status --porcelain --untracked-files=normal)" ]]; then
  printf 'The --linen checkout must be clean so its source matches the generated Git pin: %s\n' "$linen" >&2
  exit 2
fi
[[ -f "$root/.env" ]] || { printf 'Set OPENAI_API_KEY in %s/.env.\n' "$root" >&2; exit 1; }
if [[ -t 0 ]]; then
  printf 'Describe what the cell should do. Press Ctrl-D when finished.\n' >&2
fi
spec="$(cat)"
[[ "$spec" =~ [^[:space:]] ]] || { printf 'Provide a cell specification on stdin.\n' >&2; exit 2; }

unset OPENAI_API_KEY
model_settings="$(
  unset LODE_MODEL_NAME
  source "$root/.env" >/dev/null
  printf '%s\n%s' "${LODE_MODEL_NAME:-$model}" "${OPENAI_API_KEY:?Set OPENAI_API_KEY in .env}"
)"
model="${model_settings%%$'\n'*}"
model_key="${model_settings#*$'\n'}"
unset model_settings

if [[ -n "$output" ]]; then
  mkdir -p -- "$(dirname -- "$output")"
  mkdir -- "$output"
  work="$(cd "$output" && pwd -P)"
else
  mkdir -p "$root/output"
  work="$(mktemp -d "$root/output/cell.XXXXXX")"
fi
printf 'Run directory: %s\n' "$work" >&2

# Give Lode an existing branch. The intent goes only to the session.
seed="$work/seed"
repo="$work/project.git"
git init -q -b main "$seed"
git -C "$seed" -c user.name=Example -c user.email=example@lode.invalid \
  -c commit.gpgsign=false commit --allow-empty -qm 'Initialize cell repository'
git clone -q --bare "$seed" "$repo"
jq -n --arg url "file://$repo" '{source: {$url, branch: "main"}, agent: "cell",
  tools: ["init_cell", "write_cell", "check", "publish"]}' >"$work/session.json"
mkdir -p "$work/cache/linen"
ln -s "$linen" "$work/cache/linen/$linen_rev"

(
  for name in "${!LODE_@}"; do
    case "$name" in
      LODE_RUN_TIMEOUT|LODE_MAX_STEPS|LODE_MAX_USD|LODE_INPUT_USD_PER_MILLION|LODE_OUTPUT_USD_PER_MILLION|LODE_MODEL_MAX_TOKENS|LODE_SETTINGS) ;;
      *) unset "$name" ;;
    esac
  done
  if [[ -z "${LODE_SETTINGS:-}" ]]; then
    export LODE_MODEL_MAX_TOKENS="${LODE_MODEL_MAX_TOKENS:-$output_tokens}"
  fi
  printf '%s\n' "$spec" | LODE_WORKDIR="$work/state" LODE_MODEL_API=responses LODE_MODEL_NAME="$model" \
  LODE_MODEL_BASE_URL=https://api.openai.com/v1 LODE_MODEL_API_KEY="$model_key" \
  LODE_TOOLCHAIN="$(cat "$root/lean-toolchain")" LODE_LINEN_REV="$linen_rev" \
  LODE_PACKAGE_CACHE="$work/cache" LODE_CHECK_TIMEOUT=120 \
  "$lode" run --config "$work/session.json"
)

checkout=("$work"/state/sessions/*/checkout)
worker="${checkout[0]}/.lake/build/bin/cell-worker"
if [[ "$(git -C "$repo" rev-parse main)" == "$(git -C "$seed" rev-parse main)" ]] ||
   [[ ! -x "$worker" ]]; then
  printf 'The run did not publish and build the requested cell. See %s/state.\n' "$work" >&2
  exit 1
fi
printf 'Run the compiled worker with JSON-RPC on stdin using this command.\n  %q\n' "$worker" >&2
