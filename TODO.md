# TODO

## Lode architecture follow-up

- [ ] Add the Typednotes UI handoff for browser auth, qualify live provider
  OAuth flows and wire app-managed warrant refresh.
  The existing direct OAuth adapter accepts a configured bearer-compatible
  issuer. Provider-specific SSO and revocation still need integration.
- [ ] Extend MCP to interleaved stdio messages, reverse requests, persistent
  and resumable SSE, and protocol cancellation for HTTP. Liaison still needs
  a named MCP operation with a server and tool bound to the live authority.
- [ ] Integrate Lun's checked compiler output directly with cell export.
  Cover Lun's compiler attestation, placement calls and Typednotes'
  content-addressed storage and key management. The CLI builds a signed
  Linen v2 worker with an operator's build record and can independently
  admit a prebuilt package.

See [the architecture](docs/architecture/lode.md) for the current contracts.
