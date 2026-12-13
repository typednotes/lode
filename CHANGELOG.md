# Changelog

All notable changes to this project are documented in this file. The format is
based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this
project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Releases before 0.5.1 are described in their git tags and in `docs/release-*.md`.

## [Unreleased]

## [0.10.0] — 2026-12-14

### Added

- Root `run.sh` menu and `run.toml` defaults for local builds, tests and examples.
- Author standalone random Cells and indefinite scheduled sources. Review
  probes can check bounded sets of random outcomes.

### Changed

- Pin Lode, scaffolded projects, and the image cache to
  [Linen 6.1.0](https://github.com/typednotes/linen/tree/v6.1.0).

## [0.9.0] — 2026-12-10

### Changed

- Use Linen 6.0.0 for Lode and newly scaffolded projects. Sign and export new
  `.cell` releases, or verify and copy a release while preserving its targets
  and attachments.

### Fixed

- Wrap caller-supplied bare Lean signatures on Linen 6.

## [0.8.0] — 2026-12-09

### Added

- Author finite Observable Cells with typed emissions and delays, and wire
  Observable Cells and stateful observers into Lun graphs.

### Changed

- Pin new Cell projects and the image cache to Linen 5.5.0.
- Test writer calls against Lun 0.6.0, while retaining the Lun.Session
  library dependency for execution-authority checks.

## [0.7.1] — 2026-12-08

### Changed

- Pin Linen to its [5.4.0 release commit](https://github.com/typednotes/linen/tree/v5.4.0).

## [0.7.0] — 2026-12-08

### Added

- Author adapter and standalone Cells directly from a checked, caller-supplied Lean contract.
- Author standalone Cells that list and inspect their working-directory entries.
- Add a `cell` session with a checked Lean specification handoff, isolated core
  and wire generation, and human-intent review before publication.
- Run reviewer-supplied examples against the compiled Cell and require the
  expected results before publication.
- Default to a configurable one-hour run deadline. Allow per-run step caps or
  a configured USD token budget for direct Responses API calls.
- Browser OAuth with PKCE and refresh for an operator-configured, bearer-compatible
  direct model endpoint, with a terminal launcher.
- MCP Streamable HTTP for bounded JSON and finite SSE replies, with paginated
  tool discovery and explicitly compiled callable tool names.
- Native cell manifest creation, local digest verification and detached OpenPGP signing.
- An executable addition-cell example that generates, publishes, compiles and
  runs an independent Lean consumer.
- `lode output` exports a published session as a Linen v2 cell by default,
  or as a Lake executable, an immutable Git reference, or a source archive.

### Changed

- Pin the scaffold, runner dependency and image cache to [Linen 5.4.0](https://github.com/typednotes/linen/releases/tag/v5.4.0).
- Run the cell example with a plain-language specification from stdin and
  GPT-6.2 Sol using `OPENAI_API_KEY` from `.env`. Lode formalizes the intent and builds
  and reviews the generated project before publishing.
- Separate model transport, reply decoding and retries without changing provider behavior.
- Run the repository's tests with Lean and Bash, without Python.
- Consolidate runnable examples into a scripted addition-cell walkthrough.

### Fixed

- Accept successful OpenAI Responses replies that carry `"error": null`.
- Retry token-limited Cell replies up to the configured per-call cap without
  replaying partial responses.
- Use Lean compiler diagnostics to repair rejected Cell contracts and stop
  when repair repeats a rejected draft.
- Check and repair the core and wire adapter independently against the frozen
  contract before building the Cell worker.
- Queue plain steering messages while a tool runs, without waiting for the
  tool-policy lock.

### Removed

- Retire the Python HTTP client, interactive graph demo, bundled SVG renderer,
  and separate container demo.

## [0.6.2] — 2026-11-27

### Changed

- Build with [Linen 5.0.0](https://github.com/typednotes/linen/releases/tag/v5.0.0).

## [0.6.1] — 2026-11-27

### Changed

- Build with Linen 4.0.0 at its [release commit](https://github.com/typednotes/linen/commit/037925bc5068c54efd86690b78b258b9c6787959).

## [0.6.0] — 2026-11-26

### Added

- Shared operator settings in TOML or JSON for the HTTP service and native CLI.
- Direct model presets for OpenAI, Anthropic, Scaleway, and Baseten. Direct
  keys can come from startup, an endpoint-bound Secrets record, or an
  authenticated in-memory session handoff.
- Compiled Lean tools with explicit session permission. The standard binary
  includes `lean_version`, and custom builds can call individual MCP tools
  using the stdio adapter.
- Architecture documentation and a specification for startup settings,
  credential handling, and compiled tools.

### Changed

- Updated Linen to 3.0.0 for Lode, the image's prebuilt package cache, and new
  projects. New projects use Lean 4.36.0, and the Lun integration job uses a
  Lean 4.36-compatible Lun revision.
- `autoImplicit` is back to Lean's default (on): it automates implicit binders,
  which are still fully checked, so it is not a weakening (agents-md standard v4).
  Warnings still fail the build (`lake build --wfail`).

## [0.5.1] — 2026-11-17

### Added

- A standard-library Python HTTP client example (`Examples/client.py`).
- A scripted walkthrough that generates a Lean project and checks it in Lun
  (`Examples/guide/run.py`), and an interactive version
  (`Examples/interactive/run.py`) to chat with Lode and then call the result.
- SVG rendering of a compiled graph and its latest outcomes
  (`Examples/graph_svg.py`; `viz`/`svg` in the interactive example).

### Changed

- The agent is told to check graph programs with `lun_build`, since the Lean
  language server does not see graphs written inside `lun.json`.
- Builds are stricter: implicit auto-bound variables are disabled and CI treats
  every compiler warning as an error.
