# Shot: simple_acp speaks the Agent Client Protocol

**Success criteria**

1. A Ruby agent that streams a reply fits in ten lines, and any ACP client can run it.
2. A Ruby client gets an answer from a real agent (`claude-agent-acp`) in five lines.
3. Every type and method of the stable v1 schema is available as a Ruby object, built
   from the official `schema.json` that ships in the gem. No hand-written type list.
4. An agent never declares a capability by hand that the library can work out from the
   handlers it defines.
5. Cancelling a prompt ends the turn with `cancelled`, even when the agent is waiting on
   a permission, a file or a command.
6. A stray `puts` in an agent, or in a program it starts, cannot corrupt the protocol.
7. No runtime dependencies.

**The slice.** You can ask Claude Code a question from Ruby through this gem, and you can
run the same client against an agent written with it.

**Out of scope**

- Protocol v2 (in preview, not frozen). It is the next shot.
- HTTP and WebSocket transports. Any object with `read`, `write` and `close` will do.
- Draft features from the unstable schema.

**How we will know**

    ruby examples/client.rb                  # talks to examples/echo_agent.rb
    exe/simple_acp ask "Reply with OK" -- claude-agent-acp
    bundle exec rake test

**Unknowns.** None that reading could not settle.
