# Chat and sessions

## Start a session and choose settings

- Sessions belong to the whole app: every window's sidebar lists the same sessions, and any window can show any of them. Each window has its own selection and its own startup in progress. The [repository list](worktrees.md#repository-list) in the sidebar is also shared by all windows.
- Selecting a worktree row, or its **+** button, shows the setup screen for that worktree. The setup screen has a composer: type the first message, choose Codex or Claude Code and the model and effort below it, and send. Sending starts the CLI in the [selected worktree](worktrees.md), or in a [new worktree](worktrees.md#create-a-worktree) when **New Worktree** is selected, and sends the message as the session's first request. If Quetzal cannot find the CLI, it asks for the executable before anything else; canceling leaves the message in the composer.
- While starting, a row in the setup screen shows the current step ("Naming the worktree…" and "Creating \<branch\>…" for a new worktree, then "Starting \<provider\>…") and **Cancel**. The composer, status line, and sidebar are disabled and the message stays in the composer. **Cancel** and closing the window stop startup and keep the message. If startup fails, the message stays in the composer and the reason appears in red below the worktree. When a failed or canceled startup had created a branch, the row shows "Removing \<branch\>…" without **Cancel** until Quetzal has [removed it](worktrees.md#clean-up-after-a-failed-or-canceled-start). When the CLI has accepted the request, the session is added at the bottom of its worktree's sessions and selected, and the chat view shows the message as the first user message. A session that fails or is canceled before then isn't listed.
- **Settings** saves the default model and effort for each provider. Edits on the setup screen apply to the next session started with that provider. Blank or whitespace-only values defer to the CLI defaults. The model used for naming sessions is set separately in the **Naming** section, and the [folder for new worktrees](worktrees.md#where-new-worktrees-go) in the **Worktrees** section.

## Sessions in the sidebar

- Each worktree row lists its sessions below it, in the saved order. A worktree with sessions has a disclosure control and starts expanded; whether it is expanded is shared by every window and isn't saved. A worktree without sessions has no disclosure control and nothing below it. There is no "New Session" row.
- A session row shows the [session name](work-naming.md), or the provider name until the name is generated, truncated at the end. Its trailing edge shows the state of its CLI: a small progress indicator while a request is being sent, runs, is interrupted, or the session is resuming; `hand.raised.fill` while an approval waits (this takes precedence); `bolt.slash` after the CLI disconnected; nothing when idle or closed.
- Selecting a session row shows its conversation. Switching between sessions and worktrees never asks to end a session. A session that is left keeps running in the background and keeps updating its row; selecting it again shows the streaming conversation and any approval card.
- Drag a session row onto another session row of the same worktree to move it before that row, or onto its worktree row to move it to the bottom. Sessions can't be dragged to another worktree. The order is saved.
- **Close Session** in a session row's context menu stops its CLI and keeps the row. The conversation is read again from the CLI the next time the session is shown, and sending a message resumes it. Quetzal asks "Close “\<name\>”?" first only while the session runs a request or waits for approval; it closes idle and disconnected sessions at once. **Close Session** is disabled for a closed session. Text typed in the composer stays.
- A session whose worktree is no longer listed, is unavailable, or belongs to a repository that isn't open is hidden. Its CLI keeps running until it is closed, its repository is [removed from the sidebar](worktrees.md#repository-list), or Quetzal quits, and its index entry stays.

## Save and resume sessions

- Quetzal saves a session index in `~/Library/Application Support/<bundle ID>/Sessions.json`: for each session, the Codex thread ID or Claude Code session ID, the provider, the worktree folder, the name, and its position. It doesn't save messages, the model, the effort, or the CLI executable. The index is written when a session is added, named, or moved.
- If the index can't be read, Quetzal starts with no sessions and leaves the file in place; it moves the file to `Sessions.unreadable.json` the first time it writes a new index. Entries that can't be read are skipped and dropped at the next write. Errors reading or writing the index aren't shown.
- After Quetzal reopens, saved sessions are closed: their CLI isn't running. Selecting a closed session reads its history from the CLI, showing "Loading history…" meanwhile, without resuming the conversation. For Codex this starts `app-server` only to read. If the history can't be read, the chat shows "History Unavailable" with the reason in place of the messages. **Send** is disabled while the history loads.
- Sending a message in a closed or disconnected session starts the CLI again on the same conversation in the session's worktree, shows "Resuming…", and then sends the message. The composer and **Send** are disabled while resuming. If Quetzal can't find the CLI it asks for the executable; canceling changes nothing. If resuming fails, the message returns to the composer, the reason appears in red above it, and the session stays closed or disconnected.
- A restored session starts with the default model and effort from **Settings** for its provider, which can be changed before sending. A session started or resumed while Quetzal runs keeps its own settings.

## Compose messages and read the conversation

- The header shows the session name and worktree path. Until the [session name](work-naming.md) is generated from the first message, the header shows the provider name. The user's name and messages are right-aligned. Agent responses and session notices are left-aligned. Agent responses appear as they stream in.
- When the composer is ready, **Send** appears to its right. Click the button or press ⌘Return to send. Blank or whitespace-only messages cannot be sent. If sending fails before the request starts, Quetzal restores the message to the composer.
- While sending, running, or interrupting a request, **Interrupt** appears in the same position. The button is enabled when a request is running and Quetzal can identify it. Once the request ends, the composer accepts the next message. Failed and interrupted requests produce a notice in the conversation.

## Approve requests and handle disconnects

- Each approval request from the CLI appears in its own card below the conversation. The card shows the operation and any targets or reasons provided by the CLI. Use **Allow** or **Decline** to respond. **Allow** is disabled when required details are missing. If the details change after the card is displayed, the user must review the updated request before allowing it.
- If the CLI disconnects, Quetzal adds the reason to the end of the conversation as a session notice, removes the approval cards, and keeps the composer and its text. Above the composer it says "The CLI disconnected. Sending a message resumes this session." Sending a message [resumes the session](#save-and-resume-sessions).

## Quit

- Quitting while any session runs a request or waits for approval asks "Quit Quetzal?" first, saying how many sessions that is. **Quit** stops them; **Cancel** keeps Quetzal open. Startups in progress don't count. It also asks while a command is running in a [terminal](terminal.md), saying how many terminals that is. **Quit** ends those commands.
- Quetzal stops every running CLI and ends every terminal's shell, and waits for them to exit before quitting, whether or not it asked. It waits only a few seconds for a shell that [can't be killed](terminal.md#lifetime).

See [ChatSession.swift](../Quetzal/ChatSession.swift), [ChatView.swift](../Quetzal/ChatView.swift), [SessionStore.swift](../Quetzal/SessionStore.swift), [SessionIndex.swift](../Quetzal/SessionIndex.swift), [WorktreeSidebar.swift](../Quetzal/WorktreeSidebar.swift), and [ModelSettings.swift](../Quetzal/ModelSettings.swift).
