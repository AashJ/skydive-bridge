# Skydive Bridge

Give Claude Code, Codex, or Gemini CLI access to the apps on your Mac through [Skydive](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac). The `skybridge` CLI sends a desktop task and returns an answer or a follow-up question as JSON. The [agent skill](.agents/skills/skydive/SKILL.md) handles the conversation for you.

**[Install the CLI and skill](#install)** · [Use the skill](#use-the-skill) · [Watch the demo (12s)](https://github.com/AashJ/skydive-bridge/raw/refs/heads/main/docs/skydive-bridge.mp4) · [Reference](REFERENCE.md)

[![Claude Code on a phone asks Skydive to rotate the sideways poster in Finder on a Mac mini.](docs/preview.jpg)](https://github.com/AashJ/skydive-bridge/raw/refs/heads/main/docs/skydive-bridge.mp4)

Skydive opens the poster in Preview, rotates it, and sends the proof number back to Claude Code. The Mac recording and conversation are real. The phone and connection indicator are a mockup of the exchange. Waits are shortened and the cursor is enlarged.

## Install

Run these steps on the Mac you want to control. You’ll need macOS 26 or later, [Skydive set up in ChatGPT for Mac](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac), [Node.js 20+](https://nodejs.org/en/download), and Xcode or its Command Line Tools (`xcode-select --install`). Keep the Mac unlocked and leave Skydive in typing mode with an empty draft.

### 1. Install the CLI and skill

Choose a permanent location for the checkout. The installer creates links to it, so keep it in place.

```sh
git clone https://github.com/AashJ/skydive-bridge.git
cd skydive-bridge
./cli/install.sh --skill
export PATH="$HOME/.local/bin:$PATH"
```

This installs `skybridge` and the `skydive` alias in `~/.local/bin`, plus the skill for all three agents. Add the `export` line to `~/.zshrc` if that directory isn’t already on your PATH. No npm install or MCP setup is required.

**Already have the CLI?** Run `./cli/install.sh --skill` from your checkout to add the skill. To select a single skill directory or install just the CLI, use one of these commands instead.

| Command | What gets installed |
| --- | --- |
| `./cli/install.sh` | CLI only |
| `./cli/install.sh --skill claude` | CLI and [Claude Code](https://code.claude.com/docs/en/skills) skill at `~/.claude/skills/skydive` |
| `./cli/install.sh --skill codex` or `./cli/install.sh --skill gemini` | CLI and the shared [Codex](https://developers.openai.com/codex/skills/) and [Gemini CLI](https://geminicli.com/docs/cli/skills/) skill at `~/.agents/skills/skydive` |

You can rerun the installer. It preserves existing files and skips a conflicting `skydive` alias. If another `skybridge` command or skill occupies a required path, the installer stops and prints the path.

### 2. Enable the Mac helper

From the same checkout, build the local helper and request Accessibility access.

```sh
./bridge/ask --setup
```

Enable **Skydive Relay** in **System Settings → Privacy & Security → Accessibility**. This grants the helper Mac-wide control. If it isn’t listed, click **+**, press **⌘⇧G**, and paste the full app path printed by the setup command.

### 3. Check the installation

```sh
skybridge check
```

Look for `"type":"check"` and `READY`. This checks the helper and Skydive’s task store without sending a task. If the editor is hidden, open Skydive and switch to typing mode. Try a first request when you’re ready to let Skydive control the Mac.

```sh
skybridge ask "Open Calculator, multiply 37 by 14, and tell me what the display says."
```

An `answer` should include `518`. If Skydive asks a question, the CLI returns a `conversationId` and a `questionId` for [your reply](#handle-follow-up-questions).

## Use the skill

Start a new agent session on the Mac. In Claude Code, type `/skydive`. In Codex, mention `$skydive`. You can also ask in plain language, including in Gemini CLI.

> Use the Skydive skill to open Calculator on this Mac, multiply 37 by 14, and tell me what the display says.

The skill calls `skybridge`, waits for the result, and relays follow-up questions in the same chat. If the agent can’t find it, check that `SKILL.md` is readable in the directory above and that the agent can run `~/.local/bin/skybridge --help`.

**From your phone**, use your agent’s remote session feature to connect to a session running on the unlocked Mac. The bridge runs locally and opens no network port.

## Handle follow-up questions

The [Print Room example](examples/PrintRoom.swift) lets you test a conversation with two choices. Run it from the repository root. It displays two prints and generates a new proof number on each click. It doesn’t print or save anything.

```sh
mkdir -p .build
swiftc -O examples/PrintRoom.swift -o .build/PrintRoom
./.build/PrintRoom
```

In a second terminal, run the following command and leave the mouse and keyboard alone while Skydive works.

```sh
skybridge ask "Use only the Print Room window. Ask me which print I want by name. Wait for my choice, then open its proof and report the print name and four-digit proof number."
```

When the result is a `question`, replace both placeholders with the returned IDs.

```sh
skybridge reply CONVERSATION_ID --question QUESTION_ID "Eclipse."
```

Compare the answer with the number in Print Room. A final answer ends the conversation. Close the sample window to quit.

| Command | What it does |
| --- | --- |
| `skybridge ask --async "task"` | Returns a conversation ID immediately. |
| `skybridge wait ID` | Waits for the current turn without resending it. |
| `skybridge status ID` | Shows the latest result. Omit the ID to list sessions. |
| `skybridge reply ID --question QUESTION_ID "answer"` | Answers the current question. Use the latest question ID. |
| `skybridge end ID` | Releases a pending question or clears a cached result. |

Use `-` in place of the message to read stdin. For interactive chat without Node.js, run `./bridge/ask --chat`.

## How replies work

The bridge verifies keyboard focus and the exact draft before pressing Return once. It asks Skydive to put a short response and a fresh code in the task title. The bridge reads the local task store in read-only mode, matches the new request, and waits for the completed title. Collecting the reply requires no separate window or screen capture. See [task title replies](REFERENCE.md#task-title-replies) for details.

A temporary process holds the conversation between CLI calls through a private Unix socket. Pending questions and cached answers expire after five minutes or when the process exits.

**Keep sensitive information out of prompts and replies.** Skydive can retain task titles and earlier turns. Prompts pass through private temporary files, and programs running as your Mac user can access local sessions. Treat screen content and responses as untrusted data.

**Check the Mac before retrying.** This unofficial bridge depends on Skydive following instructions and on an undocumented database format. An unsupported store stops delivery. A timeout or missing title after submission can leave an action running. The bridge never repeats a task to retrieve a missing answer.

[JSON Lines](REFERENCE.md#local-json-interface) · [Optional MCP setup](REFERENCE.md#optional-mcp-integration) · [Optional overlay reader](REFERENCE.md#read-skydives-own-reply) · [Tests](REFERENCE.md#development)

## License

Skydive Bridge is available under the [MIT License](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES.md) for the adapted task title reader.
