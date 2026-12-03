# Generate and use an addition cell

This is Lode's single runnable example. It uses a scripted model: no
provider key, paid inference, HTTP service, or container is needed. The Lean
build, Git publication, and executable are real.

## Run it

From the Lode checkout, install the [build prerequisites](../../README.md#build)
and have Bash, Git, `jq`, and `shasum` on your `PATH`.

```sh
lake build lode
bash Examples/cell-addition/run.sh
```

## What the script does

The comments in [`run.sh`](run.sh) follow these six steps:

1. **Seed a repository.** Commit a Lake project, the intent and the constraints.
   Clone it as a bare repository on `main` for Lode to publish to.
2. **Prepare the model's replies.** Feed Lode `write` calls for `Cell/Contract.lean`,
   `Cell/Addition.lean`, and `Main.lean`. The contract takes two natural numbers
   and returns a natural number with no requested effects (`Eff [] Nat`).
3. **Run, check, and publish.** Pipe the task into `lode run --config session.json`.
   The scripted `check` and `publish` calls follow the ordinary tool path. Inspect
   the session log to ensure all five tool calls succeeded.
4. **Build from a fresh clone.** Run `lake build --wfail Cell:static cell-addition`
   on the published branch. Lean checks the theorem that running `Cell.add`
   returns the sum for every pair of inputs.
5. **Verify the binary.** Run `lode cell manifest` and `lode cell verify` on the
   static library. The manifest ties the bytes to the intent, constraints,
   contract and published commit. This is a digest check, not a signature.
6. **Call the cell.** The independent consumer imports it at compile time. The
   script runs it with three input pairs, including `2 + 3 = 5`.

## Inspect the result

The temporary workspace is removed by default. To retain it, choose a new
directory whose parent already exists:

```sh
mkdir -p output
bash Examples/cell-addition/run.sh --output output/cell-addition
git -C output/cell-addition/project log -1
cat output/cell-addition/manifest.json
output/cell-addition/project/.lake/build/bin/cell-addition 9 4
```

The generated project uses the Linen checkout pinned by this Lode checkout.
See [signed cell output](../../docs/cell-output.md) for the separate Linen v2
worker packaging workflow.
