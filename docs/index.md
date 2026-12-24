# SimpleAcp

The [Agent Client Protocol](https://agentclientprotocol.com) (ACP) for Ruby. ACP is how editors such as Zed talk to coding agents such as Claude Code. With this gem you can:

- **Write an agent** in Ruby that any ACP editor can run.
- **Drive an agent** from Ruby: a script, a web app, a test, or an editor of your own.

> **Before 0.1.0 this gem was something else.** Version 0.0.1 implemented the Agent *Communication* Protocol, a different protocol with the same initials, which has since become part of [A2A](https://github.com/a2aproject/A2A). For agents that talk to each other, use [simple_a2a](https://github.com/madbomber/simple_a2a).

<img src="assets/images/simple_acp.jpg" alt="Robots communicating in binary" width="40%">

## Install

```sh
bundle add simple_acp
```

It needs Ruby 4.0 or later, and no other gems. It speaks ACP protocol version 1, from ACP v1.0.0 up to schema release 1.39.1.

## Write an agent

```ruby
#!/usr/bin/env ruby
require "simple_acp"

SimpleAcp.agent("echo", version: "1.0") do
  on_prompt { |turn| turn.say "You said: #{turn.text}" }
end.run
```

That is a complete agent. To run it in an editor, give the editor the full path of Ruby and of this file. [Try it in Zed](https://madbomber.github.io/simple_acp/zed/) shows the settings, and a demo agent with every feature.

A `turn` is one prompt and all you do to answer it:

```ruby
on_prompt do |turn|
  turn.think "Looking at the config first."
  turn.plan("Read the config" => :in_progress, "Fix the port" => :pending)

  text = turn.tool_call("Read config.yml", kind: :read) { turn.read_file("config.yml") }

  turn.tool_call("Change the port", kind: :edit) do |call|
    call.diff("#{turn.session.cwd}/config.yml", text, text.sub("80", "8080"))
    next "Not allowed" unless call.ask_permission.allowed?

    turn.write_file("config.yml", text.sub("80", "8080"))
  end

  result = turn.run("rake", "test")
  turn.say result.success? ? "Done." : "The tests fail:\n#{result.output}"
end
```

| Call | Does |
|---|---|
| `say`, `think` | stream the answer, or the reasoning |
| `plan`, `tool_call`, `update` | show progress |
| `call.ask_permission` | asks the user to approve a tool call |
| `ask(message, **fields)` | asks the user to fill in a form |
| `read_file`, `write_file` | use the editor's files, unsaved changes included |
| `run(command, *args)` | runs a command in the editor's terminal |
| `cancelled?`, `on_cancel` | for stopping work of your own |

### You do not declare capabilities

Defining a handler advertises what it supports. Add `on_load_session` and the editor learns that sessions can be loaded.

| Handler | Receives |
|---|---|
| `on_prompt` | `turn` |
| `on_new_session`, `on_load_session`, `on_resume_session`, `on_close_session` | `session, request` |
| `on_set_mode`, `on_set_config_option`, `on_set_title` | `session, request` |
| `on_list_sessions`, `on_delete_session`, `on_session_options` | `request` |
| `on_authenticate`, `on_logout`, `on_auth_status` | `request` |
| `on_extension("_yours/method")` | `params` |

Return a hash with the fields of the answer, or `nil` if there are none. `session.data` is a hash of your own that lasts as long as the session. Here is an agent that keeps its conversations:

```ruby
SAVED = Hash.new { |all, id| all[id] = [] }

keeper = SimpleAcp.agent("keeper") do
  on_prompt do |turn|
    SAVED[turn.session.id] << turn.text
    turn.say "I have #{SAVED[turn.session.id].size} so far."
  end

  on_list_sessions { { sessions: SAVED.keys.map { |id| { session_id: id, cwd: "/" } } } }

  on_load_session do |session|
    SAVED[session.id].each { |text| session.replay_user(text) }
    nil
  end
end
```

`accepts :image, :audio, :embedded_context` takes more than text in prompts. You can also subclass `SimpleAcp::Agent` and define methods named `prompt`, `new_session` and so on.

### Cancelling just works

When the user cancels, the call your agent is waiting in, or its next one, raises `SimpleAcp::Cancelled`. Commands are killed, a `tool_call` whose block is still running is marked failed, and the prompt ends as `cancelled`. For work the gem cannot see, such as a request to a model, use `turn.on_cancel { ... }`.

### `puts` is safe

The protocol runs over stdout, where one stray line would break it. `run` keeps the real stdout to itself and points `$stdout` at stderr, for programs your agent starts as well.

## Drive an agent

```ruby
require "simple_acp"

SimpleAcp.connect("claude-agent-acp") do |client|
  session = client.new_session(cwd: "/path/to/project")
  puts session.prompt("What does this project do?").text
end
```

To follow along, give `prompt` a block:

```ruby
reply = session.prompt("Fix the failing test", timeout: 600) do |update|
  case update
  when SimpleAcp::V1::SessionUpdate::AgentMessageChunk then print update.content.text
  when SimpleAcp::V1::SessionUpdate::ToolCall          then puts "[#{update.kind}] #{update.title}"
  end
end
reply.stop_reason # "end_turn"
reply.tool_calls  # each tool call's latest state, by id
```

`session.cancel` stops a prompt from another thread. `session.set(:model, :opus)` changes one of the agent's options, listed in `session.config_options`.

| Call | Does |
|---|---|
| `client.sessions` | lists saved sessions |
| `client.load_session(id) { \|update\| ... }` | reopens one and replays it to the block |
| `client.resume_session(id)` | reopens one without replaying it |
| `client.supports?(:session_capabilities, :list)` | tells whether the agent can do something |
| `client.authenticate(method_id)` | signs in with one of `client.auth_methods` |
| `session.mode = "plan"` | switches to one of `session.modes` |
| `session.commands` | the agent's slash commands |

Calls the agent does not support raise `SimpleAcp::Unsupported`. `connect` also takes `env:`, `chdir:`, `timeout:` for starting up, and `stderr:`, a callable or an IO that receives the agent's error output. Without a block, `connect` returns the client, and you call `client.close` when done.

### What the agent may do

By default an agent gets nothing from your side: permission requests are rejected, and it has no access to files or commands through you. An agent such as Claude Code also has tools of its own, which follow its own settings.

```ruby
SimpleAcp.connect("my-agent",
                  permission: ->(request) { request.tool_call.kind == "read" ? :allow : :reject },
                  files:      true,
                  terminals:  SimpleAcp::Terminals.new { |request| request.command == "git" })
```

| Option | Values |
|---|---|
| `permission:` | `:reject` (default), `:allow`, `:allow_always`, or a callable |
| `files:` | `true`, `:read_only`, a `SimpleAcp::Files`, or your own object |
| `terminals:` | `true`, a `SimpleAcp::Terminals`, or your own object |
| `elicitation:` | a callable that returns the answers to a form |
| `on_update:` | a callable for every update of every session |

Your own `files:` object has the methods `read_text_file(request, session)`, which returns `{ content: }`, and, if you allow writing, `write_text_file(request, session)`. For `terminals:`, write the methods `SimpleAcp::Terminals` has: `create_terminal`, `terminal_output`, `wait_for_terminal_exit`, `kill_terminal` and `release_terminal`, each taking `(request, session)`.

`SimpleAcp::Files` stays inside the session's directories, follows symbolic links before checking, and refuses to write to places that decide what gets run, such as `.git` and `.vscode`. `Terminals` is not a sandbox: a command that is allowed to run can do anything you can.

### Prompts with more than text

```ruby
session.prompt(["What is wrong here?", SimpleAcp::Content.image("screen.png"), SimpleAcp::Content.link("app.rb")])
```

## Errors say what happened

Errors are raised, and carry the other side's reason:

```
Invalid params: Invalid value for config option model: nope. (SimpleAcp::InvalidParams)
my-agent exited with status 3: no API key found (SimpleAcp::ConnectionClosed)
```

In an agent, raise `SimpleAcp::AuthRequired`, `InvalidParams`, `ResourceNotFound` or another `ProtocolError` to choose what the client sees. Any other exception goes to stderr, and the request fails with only "Internal error". One exception to that: when the block of a `tool_call` raises, the user sees the exception's message in the failed tool call. Rescue it inside the block if it may hold something private.

## Every message is a Ruby object

The types in `SimpleAcp::V1` are built from the official schema, which ships with the gem. They take symbols and nested hashes, check what you pass, and keep fields they do not know.

```ruby
SimpleAcp::V1::PromptResponse.new(stop_reason: :bored)
# InvalidParams: PromptResponse.stop_reason: expected one of end_turn, max_tokens, ..., got "bored"
```

`client.call("session/list", cwd: "/x")` calls any method in the protocol this way.

## Test your agent

```ruby
require "simple_acp/testing"

SimpleAcp::Testing.connect(agent, permission: :allow) do |client|
  assert_equal "You said: hi", client.new_session.prompt("hi").text
end
```

The agent and the client run in the same process, so this takes about a millisecond.

## Try any agent from a terminal

```sh
simple_acp inspect -- claude-agent-acp                     # what it supports, and its models
simple_acp ask --set model=haiku "Hello" -- claude-agent-acp
```

## What is not here yet

- Version 2 of the protocol, which is in preview. The gem speaks version 1.
- HTTP and WebSocket transports. Any object with `read`, `write` and `close` can be a transport.

## License

[Apache 2.0](https://github.com/MadBomber/simple_acp/blob/main/LICENSE.txt). `schema/v1.json` comes from the [Agent Client Protocol](https://github.com/agentclientprotocol/agent-client-protocol) project, also under Apache 2.0.
