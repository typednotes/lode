# Generate and use a cell

Describe the computation you want in plain language. Lode uses OpenAI's
`gpt-6.2-sol` to infer a Lean contract, implement it, and adapt positional JSON
to the typed arguments and result. Linen supplies the project and worker
wrapper. Lode builds the worker and publishes its source to local Git.

Install `jq` and the [build prerequisites](../../README.md#build). Put
`OPENAI_API_KEY=...` in the Lode checkout's `.env`, using Bash assignment
syntax. `LODE_MODEL_NAME` in `.env` can override the default model. The run
makes OpenAI API requests with that key.

```sh
lake build lode
bash Examples/cell/run.sh
```

Enter your specification, using as many lines as needed, then press Ctrl-D.
For a non-interactive run, pipe the specification to the launcher. For example,
this run supplies a signed-number comparison and names a new output directory.

```sh
printf '%s\n' 'Return the larger of two signed whole numbers.' |
  bash Examples/cell/run.sh --output output/cell
```

The launcher seeds a local Git branch with the request and provides the
checkout's pinned Lean and Linen resources. Lode reports the inferred
interface, the build result, and the published commit. Without `--output`,
each run gets a new directory under `output/`.

Use the run directory to inspect the published contract and commit.

```sh
git -C output/cell/project.git log -1 main
git -C output/cell/project.git show main:Cell/Contract.lean
```

Send the worker one JSON-RPC `call` request per line on stdin, using the
argument order and types Lode reports. The binary is `cell-worker` under
`.lake/build/bin/` in the session checkout. See [signed cell output](../../docs/cell-output.md)
for packaging a worker with compiler attestation and a signing key.
