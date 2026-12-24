# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

`simple_acp` implements the [Agent Client Protocol](https://agentclientprotocol.com) (ACP), protocol version 1, for both agents and clients. Version 0.0.1 implemented a different protocol, the Agent Communication Protocol, now part of A2A; none of that code remains. The aim is to be the best ACP library for Ruby: the main rival is `acp-sdk`. Protocol v2 is the next step. Goals and scope are in `docs/shots/`.

## Commands

```bash
bundle exec rake test                                       # all tests, about 5 seconds
bundle exec ruby -Ilib -Itest test/simple_acp/agent_test.rb # one file; add -n test_name for one test
ruby examples/client.rb                                     # client against examples/echo_agent.rb
ruby -Ilib exe/simple_acp inspect -- claude-agent-acp       # a real agent
```

`docs/zed.md` describes the manual test in Zed with `examples/demo_agent.rb`.

## Architecture

- `schema/v1.json` is the official schema, copied unchanged from a published `schema-v*` release of `agentclientprotocol/agent-client-protocol`. To update it, replace the file and `SimpleAcp::SCHEMA_VERSION`. Never take it from their `main` branch, and never edit it.
- `lib/simple_acp/schema/` builds `SimpleAcp::V1` from it at load time: `Compiler` makes classes, `Types` cast values, `Model` is a frozen message, `Union` a tagged choice. `V1.routes` maps each method to its side and message classes. Do not write message classes by hand.
- `Connection` is JSON-RPC in both directions. The reader thread takes messages in order, each request runs on its own thread, and notifications run in order on one thread. A response reaches its caller only after the notifications that arrived before it.
- `CancelScope` carries cancellation. A prompt has one on each side; cancelling it wakes every call made within it.
- `Agent` holds handlers and derives capabilities from them (`HANDLERS`). `Agent::Server` is one client's connection, `Agent::Session` a conversation, `Agent::Turn` one prompt.
- `Client` drives an agent; `Client::Session#prompt` returns a `Reply`. `Files` and `Terminals` serve the agent's requests.
- `Transport.stdio` moves the real stdout away so that `puts` cannot corrupt the protocol. `AgentProcess` is a transport over a child process.

## Rules

- No runtime dependencies.
- From Ruby, input is checked strictly; from the other side, it is read as leniently as the schema says.
- A handler's unexpected exception is reported on stderr and sent only as "Internal error".
- Use `$stderr.puts`, not `warn`: `RUBYOPT=-W0` silences `warn`.
- Tests must not hang (`AcpTest` limits each to 20 seconds) and must not depend on sleeping for a fixed time. Test races by repeating them.
- `readme_test.rb` runs every Ruby example in the README as printed. A new example needs a test there. `docs/index.md` repeats the README, and the same test compares them.
- Commit messages follow `COMMITS.md`.
