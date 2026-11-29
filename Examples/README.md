# Run Lode locally with Docker and curl

Start the published Lode image, ask it to write a small Lean file, and see
what it did in a local Git repository. Run the commands in the same Bash shell
with Docker, Git, curl, jq and OpenSSL installed. You’ll need an OpenAI API key
and a model with Responses API tool support. Sending the task uses your
provider account.

## Interactive demo

From the Lode checkout, run:

```bash
Examples/run.sh
```

The script hides the API key as you type, offers a default task, and shows
tool calls and replies as they arrive. Enter a follow-up task to keep working
in the same session. Press Enter at the follow-up prompt to finish. The
container stops and the script prints the paths to the logs, checkout and Git
repository. Set `NO_COLOR=1` for plain output.

Use `Examples/run.sh --help` for image and port overrides or `--dry-run` for
a preview. The steps below show the underlying commands.

## 1. Create a local repository

```bash
work=$(mktemp -d /tmp/lode-demo.XXXXXX)
work=$(cd "$work" && pwd -P)
git init -q -b main "$work/seed"
printf '# Lode demo\n' > "$work/seed/README.md"
git -C "$work/seed" add README.md
git -C "$work/seed" -c user.name=Demo -c user.email=demo@example.org \
  -c commit.gpgsign=false commit -qm 'Seed the demo'
git clone -q --bare "$work/seed" "$work/project.git"
```

Lode clones `project.git` for the session and publishes its commit back to
that bare repository.

## 2. Start the server

The API binds to host loopback on port 8080. The container runs as your UID
and GID so it can write to the mounted directory and you can read its files
from the host. The published image is `linux/amd64`.

```bash
image=ghcr.io/typednotes/lode:0.6.2
export LODE_TOKEN="$(openssl rand -hex 32)"
read -r -p 'OpenAI model ID (e.g. gpt-5-mini): ' LODE_MODEL_NAME
read -rs -p 'OpenAI API key: ' LODE_MODEL_API_KEY
printf '\n'
export LODE_MODEL_NAME LODE_MODEL_API_KEY

container=$(docker run -d --rm --platform linux/amd64 \
  --user "$(id -u):$(id -g)" \
  -p 127.0.0.1:8080:8080 \
  --mount "type=bind,source=$work,target=/var/lib/lode" \
  -e LODE_ALLOW_LOCAL=1 -e LODE_TOKEN \
  -e LODE_MODEL_API=responses -e LODE_MODEL_BASE_URL=https://api.openai.com/v1 \
  -e LODE_MODEL_NAME -e LODE_MODEL_API_KEY \
  "$image" serve)
unset LODE_MODEL_API_KEY

base=http://127.0.0.1:8080
curl -fsS --retry 5 --retry-connrefused "$base/_health" && printf 'Lode is ready\n'
```

`LODE_TOKEN` protects the local API. The API key is passed to Docker by
variable name and used by Lode for inference.

## 3. Open a session and send a task

The `file://` URL uses the path **inside the container**.

```bash
id=$(curl -fsS "$base/v0/sessions" \
  -H "Authorization: Bearer $LODE_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"source":{"url":"file:///var/lib/lode/project.git","branch":"main"},
       "tools":["ls","read","write","publish"]}' | jq -er .id)
session="$base/v0/sessions/$id"

curl -fsS "$session/messages" \
  -H "Authorization: Bearer $LODE_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"text":"Create Hello.lean containing `def double (n : Nat) : Nat := n + n`. Publish the change to the local Git repository, then summarize it."}'
```

Read the session log over HTTP. Repeat until `running` is `false`. Look for a
successful `publish` tool result.

```bash
curl -fsS "$session/messages" \
  -H "Authorization: Bearer $LODE_TOKEN" | jq .
```

## 4. Inspect the files and stop the server

```bash
jq -c . "$work/sessions/$id/log.jsonl"
git -C "$work/sessions/$id/checkout" status --short
git -C "$work/project.git" log -2 --oneline main
git -C "$work/project.git" show main:Hello.lean

docker stop "$container"
unset LODE_TOKEN
printf 'Session files and Git repository are in %s\n' "$work"
```

Use `docker logs "$container"` before stopping to read server startup output.

## Optional browser sign-in

Browser OAuth requires an image that includes the feature, which is newer
than `0.6.2`, and a model endpoint that accepts tokens issued by your OAuth
provider. Register `http://127.0.0.1:8080/v0/model-oauth/callback` as the
redirect URI. Save the [operator OAuth settings](../docs/architecture/lode.md#browser-oauth)
to `$work/settings.toml` with that URI and your issuer’s client ID, endpoints
and scopes.

For the interactive script, set `LODE_DEMO_IMAGE` to the compatible image and
run `Examples/run.sh --oauth /path/to/settings.toml`. Include the direct model
configuration in that settings file. If you override `LODE_DEMO_PORT`, use
the same port in the registered redirect URI.

In step 2, use the compatible image, model ID and endpoint. Set `LODE_MODEL_API`
to `openai` for Chat Completions or `responses` for Responses, pass
`-e LODE_SETTINGS=/var/lib/lode/settings.toml`, and skip the API key prompt
and variable. For a confidential client, prompt for `LODE_OAUTH_CLIENT_SECRET`
with `read -rs`, export it, and pass it to Docker by name with `-e`.

In step 3, create the session, then request its sign-in URL before sending the
task.

```bash
curl -fsS -X POST "$session/model-oauth" \
  -H "Authorization: Bearer $LODE_TOKEN" | jq -er .authorizationUrl
```

Open the printed URL in your browser. The provider redirects back to Lode
after sign-in. Check that the session is connected, then send the task.

```bash
curl -fsS "$session" -H "Authorization: Bearer $LODE_TOKEN" \
  | jq -e .modelOAuthConnected
```
