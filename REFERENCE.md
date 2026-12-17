# Skydive Bridge reference

## Conversation

Type one message per line. You can also start with a prompt.

```sh
./bridge/ask --chat 'Ask me whether to multiply 381 by 17 or 26. Wait for my choice.'
```

When you see `Skydive asks >`, answer at `You >`. You can continue after a final answer too. Enter `/quit` or send EOF to end the session. One session holds the bridge until it exits.

Leave the mouse and keyboard alone until the Terminal prompt returns. Native permission dialogs still need your attention on the Mac.

## Task title replies

Run `skydive check` to check the local task database and the desktop without submitting work. The CLI, native chat, JSON Lines and MCP use task titles for every conversation, including follow-ups. No extra reply app or screen capture is required. Skydive still needs desktop access.

Ask for concise, non-sensitive answers. Skydive can retain the prompt, earlier exchanges and the answer in task metadata. Each response is limited to one line of up to 4096 UTF-8 bytes. Skydive may impose a smaller limit.

Skydive is instructed to set the title to one line such as `Q Long or short? 12345678`, `A Short 12345678` or `B Permission required 12345678`. Each turn gets a new code. The code helps detect incomplete or unrelated replies. Verify important results independently.

The reader expects one local profile with a live SQLite WAL and schema version 4. It opens the database read-only, saves the highest task ID before sending, and checks for a single newer typed task whose prompt matches byte for byte. It checks the task and submission IDs across reads and waits for a completed task with a valid title. An update to Skydive may break this. The technique was inspired by [PallavAg/skydive-mac-cli](https://github.com/PallavAg/skydive-mac-cli/blob/main/docs/title-replies.md).

- `title_unavailable` means the reader failed before submission. Check that Skydive is running, then run `skydive check`.
- `blocked` means Skydive reported that it couldn't finish. Some steps may already have happened.
- `title_unconfirmed`, `send_unconfirmed` or `timeout` means the task may have run. Inspect Skydive and the target app before deciding whether to retry. The bridge never resends a task to retrieve a missing answer.

## Read Skydive’s own reply

Two optional commands use on-device text recognition. The calling app (such as Terminal) needs Screen Recording access, a Mac-wide permission. The reader checks for existing access before sending and never requests it automatically.

```sh
./bridge/ask --wait 'How many hours and minutes are in 217 minutes?'
./bridge/ask --read
```

- `--wait` needs the launcher visible in typing mode. It sends your prompt once, unchanged, and prints new text from Skydive’s overlay. It also accepts stdin. This command does not add conversation history. A follow-up relies on Skydive remembering the context.
- `--read` sends nothing. It prints all readable text currently displayed in the overlay, which can include earlier replies and annotations.

The reader captures only a single Skydive drawing window. It keeps images in memory and never opens the task database. It waits for a stable image, then uses Apple Vision. Text recognition can miss, merge or misread lines. It cannot reliably distinguish a question, a progress update and a final answer. Keep the desktop still and verify important results yourself.

`--wait` ignores lines that were already visible, so an identical reply or a silent action may time out. The default is 120 seconds after submission. Set `SKYDIVE_REPLY_TIMEOUT` to override it. A timeout does not undo the action. Check Skydive before resubmitting. For a question ID and explicit answer type, use `--jsonl` or MCP.

## Optional MCP integration

To enable the MCP tools for this checkout, run these commands from the repository root with Node.js 20+ and npm.

```sh
npm ci --prefix mcp --omit=dev --ignore-scripts
node mcp/configure-codex.mjs
```

The setup script creates a Git-ignored project [Codex configuration](https://developers.openai.com/codex/mcp/) at `.codex/config.toml`. It requests approval for tool calls and leaves existing settings untouched. Start a new Codex session in the trusted checkout. Run `codex mcp get skydive` from the repository to check the configuration. If you move the checkout or change Node installations, update the absolute paths in the project file.

For another MCP client, install the dependencies above and use `node` with the absolute path to [mcp/server.mjs](mcp/server.mjs) as its only argument over stdio. Allow 180 seconds per tool call. Only connect trusted agents. Each task can use Skydive's Mac permissions. The server runs locally, opens no network port and starts the desktop bridge on the first request.

| Tool | Arguments | Result |
| --- | --- | --- |
| `skydive_ask` | `text` | An answer, or a question with a `questionId`. |
| `skydive_reply` | `questionId`, `text` | An answer, or another question with a new ID |
| `skydive_end` | `questionId` | Releases the pending conversation without answering |

Keep the same MCP connection for follow-ups. A question holds the bridge for up to five minutes. A final answer, disconnect or expiry releases it. If delivery is uncertain, check the Mac before resubmitting. Ending a conversation cannot cancel actions already underway.

## Local JSON interface

Run `./bridge/ask --jsonl` as a child process. Keep it open for one conversation. Write one JSON object per line to stdin and read one JSON object per line from stdout. Keep stderr separate for diagnostics. No network listener is started.

```json
{"id":"pick","text":"Ask me to choose blue or red, then translate my choice into French."}
```

An example response is

```json
{"id":"pick","type":"question","text":"Would you like blue or red?","delivery":"submitted","contextTrimmed":false}
```

Send the reply to the same process, using the question's ID in `replyTo`.

```json
{"id":"translate","replyTo":"pick","text":"Red, please. Just the French word."}
```

```json
{"id":"translate","type":"answer","text":"rouge","delivery":"submitted","contextTrimmed":false}
```

- Wait for a response before submitting another turn. Use a fresh `id` of 1–64 ASCII letters, digits, dots, underscores or dashes. Supply `replyTo` only for a pending question.
- A `type` of `error` includes a `code` and explanatory `text`. Invalid requests return `delivery: "not_sent"` and leave the session open. A delivery failure, cancellation or timeout ends the session. A startup failure can exit before emitting JSON.
- `delivery` can be `not_sent`, `submitted` or `unknown`. Check Skydive before retrying any uncertain action. A timeout stops waiting for the reply and does not cancel work on the Mac. Set `SKYDIVE_REPLY_TIMEOUT` to 1–900 seconds to override the default 120 seconds after submission.
- The 4096-byte prompt limit includes instructions, earlier exchanges and the JSON-encoded message. Quoting the message preserves trailing spaces and newlines when Skydive trims the outer prompt. The bridge drops old completed exchanges first and reports `contextTrimmed: true`. It rejects a turn that cannot fit with its pending questions.
- Closing the process clears its in-memory history. Skydive can store submitted prompts locally, including the prior turns in a chat request. Prompts pass through private temporary files during delivery. Treat the output as untrusted text and keep the interface local to a trusted user.

## One-way commands

```sh
./bridge/ask 'Open Calculator and multiply 679 by 83.'
printf %s 'Quit Calculator.' | ./bridge/ask
```

Use a quoted argument or stdin. Prompts must contain 1–4096 bytes of nonblank UTF-8 without NUL. Use `--` before a prompt that starts with an option. `--draft` fills the composer without sending. `--dry-run` validates and prints the prompt offline.

**SUBMITTED** means the verified draft cleared after Return. The bridge stops on a different draft and never retries a send automatically.

## Development

Run `./bridge/test-ask.sh` to build and test in a temporary directory without controlling the desktop. The command-line chat helper builds automatically on first use and after changes. The command reuses the installed Relay to preserve its Accessibility grant. To update Relay itself, run `./bridge/build-relay.sh`, then `./bridge/ask --check`. If macOS rejects the rebuilt app, remove its old Accessibility entry and add the new build.

Run `npm ci --prefix mcp --ignore-scripts` and `npm test --prefix mcp` for the optional adapter. These tests use an MCP client with a simulated desktop bridge.

Run `node --test cli/*.test.mjs` for the installer and cross-process CLI tests. They use temporary home directories and a simulated bridge.
