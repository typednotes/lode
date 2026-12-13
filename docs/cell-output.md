# Linen cell output

Describe the computation in a Lode build session. For a new standalone
Cell, Lode infers the typed contract, authors the implementation
and codecs, and uses Linen's pinned Lake project and JSON-RPC stdio wrapper to
build the `cell-worker` target. After Lode publishes the source, use the export
workflow below to package the worker with compiler attestation and signing
authority.

With a Linen revision providing `Linen.Control.Observable`, a Cell may return
an observable under its declared `Eff` row. The standalone worker returns its
finite emission/wait description through the generated codec. In a Lun build
session, declare an observable result with `observable:true` to route its
emissions to downstream typed cells and let Lun schedule delays.

Standalone Cells pinned to a Linen revision with scheduled sources can also
return one `Control.Observable.Step` per call. The caller drives the clock
and continuation, so the worker can keep emitting without an unbounded reply.
The `[Random]` row permits fresh bounded draws in each due turn. See the
[random stream walkthrough](../Examples/cell/README.md#run-a-random-stream).

A compiler with access to the signing key can build and package a worker
from a published session. The target must implement Linen's positional
JSON-RPC call protocol. Run this in the trusted compiler environment.

```sh
lode output "$SESSION" --target add-worker --build-record build.json --key "$FINGERPRINT"
```

To package and admit an independently checked worker, use the two steps below.

```sh
lode cell package build.json worker output/compiler-cell --key "$FINGERPRINT"
lode output "$SESSION" --package output/compiler-cell --admission admission.json
```

`build.json` has the following members.

| Member | Contents |
| --- | --- |
| `revision` | `intentSha256`, `constraintsSha256`, `contractSha256`, and `source` with `repository`, `commit`, `project`, `module`, and `declaration` |
| `inputs` | `sourceSha256`, `wrapperSha256`, `dependenciesSha256`, and `linkSha256` for the actual compiler inputs |
| `runtime` | `leanToolchain`, `target`, `runtimeAbi`, `auditVersion`, and `codecSha256` |
| `archive` (optional) | `release: {name, version}`, `keyring`, `records` directory, and optional `source` Lake project directory |

Pass the exact source coordinates and SHA-256 digests. The compiler verifies
the correspondence between those inputs and the executable before selecting
its signing key. Without `archive`, the package commands emit the compiler
variant directory: `worker`, `manifest.asc`, and `manifest.json`.
With `archive`, place `intent.json` (nonempty `intent`), `constraints.json`,
`contract.json` (nonempty `signature`), and the checked `system-spec.lean`
in `records`. Relative paths are resolved against `build.json`. Lode emits
`worker.cell` with a signed `manifest.toml`; the returned path points to the
archive and the pin identifies the selected variant inside it.

`admission.json` supplies the consumer's expected `pin`, independent
`runtime`, and `keyring` path. Relative keyring paths are resolved against
the admission file's parent. `--package` accepts a compiler variant directory
or a Linen 6 `.cell` file. For an archive, Lode verifies the entire staged copy
and preserves all variants and attachments byte-for-byte.

For a multi-target release, assemble independently signed compiler variants
with Linen's packer. Each selection supplies `location`, `pin`, and `runtime`;
the variants must agree on the signed authoring records.

```sh
linen cell pack trust.gpg "$FINGERPRINT" worker.cell arm64.json x86_64.json
```

Repackage earlier `.cell` archives from their compiler outputs for Linen 6
and refresh their variant pins. See [Linen Cell archives](https://github.com/typednotes/linen/blob/v6.1.0/docs/cell-packages.md#exchange-a-signed-package-as-a-cell-file).

Exercise all four Lode outputs, including signing and verifying a disposable
addition worker.

```sh
bash test/output.sh
```
