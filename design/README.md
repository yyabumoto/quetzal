# Quetzal specifications

| Specification | Scope |
| --- | --- |
| [Repositories and worktrees](worktrees.md) | The list of repositories and folders outside Git in the sidebar, telling them apart, choosing a folder and worktree on the setup screen, creating a new worktree, where new worktrees go and the setting for it, validating it before launch, and switching worktrees and sessions |
| [Chat and sessions](chat-sessions.md) | Starting sessions from the first message, listing, switching, saving, and resuming sessions, composing messages, conversation history, approvals, quitting, and settings |
| [In-app terminal](terminal.md) | Opening a shell in a worktree below the chat, how long it runs, showing it in several windows, and its appearance and input |
| [Session, worktree, and branch names](work-naming.md) | Generating names from the first message, Settings for the naming model, fallback names, and avoiding existing names |
| [CLI integration](agent-clients.md) | Codex and Claude Code connections, protocols, and project settings |
| [Command registry and keymaps](commands.md) | Command contributions, scene-scoped dispatch, and keyboard event routing |
| [Plugins](plugins.md) | Loading and running Lua plugins that add commands and keys: the plugin API, error alerts, the list in Settings, decisions and their reasons, prototype results, and the parts that aren't implemented yet |
| [Updates](updates.md) | Checking for new releases and installing them in the app, the setting for automatic checks, the key that updates are signed with, and what released copies depend on |
| [macOS support and builds](macos-build.md) | Minimum supported macOS version, Xcode project, and CI build coverage |
| [UI style guide](styleguide.md) | Controls, text and color, states, actions, and layout for SwiftUI views, and how to review UI against an issue |

Record user-visible behavior, expectations for external CLIs, and design decisions that should hold as the implementation changes. When a specification changes, update its page in the same PR as the implementation. If a new feature has no relevant page, add one and link it here.
