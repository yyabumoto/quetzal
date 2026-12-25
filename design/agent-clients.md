# CLI integration

Quetzal launches one CLI child process per session and exchanges newline-delimited JSON over standard input and output. It converts responses, approval requests, and completion messages into the common events used by the [chat session](chat-sessions.md). Canceling startup, Close Session, removing the session's repository from the sidebar, and quitting close the connection and stop its child process. Closing a window doesn't stop sessions that have started. Events from a closed connection cannot change the state of a new or resumed connection.

The CLI's working directory is the selected worktree or, outside Git, the selected folder. Below, "worktree" includes that folder.

## Codex

- Quetzal launches `codex app-server --stdio`. After initialization, it calls `thread/start` with the selected worktree as `cwd` and verifies that the returned `cwd` matches.
- Quetzal passes the model when starting the thread and the effort with each `turn/start`. It uses `turn/interrupt` to request interruption and `turn/completed` to determine when the turn ends.
- To show a saved session's history, Quetzal starts `app-server` only to call `thread/read` with `includeTurns: true`, and stops it once the reply arrives or after 20 seconds. It shows user messages (their text inputs), agent messages, and a notice for each failed or interrupted turn, as in a live conversation. In `codex-cli` 0.171.0, `includeTurns` is deprecated for paginated threads, which `thread/start` creates, and reading sends a `deprecationNotice` notification; reading still works.
- To resume a session, Quetzal calls `thread/resume` with the saved thread ID, the worktree as `cwd`, the model and effort, and `excludeTurns: true`, and verifies that the returned `cwd` matches the worktree.
- Quetzal handles approvals for command execution, terminal input, file changes, and turn-scoped permissions. It tracks approvals by request ID and matches file-change targets by thread, turn, and item. If the targets arrive later, it updates the corresponding card. If a command approval includes a network destination, the card shows its protocol and host.

## Claude Code

- Quetzal launches `claude` in `stream-json` mode and passes the model and effort as startup arguments. It initializes and interrupts the session with control messages. It checks the working directory and session ID reported in the initialization event. The startup timeout is suspended while a reported SessionStart hook is running.
- To resume a session, Quetzal launches `claude` with `--resume <session-id>` instead of `--session-id`, and checks that the initialization event reports the same session ID and the worktree.
- To show a saved session's history, Quetzal reads the session file the CLI keeps in `$CLAUDE_CONFIG_DIR/projects/` (`~/.claude/projects/` by default), in the folder named after the worktree's real path with every character other than an ASCII letter or digit replaced by `-` (matched by its first 200 characters when longer), or in any project folder if it isn't there. It shows the text of `user` and `assistant` lines, joining the text blocks of one response, and skips sidechain, meta, tool-result-only, and synthetic lines. Responses that contain only thinking or tool calls are left out. The file format is internal to the CLI: if no messages can be read, or none of the responses has text and any of them has an unknown format, the history is shown as unavailable and sending still resumes the session.
- Quetzal displays incremental and final text in the conversation and uses `result` to determine when the turn ends. It reads tool approval requests from the CLI’s standard output and writes a decision for each request to its standard input. If the CLI cancels a request, Quetzal removes its card.
- At initialization, Quetzal passes instructions read from eligible `CLAUDE.md` and `.claude/CLAUDE.md` files in the selected worktree. It follows links to instruction files within the worktree.
- The CLI loads user settings. Quetzal also forwards `permissions.deny` and `permissions.ask` from the worktree's `.claude/settings.json` and `.claude/settings.local.json`. When either settings file or `.mcp.json` exists, the chat explains which project settings apply.

See [CodexClient.swift](../Quetzal/CodexClient.swift), [ClaudeCodeClient.swift](../Quetzal/ClaudeCodeClient.swift), [ClaudeCodeProtocol.swift](../Quetzal/ClaudeCodeProtocol.swift), [ClaudeTranscript.swift](../Quetzal/ClaudeTranscript.swift), and [AgentProtocol.swift](../Quetzal/AgentProtocol.swift).
