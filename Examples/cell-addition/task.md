# Addition cell

Use `init_cell` to create a standard Linen worker project. Keep the generated
Lake files and worker wrapper. Use `write_cell` to define the cell's contract,
JSON codecs and implementation in the modules described by `init_cell`.

Import `Linen.System.Cell` and use its types directly. The typed input is
`Nat × Nat`, the result is `Nat`, and the effect row is empty. The worker's
positional JSON input is `[left, right]`. Implement the operation as
`Cell.run` and prove in Lean that running it returns `left + right` for every
pair of inputs. Give the theorem separate `left right : Nat` binders.
Use `System.Cell.Digest.ofBytes` with UTF-8 bytes of stable
descriptions for the contract and codec identities in this local demo. After
binding the digests in `IO`, use `⟨digest⟩` to construct each typed reference.
Use the standard `Lean.toJson` and `Lean.fromJson?` codecs for `Nat`. Make the
concrete `Nat` result type explicit if Lean cannot infer the output codec.

Build `cell-worker` with the `check` tool. Resolve compiler errors, publish
the project files, and report the build and commit.
