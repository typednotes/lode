#!/usr/bin/env bash
set -euo pipefail

image=${LODE_DEMO_IMAGE:-ghcr.io/typednotes/lode:0.6.2}
platform=${LODE_DEMO_PLATFORM:-linux/amd64}
port=${LODE_DEMO_PORT:-8080}
base="http://127.0.0.1:$port"
settings=
skip_confirmation=false
dry_run=false

bold= cyan= green= red= reset=
git_color=never
if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
  bold=$'\e[1m' cyan=$'\e[36m' green=$'\e[32m' red=$'\e[31m' reset=$'\e[0m'
  git_color=always
fi

step() { printf '\n%s%s%s\n' "$bold$cyan" "$1" "$reset"; }
die() { printf '%sError%s  %s\n' "$red" "$reset" "$*" >&2; exit 1; }

usage() {
  cat <<HELP
Usage
  Examples/run.sh [--oauth SETTINGS] [--yes] [--dry-run]

Run Lode in Docker, send tasks with curl, and inspect the local Git history.
The script prompts for a model and API key. Tasks use your provider account.

  --oauth SETTINGS  Use an OAuth-enabled image and operator TOML or JSON settings.
                    Register $base/v0/model-oauth/callback with the issuer.
  --yes             Skip the inference confirmation. Prompts still require a terminal.
  --dry-run         Show the plan without starting Docker or asking for secrets.
  --help            Show this help.

Effective settings (environment variable or built-in default)
  LODE_DEMO_IMAGE     $image
  LODE_DEMO_PLATFORM  $platform
  LODE_DEMO_PORT      $port

Example
  LODE_DEMO_PORT=8085 Examples/run.sh
HELP
}

while (( $# )); do
  case $1 in
    --help|-h) usage; exit 0 ;;
    --yes) skip_confirmation=true; shift ;;
    --dry-run) dry_run=true; shift ;;
    --oauth)
      [[ $# -ge 2 && -n $2 && $2 != -* ]] || die 'Pass a settings file after --oauth.'
      settings=$2
      shift 2 ;;
    *) die "Unknown option $1. See --help." ;;
  esac
done

[[ $port =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 )) \
  || die 'Set LODE_DEMO_PORT to a TCP port from 1 through 65535.'
if [[ -n $settings ]]; then
  case $settings in
    *.toml|*.json) [[ -f $settings && -r $settings ]] || die 'The OAuth settings file must be readable.' ;;
    *) die 'Use a .toml or .json OAuth settings file.' ;;
  esac
  settings=$(cd "$(dirname "$settings")" && printf '%s/%s\n' "$(pwd -P)" "${settings##*/}")
fi

step 'Lode local demo'
printf 'Image    %s (%s)\nServer   %s\nFiles    a new folder under /tmp\n' "$image" "$platform" "$base"
if [[ -n $settings ]]; then
  printf 'Sign-in  browser OAuth using %s\n' "$settings"
else
  printf 'Sign-in  OpenAI API key\n'
fi
$dry_run && exit 0

[[ -t 0 ]] || die 'Run in a terminal for prompts. Use --dry-run to preview the setup.'
for command in docker git curl jq openssl; do
  command -v "$command" >/dev/null || die "Install $command to run the demo."
done
docker info >/dev/null || die 'Start Docker and check that the current context is reachable.'

if ! $skip_confirmation; then
  read -r -p 'Tasks use your model account and may incur charges. Continue? [y/N] ' confirm
  case $confirm in y|Y|yes|YES) ;; *) exit 0 ;; esac
fi

step 'Configure the model'
server_args=(serve)
if [[ -n $settings ]]; then
  mounted_settings="/run/lode-demo.${settings##*.}"
  IFS= read -rs -p 'OAuth client secret (hidden, Enter for a public client) > ' LODE_OAUTH_CLIENT_SECRET
  printf '\n'
  export LODE_OAUTH_CLIENT_SECRET
  model_args=(--env LODE_OAUTH_CLIENT_SECRET
    --mount "type=bind,source=$settings,target=$mounted_settings,readonly")
  server_args+=(--settings "$mounted_settings")
else
  read -r -p 'OpenAI model ID [gpt-5-mini] > ' LODE_MODEL_NAME
  IFS= read -rs -p 'OpenAI API key (hidden) > ' LODE_MODEL_API_KEY
  printf '\n'
  [[ -n $LODE_MODEL_API_KEY ]] || die 'Enter an OpenAI API key.'
  LODE_MODEL_NAME=${LODE_MODEL_NAME:-gpt-5-mini}
  export LODE_MODEL_NAME LODE_MODEL_API_KEY
  model_args=(--env LODE_MODEL_NAME --env LODE_MODEL_API_KEY
    --env LODE_MODEL_API=responses --env LODE_MODEL_BASE_URL=https://api.openai.com/v1)
fi

work=$(mktemp -d /tmp/lode-demo.XXXXXX)
work=$(cd "$work" && pwd -P)
container=
cleanup() {
  local exit_code=$?
  if [[ -n $container ]]; then
    docker logs "$container" >"$work/server.log" 2>&1 || true
    if ! docker stop "$container" >/dev/null; then
      printf 'Stop the demo with docker stop %s\n' "$container" >&2
      (( exit_code != 0 )) || exit_code=1
    fi
  fi
  printf '\n%sFiles kept%s  %s\n' "$green" "$reset" "$work"
  exit "$exit_code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

step 'Seed Git and start Docker'
git init -q -b main "$work/seed"
printf '# Lode demo\n' > "$work/seed/README.md"
git -C "$work/seed" add README.md
git -C "$work/seed" -c user.name=Demo -c user.email=demo@example.org \
  -c commit.gpgsign=false commit -qm 'Seed the demo'
repo="$work/project.git"
git clone -q --bare "$work/seed" "$repo"
initial_head=$(git -C "$repo" rev-parse main)

LODE_TOKEN=$(openssl rand -hex 32)
export LODE_TOKEN
container=$(docker run -d --rm --platform "$platform" --user "$(id -u):$(id -g)" \
  -p "127.0.0.1:$port:8080" --mount "type=bind,source=$work,target=/var/lib/lode" \
  --env LODE_ALLOW_LOCAL=1 --env LODE_TOKEN --env LODE_PORT=8080 --env LODE_WORKDIR=/var/lib/lode \
  "${model_args[@]}" "$image" "${server_args[@]}")
unset LODE_MODEL_API_KEY LODE_OAUTH_CLIENT_SECRET
curl -fsS --retry 5 --retry-connrefused --max-time 5 "$base/_health" >/dev/null 2>&1 \
  || die "Lode did not become healthy. See $work/server.log."
printf '%sReady%s  %s\n' "$green" "$reset" "$base"

api() {
  curl -fsS --max-time 30 -H "Authorization: Bearer $LODE_TOKEN" \
    -H 'Content-Type: application/json' "$@"
}

step 'Open a session'
created=$(api "$base/v0/sessions" --data '{
  "source":{"url":"file:///var/lib/lode/project.git","branch":"main"},
  "background":false,"tools":["ls","read","write","publish"]
}') || die "Could not open a session. See $work/server.log."
session_id=$(jq -er .id <<<"$created")
session="$base/v0/sessions/$session_id"
printf 'Session  %s\n' "$session_id"

if [[ -n $settings ]]; then
  oauth_path=$(jq -er .modelOAuthUrl <<<"$created") || die 'Use an OAuth-enabled image and configure modelOAuth for its direct model endpoint.'
  authorization=$(api -X POST "$base$oauth_path" | jq -er .authorizationUrl) \
    || die 'Could not start OAuth. Check the issuer settings and callback URI.'
  step 'Sign in with your browser'
  printf 'Open this URL\n%s\n' "$authorization"
  read -r -p 'Press Enter after the browser confirms sign-in. ' _
  api "$session" | jq -e '.modelOAuthConnected == true' >/dev/null \
    || die 'Lode did not receive the OAuth callback. Check the registered redirect URI.'
fi

follow() {
  local page status line
  while :; do
    page=$(api "$session/messages?after=$cursor&wait=10")
    while IFS= read -r line; do
      printf '%s›%s %s\n' "$cyan" "$reset" "$line"
    done < <(jq -r '
      def clean: gsub("[[:cntrl:]]"; " ");
      .entries[] |
      if .type == "assistant" then
        (.calls[]? | "Tool  " + .name),
        (select((.text // "") != "") | "Lode  " + .text)
      elif .type == "tool_results" then
        (.results[] | if .isError then "Tool error  " + .content
                      elif .name == "publish" then .content
                      else empty end)
      else empty end | clean
    ' <<<"$page")
    cursor=$(jq -er .next <<<"$page")
    if jq -e '.running == false' <<<"$page" >/dev/null; then
      status=$(api "$session")
      # Entries can be appended between the page snapshot and the running flag.
      jq -e --argjson seen "$cursor" '.entries <= $seen and .state != "running"' <<<"$status" >/dev/null || continue
      run_error=$(jq -r '(.error // "") | gsub("[[:cntrl:]]"; " ")' <<<"$status")
      return
    fi
  done
}

run_task() {
  jq -n --arg text "$task" '{text: $text}' | api "$session/messages" --data-binary @- >/dev/null
  follow
}

step 'Send a task'
default_task='Create Hello.lean containing `def double (n : Nat) : Nat := n + n`. Publish the change to the local Git repository, then summarize it.'
printf 'Default task\n%s\n' "$default_task"
read -r -p 'Task (Enter for the default) > ' task
task=${task:-$default_task}
cursor=0
run_task
while [[ -z $run_error ]] && read -r -p 'Follow-up task (Enter to finish) > ' task && [[ -n $task ]]; do
  run_task
done

step 'Inspect the result'
if [[ $(git -C "$repo" rev-parse main) == "$initial_head" ]]; then
  printf 'Lode left the local Git branch at the seed commit.\n'
else
  git --no-pager -C "$repo" log --color="$git_color" --oneline "$initial_head..main"
  git --no-pager -C "$repo" diff --color="$git_color" --stat "$initial_head" main
fi
git -c "color.status=$git_color" -C "$work/sessions/$session_id/checkout" status --short
printf '\nSession log  %s\nCheckout     %s\nGit          %s\nServer log   %s\n' \
  "$work/sessions/$session_id/log.jsonl" "$work/sessions/$session_id/checkout" "$repo" "$work/server.log"
[[ -z $run_error ]] || die "$run_error"
