# Demo assistant

This development-only loopback worker runs one Claude Agent SDK query per reply.
It uses the developer's local Claude Code login and its default model. Use it
for your own demo session. Serving other people requires a separate deployment
and authentication arrangement.

## Run with the demo

Sign in to Claude Code locally. Open two terminals at the repository root.
In each terminal, enter the same random secret: one line of printable ASCII
without spaces, for example from your password manager:

```sh
read -rs ASSISTANT_TOKEN
export ASSISTANT_TOKEN
```

In the first terminal, start the worker with its own pnpm installation:

```sh
cd tools/assistant
pnpm install
pnpm start
```

In the second, run `ASSISTANT_URL=http://127.0.0.1:8787 pnpm dev:demo`.
Sign in to the demo and open **Assistant**. To change ports, set
`ASSISTANT_PORT` for the worker and update `ASSISTANT_URL` to match.

## HTTP contract

Send `POST /` with `Authorization: Bearer <token>`, `Content-Type: application/json`
and a body such as `{"system":"Answer the last message.","messages":[{"role":"user","text":"Hello"}]}`.
These are the only two fields. The nonempty `system` string is the agent's system
prompt. The demo includes its UI catalog there. The `messages` array carries
the conversation in order, including the assistant's original text and UI fences.
Roles are `user` and `assistant`. The last message must be from the user.

In the latest reply, a button sends its label as the next user message, followed
by the filled fields in its block as `label: value` lines. Checkboxes always
contribute `yes` or `no`. Controls are disabled while waiting, in failed blocks
and in earlier messages.

HTTP 200 starts an `application/x-ndjson` stream. Each `{"text":"..."}` line
appends text. Exactly one final line reports `{"done":true}` or `{"error":"..."}`.
EOF without a final line is a failure. Disconnecting cancels the query.

Requests require a valid token (401), path (404), method (405) and JSON body
(400). The worker accepts up to 256 KiB per body (413) and four simultaneous
requests (503). Each CLI gets one turn in an empty temporary working directory,
with tools, user and project settings, configured MCP servers and session
persistence disabled. Message text reaches the model as written: the CLI does
not expand `@path` mentions into file contents or run slash commands. The CLI
still reads its global configuration and managed policies.

The demo keeps up to 40 messages for each of 32 conversations in process memory.
A new conversation can displace the least recently used idle one. Each prompt
includes the newest history that fits the request limit, skipping failed replies.
Deleting a demo account clears its conversation and cancels its pending reply.
The demo allows up to 120 seconds and 32,000 characters per reply; on the engine
it also caps the response at 1 MiB on the wire.
