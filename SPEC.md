# Lode operator and extension contracts

- **S1. Operator settings.** The HTTP and stdio entry points accept the same
  TOML or JSON settings. `--settings` selects a file ahead of `LODE_SETTINGS`.
  Environment values override fields in that file. Unset fields use built-in
  defaults. File keys and value types are checked before starting a session.
  The settings schema has no credential fields. Sessions retain their own
  persisted source and model configuration when the operator changes defaults.
- **S2. Direct model routing.** OpenAI, Anthropic, Scaleway and Baseten have
  provider presets. The operator selects the model and may select a compatible
  protocol or endpoint. The direct key is used only for the operator-configured
  model base URL. A session with a model warrant uses Liaison.
- **S3. Managed model key.** A Secrets record binds an API key to its model
  base URL. A managed direct call reads the current record at the configured
  KV path and checks that binding before inference. An explicit environment
  key takes precedence. The store command writes a new KV version only after
  operator confirmation. Secret service failures return status or validation
  errors without quoting the vault response.
- **S4. Client key handoff.** A server with configured bearer authentication
  can accept or clear a direct key in a session using the configured endpoint
  and protocol. The value is held in memory until cleared, replaced, or the
  session or process exits. It takes precedence over operator direct keys.
  Session status and persisted session records omit the key.
- **S5. Compiled extensions.** Tool names in a compiled catalog are unique.
  A typed decoder runs before its paired handler. The build agent can call
  compiled tools only when the launch allowlist explicitly includes
  `extension` and the live allowlist still permits it.
- **S6. MCP stdio.** A compiled MCP tool selects a fixed executable, argument
  vector and server tool. Lode negotiates protocol `2025-11-25`, requires
  `tools`, sends `notifications/initialized`, and correlates the `tools/call`
  response by ID. The stdio adapter accepts servers that answer each request with
  one JSON-RPC result. The worker is reaped on completion, interruption and
  failure. Calls share a deadline of at most 30 seconds and bound the parsed
  reply to 64 KiB.
- **S7. Browser OAuth.** Authenticated sessions using the configured direct
  bearer-compatible endpoint may request an authorization URL. Its state is
  single-use and expires after five minutes. The callback exchanges the code
  at the configured token endpoint with the original PKCE S256 verifier.
  The session serializes refresh, honors replacement refresh tokens, and
  keeps tokens and pending state in memory. A model warrant takes precedence.
  The terminal launcher requests the URL using the selected Lode instance's
  bearer and can pass the URL to the local browser without that bearer.
- **S8. MCP HTTP.** A compiled adapter uses an operator-selected endpoint and
  optional bearer. It follows initialization and session headers, accepts
  JSON or finite POST SSE replies, and can read up to eight discovery pages.
  The compiled tool name and its decoder constrain what can execute. Server
  requests cannot invoke a client operation. Session closure is best effort.
- **S9. Native cell manifests.** Version 1 records the three authoring digests,
  pinned Git coordinates, toolchain, target, ABI, and the artifact's SHA-256
  and byte length. Local verification checks the bytes and can require a
  detached OpenPGP signature verified by a supplied keyring. Provenance fields
  are producer declarations. Compilation, admission and loading are Lun responsibilities.
- **S10. Session exports.** An explicit export from a ready idle session uses
  the recorded remote commit and matching local Git tree. Pending edits are
  refused. The default format builds and signs a Linen variant from an
  operator's compiler record or emits a `.cell` when the record includes
  release inputs. It can also admit a variant directory or transfer an
  entire signed release byte-for-byte after verification. The selected
  variant's source must match the session and its runtime must match the
  independent admission profile.
  Executable export builds the selected Lake target in a fresh snapshot.
  Git output returns immutable coordinates. Source package output is a gzip
  archive of the tracked project tree. Files are staged before publication to
  a new directory. Failed exports leave no deliverable at that destination.
- **S11. Standalone Cell authoring.** A session launched with `agent: "cell"`
  sends the user's intent and the system's Lean declarations to a dedicated
  specification role. Lode checks and freezes the resulting dependent
  `System.Cell.Contract`, including the input, indexed result, effect row,
  precondition, and postcondition. Standalone inputs and results use closed
  Lean domain types. With a Linen revision that supplies `Control.Observable`,
  the typed result can describe a finite ordered stream under the same effect
  contract; standalone examples check its serialized emissions and waits.
  With a Linen revision supporting scheduled Cells and randomness, an
  indefinite source returns one typed step per clock/cursor call. Its
  contract relates the emissions, continuation and next deadline to the
  current turn. The `[Random]` effect draws a bounded index inside a turn.
  If compilation rejects the draft, a separate formalization
  repair call receives its source and bounded diagnostics. Repeating an
  already rejected draft ends the run with that diagnostic.
  Lean identifiers can convey optional
  implementation hints. Required approaches are expressed in the contract.
  Independent core and wire roles each receive the checked contract in a
  fresh request, with no tool access, user turns,
  project instructions, assistant history, or review feedback. The core returns
  its proof with each successful result. The adapter reconstructs witnesses
  when decoding. Each module compiles and undergoes audit independently. Its
  repair role receives the frozen contract, the failed module, and its own
  compiler diagnostics. Repairs preserve modules that already passed.
  Linen supplies the scaffold and executable wrapper.
  Lode builds the candidate and checks its exported declarations for axioms
  outside Lean's standard foundations. A fresh reviewer compares the built
  candidate to the intent and supplies two to five executable examples with
  expected results. Lode runs each example in a fresh working directory,
  populates requested regular-file fixtures for a directory Cell, and
  compares the worker's JSON-RPC result to an exact expectation or a bounded
  set of allowed nondeterministic outcomes. A rejected review
  or a failed example restarts formalization within the same run budget. Only
  an accepted and validated candidate for the current intent is published.
  The host checks session permissions for `init_cell`, `write_cell`,
  `check`, and `publish` and preserves existing Git ignore rules. Conflicting
  scaffold files cause refusal before edits. Cell packaging consumes the
  published source snapshot and compiler evidence, with separate signing authority.
  In `cell-lean` mode the caller supplies the complete Lean module. It exports
  `Cell.spec` or a bare `Cell.signature` that Linen promotes to a contract.
  Lode checks and freezes the source before model calls. The implementation,
  adapter, review, and executable examples use that checked interface.
- **S12. Per-run limits.** The default monotonic run deadline is 3600 seconds.
  Operators can change or disable it and select a nonnegative step count,
  unlimited steps, or a USD model token budget. The deadline gates new work
  and caps operation timeouts.
  For a Cell role using the Responses API, a token-limited reply is discarded
  and retried with a larger allowance up to the configured per-call limit.
  A retry reuses only that role's original input and counts against its run budget.
  USD mode supports direct Responses API requests. Each main request and
  compaction counts the proposed input before sending and reserves its maximum
  output at the configured upper rates. Lode deducts reported token usage,
  treats every input token at the upper rate, and stops on a failed or
  unaccountable completion. The next user run starts a fresh budget.
- **S13. Project launcher.** Root `run.sh` selects a command from `run.toml`.
  Missing choices open a menu on a capable terminal; scripts use an explicit
  task and the configured target default or specify their own target. Help
  and dry runs do not execute commands. Invocations print the resolved command
  to stderr before running it from the project root, preserve arguments
  supplied after `--`, and return the command's exit status.

The [architecture](docs/architecture/lode.md) describes the boundaries with
Liaison, Lun and Typednotes. Pure guards live in
[`LodeTest/Lode/SettingsTest.lean`](LodeTest/Lode/SettingsTest.lean). The real
process tests are [`test/settings.sh`](test/settings.sh),
[`test/McpSmoke.lean`](test/McpSmoke.lean), [`test/cell_artifact.sh`](test/cell_artifact.sh),
[`test/output.sh`](test/output.sh), and [`test/cell_project.sh`](test/cell_project.sh),
all run by [`test/run.sh`](test/run.sh). The live
[cell example](Examples/cell/README.md) reads the user's specification on stdin
and uses OpenAI to author, build, and publish its cell source to local Git.
