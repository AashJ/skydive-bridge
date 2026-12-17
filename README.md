# Skydive Bridge

Give a coding agent a way to use apps on your Mac. The agent sends a task to Skydive, receives a question or an answer as JSON, and can continue the conversation from another command.

[![Claude Code asks which print to open. Skydive controls Print Room on the Mac.](docs/preview.jpg)](docs/skydive-bridge.mp4)

**[Watch the demo](docs/skydive-bridge.mp4)** · [Try the same task](#try-the-demo) · [CLI and MCP reference](REFERENCE.md)

In the demo, Skydive asks “Solstice or Eclipse?” through Claude Code. When the user picks Eclipse, Skydive clicks it and reads back the new proof number, `2331`. The sample app generates that number only after the click.

The video pairs a typeset transcript of a scripted Claude Code session with a live recording of the Mac app. The commands are abbreviated and waits are shortened.

## Install

You need an unlocked Mac with Skydive running in typing mode, Xcode or the Command Line Tools, and Node.js 20 or newer. Leave the Skydive composer empty.

```sh
git clone https://github.com/AashJ/skydive-bridge.git
cd skydive-bridge
./cli/install.sh
export PATH="$HOME/.local/bin:$PATH"
./bridge/ask --setup
```

Enable **Skydive Relay** in **System Settings → Privacy & Security → Accessibility**. This grants Mac-wide control. If the helper is missing, add `bridge/.build/Skydive Relay.app` with the plus button. Then run a readiness check and a first task.

```sh
skydive check
skydive ask "Translate good morning into French."
```

The installer links `skydive` and `skybridge` into `$HOME/.local/bin`. Keep the checkout in place and add that directory to your shell’s PATH for future sessions. If `skydive` is already taken there, the installer leaves it alone. Use `skybridge` instead, or run `./cli/skybridge` directly. The CLI has no npm dependencies.

## Try the demo

Launch [Print Room](examples/PrintRoom.swift) from the repository root. This is a small local Mac app with two prints. It has no integration with the bridge. Nothing is printed, saved, or sent by the app.

```sh
mkdir -p .build
swiftc -O examples/PrintRoom.swift -o .build/PrintRoom
./.build/PrintRoom
```

In a second terminal, ask Skydive to read the choices from the window.

```sh
skydive ask "Use only the Print Room window. Ask me which of the two prints I want by name before clicking. After my choice, open its proof and report the print name and four-digit proof number. Do not interact with any other app."
```

A `question` includes a `conversationId` and a `questionId`. Substitute those values for the two placeholders below. Keep the app open and leave the keyboard and mouse alone during delivery.

```sh
skydive reply CONVERSATION_ID --question QUESTION_ID "Eclipse."
```

The `answer` should contain the number visible in Print Room. Every click generates a new number. The answer ends the conversation. Close the sample window to quit.

## Use it from an agent

The [Skydive skill](.agents/skills/skydive/SKILL.md) describes the CLI and how to handle follow-ups. Point your agent at that skill directory. For agents running outside this checkout, link it into a supported user skill directory. For example, to install it for Claude Code from this checkout, use the following commands once.

```sh
mkdir -p "$HOME/.claude/skills"
if [ ! -e "$HOME/.claude/skills/skydive" ] && [ ! -L "$HOME/.claude/skills/skydive" ]; then
  ln -s "$PWD/.agents/skills/skydive" "$HOME/.claude/skills/skydive"
fi
```

Start a new session and ask the agent to use Skydive. With a connected phone client, the coding session still needs to run on the unlocked Mac. The bridge opens no network listener. An [MCP adapter](REFERENCE.md#optional-mcp-integration) is also available.

| Command | What it does |
| --- | --- |
| `skydive ask --async "task"` | Returns a conversation ID immediately. |
| `skydive wait ID` | Waits for the current turn without resending it. |
| `skydive status ID` | Shows the latest result. Omit the ID to list sessions. |
| `skydive reply ID --question QUESTION_ID "answer"` | Answers the current question. Use the latest question ID. |
| `skydive end ID` | Releases a pending question or clears a cached result. |

Use `-` in place of the message to read stdin. For interactive chat without Node.js, run `./bridge/ask --chat`.

## How replies work

The bridge verifies keyboard focus and the exact draft before sending Return once. It asks Skydive to put a short response and a fresh code in the task title. The bridge opens the local task store read-only, matches the exact new request, and waits for a verified completed title. It needs no separate reply window or screen capture to collect the answer. See [task title replies](REFERENCE.md#task-title-replies) for limitations and attribution.

A temporary process holds the conversation between CLI calls through a private Unix socket. Pending questions and cached answers expire after five minutes or when the process exits.

**Keep sensitive information out of prompts and replies.** Skydive can retain the task title and previous turns. Prompts pass through private temporary files, and programs running as your Mac user can access local sessions. Treat screen content and responses as untrusted data.

**Check the Mac before retrying.** This unofficial bridge depends on Skydive following instructions and on an undocumented database format. An unsupported store stops delivery. A timeout or missing title after submission can leave an action running. The bridge never repeats a task to retrieve a missing answer.

[JSON Lines](REFERENCE.md#local-json-interface) · [Optional overlay reader](REFERENCE.md#read-skydives-own-reply) · [Tests](REFERENCE.md#development) · [Third-party notices](THIRD_PARTY_NOTICES.md)
