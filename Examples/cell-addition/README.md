# Generate and use an addition cell

Lode reads [the task brief](task.md) and asks OpenAI's `gpt-6.2-sol` to build an
addition cell. Lode's `init_cell` tool uses Linen to create the Lean project
and worker wrapper. The model supplies the typed contract, codecs,
implementation and proof through `write_cell`, then uses Lode to build and
publish the worker's source to local Git.

Install `jq` and the [build prerequisites](../../README.md#build). Put
`OPENAI_API_KEY=...` in the Lode checkout's `.env`, using Bash assignment
syntax. `LODE_MODEL_NAME` in `.env` can override the default model. The run
makes OpenAI API requests with that key.

```sh
lake build lode
bash Examples/cell-addition/run.sh --output output/cell-addition
```

The script supplies the task, an existing local branch, and the checkout's
pinned Lean and Linen resources. Lode prints its checkout path and build
progress to stderr and the model's final answer to stdout. Without `--output`,
each run gets a new directory under `output/`.

Inspect the commit or call the worker with a JSON-RPC request:

```sh
git -C output/cell-addition/project.git log -1 main
printf '%s\n' '{"jsonrpc":"2.0","method":"call","id":1,"params":[9,4]}' |
  output/cell-addition/state/sessions/*/checkout/.lake/build/bin/cell-worker
```

The worker responds with `result: 13`. See [signed cell output](../../docs/cell-output.md)
for packaging a worker with compiler attestation and a signing key.
