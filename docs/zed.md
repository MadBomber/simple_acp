# Try it in Zed

`examples/demo_agent.rb` shows each feature of the protocol in an editor. It uses no AI model, so it is free and always does the same thing.

Add it to Zed's settings, with the full paths of your own Ruby and of the example:

```json
"agent_servers": {
  "simple_acp demo": {
    "type": "custom",
    "command": "/path/to/ruby",
    "args": ["/path/to/simple_acp/examples/demo_agent.rb"]
  }
}
```

Give the full path of Ruby, because Zed may not see the version your shell uses.

Open the Agent Panel, start a new **simple_acp demo** thread, and send:

| Send | You should see |
|---|---|
| `hello` | your words back, and a list of commands |
| `/client` | the editor's name and what it supports |
| `/plan` | a thought, and a plan whose steps complete one by one |
| `/read README.md` | a tool call, then the first ten lines |
| `/edit` | a diff and a question; the file is written only if you allow it |
| `/run ls` | a question, then a terminal with the listing |
| `/wait` | slow counting; press stop, and it ends at once |

If something goes wrong, run `dev: open acp logs` from Zed's command palette to see every message.
