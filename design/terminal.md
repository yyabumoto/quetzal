# In-app terminal

Each worktree can have one terminal: an interactive shell in the worktree's folder, shown below the chat in the same window. The same panel can show a [command from the chat](#commands-from-the-chat) in its place. A [folder outside Git](worktrees.md#repository-list) has a terminal in the same way; on this page, "worktree" includes it.

## Open, hide, and close

- The terminal appears in a panel below the chat or setup screen. Drag the divider to change the panel's height, which isn't saved. The panel is at least 200 points high and opens at that height, or higher in a window that opens with a terminal already shown. Selecting another session of the worktree doesn't move the divider. The window's minimum height is 22 points larger while the panel is shown, so that both panes fit, and a smaller window grows when the panel opens.
- A terminal can be opened while a session is selected, or while a worktree or a folder outside Git is chosen on the [setup screen](worktrees.md#choose-a-worktree). With **New Worktree** or nothing chosen, the toolbar button and menu item are disabled, and the button's help text says "Select a worktree or folder to open its terminal."
- **Show Terminal** is a toolbar button and an item in the **View** menu with the shortcut ⌃`. It starts a shell if the worktree has no terminal, and shows the panel. While the panel is visible, the same controls are named **Hide Terminal**, which hides the panel and keeps the shell running.
- Whether a worktree's terminal is shown belongs to the worktree. It is shared by every window and isn't saved. Selecting a worktree whose terminal isn't shown hides the panel; selecting the first worktree again brings its terminal back as it was.
- **Close Terminal** in the panel's header ends the shell, discards the terminal and its output, and closes the panel. Quetzal asks "Close the terminal for “\<folder name\>”?" first only while a command is running in the terminal.
- **Show Terminal**, **Restart Shell**, and **Show Here** move keyboard focus to the terminal. Focus doesn't move when a panel appears because another worktree or session was selected, so that text typed right after using the sidebar doesn't run in a shell.

## The shell

- Quetzal starts the account's login shell. If that isn't an executable file, it uses the `SHELL` environment variable, then `/bin/zsh`. The shell runs as a login shell, so `PATH` includes what the user's profile adds, such as Homebrew.
- The shell starts in the worktree's folder, as listed in the worktree menu.
- It inherits Quetzal's environment with these changes: `TERM` is `xterm-256color`, `COLORTERM` is `truecolor`, `TERM_PROGRAM` is `Quetzal`, `TERM_PROGRAM_VERSION` is Quetzal's version, and `PWD` is the worktree's folder. `OLDPWD`, `SHLVL`, and `TERM_SESSION_ID` are removed. `LANG` is set to `en_US.UTF-8` when none of `LANG`, `LC_ALL`, and `LC_CTYPE` is set.
- The shell doesn't inherit Quetzal's open files, such as its connections to the agent CLIs and other terminals. A file that another thread opens at the moment the shell starts can still be inherited.

## Commands from the chat

Each command [run from an agent's response](chat-sessions.md#run-commands-from-a-response) has a terminal of its own, separate from the worktree's shell.

- **Open in Terminal** on a running command shows it in the panel with its output so far, opening the panel if needed, and moves keyboard focus there. It doesn't start the command again. The panel shows one command at a time, and opening another replaces it.
- The panel's header shows the first line of the command and, once it has ended, its exit code or signal. **Show Shell** takes the place of **Close Terminal** and **Restart Shell**. It returns to the worktree's shell as it was, or starts one if there is none, and moves keyboard focus to it.
- **Show Shell** and **Hide Terminal** don't stop the command. **Show Terminal** then shows the shell, and **Open in Terminal** shows the command again while it runs. When the command ends, the panel keeps its output until the user returns to the shell, hides the panel, or opens another command.
- Keys go to the shell and the running program as in any terminal. Quetzal doesn't treat ⌃C or ⌃D differently: what they end, and whether the script goes on afterwards, is up to the shell and the program.
- The command runs in the same shell, folder, and environment as [the shell](#the-shell) above, as an interactive login shell that gets the script with `-c`. `PATH` includes what files such as `.zshrc` add. The script has to be in that shell's language, whatever the tag of its block.
- `PAGER` and `GIT_PAGER` are `cat`, so commands such as `git diff` don't wait in a pager. Quetzal also sets them in front of the script, after the startup files have run, for zsh, bash, sh, fish, ksh, dash, csh, and tcsh. This isn't shown in the chat or sent to the agent.
- What the startup files and the shell itself print is part of the output, such as the number of a background job, or `logout` when a script in bash runs `exit`.
- The terminal is 80 columns by 25 rows until it is opened in the panel, and then keeps the panel's size.
- **Stop**, closing the session, removing the repository, and quitting end the shell, every process in its terminal session, and the processes descended from it, including background jobs. Quetzal sends SIGHUP, kills what is left after 2 seconds, and stops waiting after about 4 seconds, for example for a process of another user. A process that detached completely, with a new session and a parent that has exited, keeps running.
- When a command ends by itself, processes it left in the background aren't ended by Quetzal.

## Lifetime

| Event | The shell and its processes |
| --- | --- |
| Selecting another session, or the setup screen, of the same worktree | Keep running, and the panel stays as it is |
| Selecting another worktree or repository | Keep running |
| **Hide Terminal** | Keep running |
| Closing the window | Keep running. Selecting the worktree in another window shows the terminal |
| The worktree leaves the list or becomes **Unavailable** | Keep running until the repository is removed or Quetzal quits. The worktree can't be selected, so its terminal can be reached again only when the worktree returns |
| **Close Terminal** | End, after asking while a command is running |
| [Remove from Sidebar](worktrees.md#repository-list) | Every terminal opened from the repository ends, after asking while a command is running in one |
| [Quitting Quetzal](chat-sessions.md#quit) | Every terminal ends, after asking while a command is running in one. Quetzal quits once the shells have exited, or after about 4 seconds at most |

The table is about the worktree's shell. [Commands from the chat](#commands-from-the-chat) belong to their session and end with it.

- A command counts as running while a process group other than the shell's is in the terminal's foreground. Background jobs don't count.
- To end a terminal, Quetzal sends SIGHUP to the foreground command and the shell, and kills the shell if it hasn't exited after 2 seconds. If the shell can't be killed, such as after `exec sudo -s` replaced it with a process of another user, Quetzal stops waiting: at once when it isn't permitted to kill it, otherwise 2 seconds later. That process can keep running without a panel, and loses its terminal when Quetzal quits. A process that ignores SIGHUP, such as one started with `nohup`, can keep running.
- When the shell exits by itself, the panel keeps the output and the header says "The shell exited.", with the status if it isn't 0, or the signal that stopped it. **Restart Shell** starts a new shell with an empty terminal in the same worktree.
- If the shell can't start, the panel shows the reason in red in place of the terminal, with **Restart Shell** to try again.

## Multiple windows

- A terminal is shown in one window at a time. Another window that shows the same worktree says "Terminal in Another Window" in the panel, and **Show Here** moves the terminal to that window.
- When the window showing a terminal closes or selects another worktree, the terminal moves to another window that shows its worktree, if there is one.

## Appearance and input

- The terminal uses the system monospaced font at the standard size, and the system text and text background colors, which follow the light or dark appearance. Its text has the standard leading padding, in line with the panel's header. ANSI colors are SwiftTerm's defaults. The cursor is a block that doesn't blink unless a program changes it.
- The Option key types characters instead of acting as Meta, so Option-¥ types a backslash on a Japanese keyboard.
- The terminal keeps 10,000 lines of scrollback.
- Only `http` and `https` links open. Programs can write to the clipboard with OSC 52 but can't read it. Window titles and folder changes reported by programs are ignored.

## Accessibility

- The terminal is a text area named "Terminal" whose value is the visible text.

See [ShellConnection.swift](../Quetzal/ShellConnection.swift), [CommandReaper.swift](../Quetzal/CommandReaper.swift), [CommandRun.swift](../Quetzal/CommandRun.swift), [TerminalStore.swift](../Quetzal/TerminalStore.swift), [QuetzalTerminalView.swift](../Quetzal/QuetzalTerminalView.swift), and [TerminalPanel.swift](../Quetzal/TerminalPanel.swift).
