# Repositories and worktrees

## Repository list

- The sidebar lists repositories. The list belongs to the whole app: every window's sidebar shows the same repositories in the same order, with the same sections collapsed.
- Each repository is a collapsible section titled with its folder name. Its header's disclosure control collapses the section to the header alone. While its worktrees load, the section shows "Loading worktrees…" with a progress indicator. Before any repository is listed, the sidebar shows an empty state with **Open Repository…**.
- **Open Repository…** stays at the bottom of the sidebar and works during a session. It adds the chosen folder at the bottom of the list, expanded, and the window that opened it selects its **New Worktree** once its worktrees load. The selection is skipped if the window selects something else or opens another repository before the load finishes, or if a session is starting in it.
- A repository is added only once. Choosing a listed folder again, or another worktree folder of a listed repository (compared by the shared Git directory), expands the listed section, reads its worktrees again from its own folder, and selects its **New Worktree**. When the listed folder couldn't confirm the main worktree and the chosen folder does, as when following the sidebar's advice to open the main worktree's folder directly, the section switches to the chosen folder instead, keeping its place in the list. The listed worktrees stay visible until the new list arrives. Repositories that were saved before and turn out to be the same repository both stay listed.
- Drag a section header onto another section's header to move it before that section, or onto the area around **Open Repository…** to move it to the bottom.
- **Remove from Sidebar** in a section header's context menu removes the repository from the list. The folder, its worktrees, and its branches are not changed, except that a startup stopped this way still [removes the branch and worktree it created](#clean-up-after-a-failed-or-canceled-start). If a window is starting a session in that repository (including a startup that is removing what it created), or a session whose CLI was started or resumed from it is still running (including a disconnected one, and one hidden because its worktree left the list), or a session runs a [command](chat-sessions.md#run-commands-from-a-response) started from it, or a command is running in a [terminal](terminal.md) opened from it, Quetzal first asks "Remove “\<folder name\>” from the sidebar?" and says that removing stops those sessions, that they return with their history when the repository is opened again, and that the folder isn't changed except for that cleanup. If commands run in those sessions, it also says that they are stopped. If the repository has terminals, it also says that removing closes them and ends any commands running in them. If a command running in a terminal is the only reason to ask, it says only that and that the folder isn't changed. **Remove**, or removing without asking, stops that startup and [closes](chat-sessions.md#sessions-in-the-sidebar) those sessions and every terminal opened from the repository. The sessions' index entries stay, so opening the repository again lists them. Windows that had selected a worktree or session in the repository return to "Select a worktree in the sidebar."
- Quetzal saves the list, its order, and each section's collapsed state, and restores them when it opens. Repositories are saved by folder path. A saved repository that can't be read stays in the list and shows the reason in red, for example "Couldn't open \<path\>: the folder no longer exists." Open the same folder again to retry, or remove it.
- Each window saves its selection, including a selected session row, and restores it when Quetzal reopens the window, once the repository has loaded. A saved session is selected when it is still listed under its worktree; otherwise the worktree is selected. If the worktree is gone or unavailable, or the repository was removed or can't be read, the window selects nothing. A window with no saved selection, such as the first window when macOS doesn't restore windows, uses the selection last made in any window, once per launch. Selecting a worktree or opening a repository in the window before the restore happens cancels it.

## Choose a worktree

- Select **Open Repository…** in the sidebar and choose a local folder. Quetzal uses Git to identify the repository and lists its worktrees by folder name and path. The section shows progress while loading and an error if loading fails. Reopen the same folder to retry a repository that can't be read, or to read the worktrees of a listed repository again.
- Select a worktree from the list. Entries Git marks as `prunable` appear as **Unavailable** and cannot be selected. The setup screen shows the full path of the selected worktree.
- A worktree with [sessions](chat-sessions.md#sessions-in-the-sidebar) lists them below its row and can be expanded and collapsed; it starts expanded. Each available worktree row has an icon-only **New Session** (`+`) button at its trailing edge.
- Opening a repository selects **New Worktree**. The setup screen shows "New Worktree" and that sending the first message creates a branch and worktree from `origin/<default-branch>`, named from the message. When `refs/remotes/origin/HEAD` isn't set, it says "origin's default branch" instead, and startup fails with a reason.
- Below "New Worktree", the **Location** row shows the [folder that will hold the new worktree](#where-new-worktrees-go) on one line, with the home folder as `~` and shortened in the middle when it doesn't fit. It follows changes in **Settings** at once, except while a session is starting, when it shows the folder that startup uses. When **New Worktree** can't start a session, the row isn't shown.
- **New Worktree** can't start a session in a bare repository, when Git can't locate the main worktree, or when the repository has no `origin` remote. The setup screen says why below "New Worktree", and **Send** is disabled with the same reason as its help text.
- Before a repository is open, the setup screen says "Open a repository in the sidebar to start a session." If validating a worktree clears the selection, it says "Select a worktree in the sidebar." **Send** is disabled in both cases.
- Opening another folder keeps the current selection until the new repository loads and its **New Worktree** is selected. Earlier list or validation results cannot overwrite a newer selection if they arrive late.

## Listing and validating worktrees

- Quetzal uses `git worktree list --porcelain -z` so that spaces and newlines in paths are preserved. For a bare repository, the list contains only linked worktrees.
- To locate the main worktree, Quetzal checks the root confirmed from the opened folder, a verified local `core.worktree` setting, and the verified first path from Git's list, in that order. When using the path from Git's list or when the location is unknown, the sidebar explains how to open the main worktree's folder directly.
- Before launch, Quetzal verifies that the selected folder is still the root of an available worktree in the same repository. It checks the resolved path and the identity of the shared Git directory against the values recorded when the list was loaded. If validation fails, Quetzal shows an error and clears the selection so the user can choose again.
- The CLI starts with the validated worktree root as its working directory. The sidebar is disabled while a session is starting, so the selection can't change during validation.

## Where new worktrees go

- By default, each repository gets its own folder, `~/.quetzal/worktrees/<host>/<owner>/<repository>`, for example `~/.quetzal/worktrees/github.com/yyabumoto/quetzal`. Git creates missing folders.
- `<host>/<owner>/<repository>` comes from the URL of `origin`, with `url.<base>.insteadOf` from the Git configuration applied:

  | `origin` | Path |
  | --- | --- |
  | `https://github.com/yyabumoto/quetzal.git` or `git@github.com:yyabumoto/quetzal.git` | `github.com/yyabumoto/quetzal` |
  | `https://gitlab.com/group/subgroup/repo.git` | `gitlab.com/group/subgroup/repo` |
  | `git@github-work:yyabumoto/quetzal.git` (an SSH host alias) | `github-work/yyabumoto/quetzal` |
  | A local path, or a URL that gives no usable host and path | `local/<main worktree's folder name>` |

- The user name, the port, and a trailing `.git` are left out. The host is lowercased, and the rest is used as written. Quetzal doesn't read the SSH configuration to resolve an alias. A URL gives no usable host and path when it is a `file://` URL or uses a remote helper (`<transport>::<address>`), when its host is missing, an IPv6 address, or has characters other than letters, digits, `.`, `_`, and `-`, or when part of its path is empty, `.`, `..`, or contains a control character.
- Clones of the same repository share the folder. When the URL of `origin` changes, worktrees created from then on use the new path.
- **Settings** has a **Worktrees** section with **Folder for New Worktrees** and its path. **Choose…** opens a folder panel that can create folders. Worktrees of every repository are then created directly in the chosen folder, as `<chosen folder>/<description>`. **Use Default** returns to the default location and is disabled while it is in use. The setting applies to the next worktree. A startup uses the folder that was set when the message was sent.
- If the chosen folder is missing or isn't a folder, startup fails with "Couldn't create the worktree: the folder \<path\> no longer exists. Choose another folder in Settings, then send again." Quetzal checks it before generating names and again right before creating the branch, so it creates no branch or worktree and doesn't create the folder again. Only a folder that disappears after the second check is created again, by Git.
- Existing worktrees stay where they are and stay listed, wherever they are. Creating a worktree doesn't change the repository's `.gitignore`.

## Create a worktree

- Sending the first message on **New Worktree** creates the worktree as `<description>` in the [folder for new worktrees](#where-new-worktrees-go) on a new branch `<type>/<description>`, using the [names generated from the message](work-naming.md). Quetzal waits for the names before creating anything.
- Quetzal reads the default branch from `refs/remotes/origin/HEAD` again when starting. If it isn't set, startup fails and suggests running `git remote set-head origin --auto`.
- Quetzal runs `git fetch origin <default-branch>` (without prompting for credentials, and for at most 30 seconds) and creates the branch from `origin/<default-branch>`. If the fetch fails or times out, Quetzal continues from the last fetched `origin/<default-branch>` and adds a notice at the top of the conversation with the reason. If `origin/<default-branch>` doesn't exist either, startup fails.
- Quetzal creates the branch with `git branch --no-track` at the commit `origin/<default-branch>` points to, so it has no upstream until it is first pushed, and then adds the worktree with `git worktree add`.
- When the CLI has accepted the first request, the sidebar lists the new worktree with the new session below it and selects the session.
- **Cancel** stops a running fetch. Other Git commands run to the end before startup stops. Quetzal doesn't copy untracked files, such as `.env`, into the new worktree or run setup steps there.

## Clean up after a failed or canceled start

- If startup fails or is canceled after Quetzal created the branch, Quetzal removes the worktree and the branch that startup created. A branch counts as created by that startup only when its own `git branch` command created it, so a branch or worktree that already existed is never removed.
- Quetzal first stops the CLI and waits for it to exit. While removing, the setup screen shows "Removing \<branch\>…" without **Cancel**, and the composer and sidebar stay disabled. Closing the window or removing the repository from the sidebar doesn't stop the removal.
- Quetzal keeps both the worktree and the branch when another Quetzal window is starting a session in the worktree or a session's CLI or [command](chat-sessions.md#run-commands-from-a-response) (in any window) is running there, when the worktree has uncommitted changes or untracked files, is locked, or no longer has the branch checked out, or when the branch no longer points to the commit it was created from. Files ignored by Git don't count as changes and are removed with the worktree. It keeps the branch when another worktree has it checked out. It runs `git worktree remove` without `--force` and deletes the branch with `git branch -D` only after checking that it has no new commits.
- Quetzal only knows about its own windows and Git's state. A terminal, editor, or other app with the worktree open doesn't keep it, although files changed there count as changes.
- Afterwards the setup screen shows the startup error, if any, and below it what was kept and why in secondary text, or, if a Git command failed, what is left and Git's reason in red. The message stays in the composer, **New Worktree** stays selected, and the sidebar shows the repository's worktrees read again.
- Folders created for the repository in the default location stay, even when empty. If Quetzal quits before the removal finishes, what is left stays and isn't removed later.

## Switch worktrees and sessions

- Selecting another worktree or session, including one in another repository, never asks to end a session. The session that was shown keeps running in the background, and so does the worktree's [terminal](terminal.md#lifetime).
- The **+** button of a worktree row selects the worktree, expands it, and shows its setup screen; the sessions below it aren't selected. Sending the first message adds a new session at the bottom of that worktree's sessions. **Open Repository…** stays available while sessions run.

See [RepositoryList.swift](../Quetzal/RepositoryList.swift), [GitWorktreeCatalog.swift](../Quetzal/GitWorktreeCatalog.swift), [GitWorktreeCreator.swift](../Quetzal/GitWorktreeCreator.swift), [NewWorktreeLocation.swift](../Quetzal/NewWorktreeLocation.swift), [WorktreeSettings.swift](../Quetzal/WorktreeSettings.swift), [WorktreeSessionStart.swift](../Quetzal/WorktreeSessionStart.swift), [WorktreeSidebar.swift](../Quetzal/WorktreeSidebar.swift), and [ContentView.swift](../Quetzal/ContentView.swift).
