# Generate and use a cell

Describe the computation you want in plain language. Lode uses OpenAI's
`gpt-6.2-sol` to formalize it as a complete Lean contract. The implementation
and wire adapter are generated separately from the checked contract. Linen
supplies the project and worker wrapper. Lode builds the worker, reviews it
against your request, then runs two to five examples and checks their results
before publishing to local Git.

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

To inspect files, describe the names and human-readable sizes you want
returned. Linen provides a read-only effect for the immediate entries of
the worker's current directory. Run the compiled worker from the directory
you want it to inspect.

### Run a random stream

Lode's pinned Linen 6.1.0 supports `Random` and scheduled Cells.

```sh
lake build lode
printf '%s\n' 'Emit a random choice of iris or cedar once per second until stopped.' |
  bash Examples/cell/run.sh
```

Copy the worker path printed by Lode. Build and use the CLI from the pinned
Linen checkout to follow the scheduled source:

```sh
(cd .lake/packages/linen && lake build linen)
.lake/packages/linen/.lake/build/bin/linen cell follow-local /path/to/cell-worker '[]'
```

The array contains ordinary arguments only. The runner supplies the clock and
cursor, prints one JSON word per line, and continues until Ctrl-C. The first
word is due after one second; a late caller skips missed ticks.

For development against a different clean Linen revision, pass `--linen CHECKOUT`.

### Inspect and configure a run

The launcher gives Lode an empty local Git branch and the checkout's pinned
Lean and Linen resources. It passes your request through the session. Lode
reports the published commit and the launcher prints the worker path. Without
`--output`, each run gets a new directory under `output/`.

To implement a caller-owned interface directly, use the same `lode run`
entry point in `cell-lean` mode and supply the complete Lean module on stdin.
It must export `Cell.spec : System.Cell.Contract` or
`Cell.signature : System.Cell.Signature`. Lode checks and freezes the module,
then generates, reviews, and tests the implementation and codec. Each new
message in a signature session supplies a complete replacement module.

```sh
lode run --repo ./project --path cells/stringify --agent cell-lean < Interface.lean
```

Each candidate normally takes four model calls. If Lean rejects the formal
draft, a repair call uses the draft and diagnostics before implementation starts.
A core or wire failure is repaired against the same checked contract.
A rejected review or failed example starts a new candidate within the same
budget. The launcher allows up
to 32,768 output tokens per reply when no settings file is provided. Lode starts
with at most 8,192 and retries a truncated reply with a larger allowance up to
that cap. Set `LODE_MODEL_MAX_TOKENS` or `model.maxTokens` in the settings file
to configure the cap.

Each run has a 3,600-second deadline by default. Change it with
`LODE_RUN_TIMEOUT`, or set it to `0` for no deadline. Add a step limit or
select `unlimited` to run with the time limit alone.

```sh
LODE_MAX_STEPS=60 bash Examples/cell/run.sh
LODE_RUN_TIMEOUT=900 bash Examples/cell/run.sh
```

For a USD limit, set `LODE_MAX_USD` and the input and output token rates. The
[run limits guide](../../docs/user-guide.md#h-put-a-bound-on-work) describes the
settings and how Lode checks each request against the budget.

Use the run directory to inspect the published contract and commit.

```sh
git -C output/cell/project.git log -1 main
git -C output/cell/project.git show main:Cell/Contract.lean
```

The launcher prints a command with the absolute path to the compiled worker.
Run it from any directory and send one JSON-RPC `call` request per line on
stdin, using the interface in `Cell/Contract.lean`. If you rebuild with
Lake, run it from the generated project in the session checkout. See [signed
cell output](../../docs/cell-output.md) for packaging a worker with compiler
attestation and a signing key.
