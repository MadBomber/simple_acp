# Changelog

## [0.1.1] - 2026-12-23

### Added

- `examples/demo_agent.rb`, which shows every feature in an editor, and a guide for Zed.
- The README explains saved sessions, more client calls and your own file service. Tests
  run every Ruby example in it.

### Fixed

- Updates sent from `on_new_session`, such as slash commands, now follow the answer that
  names the session. Before, an editor could drop them.

## [0.1.0] - 2026-12-23

A complete rewrite for a different protocol: the gem now implements the
[Agent Client Protocol](https://agentclientprotocol.com), protocol version 1. It ships
schema release 1.39.1, which includes every method and type of ACP v1.0.0. Nothing from
0.0.1 remains. Pin `simple_acp` to `0.0.1` to keep the old Agent Communication
Protocol code, or move to `simple_a2a`.

### Added

- `SimpleAcp.agent` and `SimpleAcp::Agent`: write agents. Capabilities follow from the
  handlers defined, cancelling needs no code, and stray output cannot reach the protocol.
- `SimpleAcp.connect` and `SimpleAcp::Client`: drive agents, with ready-made file and
  terminal services and permission policies.
- `SimpleAcp::V1`: every type and method of the stable schema, built from the official
  `schema.json`.
- `SimpleAcp::Testing`: an agent and a client in one process.
- The `simple_acp` command: `ask` and `inspect`.

### Removed

- The Agent Communication Protocol server, client, models and storage backends, and
  every runtime dependency.

## [0.0.1] - 2026-01-21

- Initial release, for the Agent Communication Protocol.
