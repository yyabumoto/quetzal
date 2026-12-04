# Repositories and worktrees

## Choose a worktree

- Select **Open Repository…** in the sidebar and choose a local folder. Quetzal uses Git to identify the repository and lists its worktrees by folder name and path. The sidebar shows progress while loading and an error if loading fails. Reopen the same folder to retry.
- Select a worktree from the list. Entries Git marks as `prunable` appear as **Unavailable** and cannot be selected. The setup screen shows the full path of the selected worktree.
- Opening a repository selects **New Worktree**. The setup screen shows "New Worktree" and that sending the first message creates a branch and worktree from `origin/<default-branch>`, named from the message. When `refs/remotes/origin/HEAD` isn't set, it says "origin's default branch" instead, and startup fails with a reason.
- **New Worktree** can't start a session in a bare repository, when Git can't locate the main worktree, or when the repository has no `origin` remote. The setup screen says why below "New Worktree", and **Send** is disabled with the same reason as its help text.
- Before a repository is open, the setup screen says "Open a repository in the sidebar to start a session." If validating a worktree clears the selection, it says "Select a worktree in the sidebar." **Send** is disabled in both cases.
- Opening another folder clears the selected worktree and any startup error. Earlier list or validation results cannot overwrite the new selection if they arrive late.

## Listing and validating worktrees

- Quetzal uses `git worktree list --porcelain -z` so that spaces and newlines in paths are preserved. For a bare repository, the list contains only linked worktrees.
- To locate the main worktree, Quetzal checks the root confirmed from the opened folder, a verified local `core.worktree` setting, and the verified first path from Git's list, in that order. When using the path from Git's list or when the location is unknown, the sidebar explains how to open the main worktree's folder directly.
- Before launch, Quetzal verifies that the selected folder is still the root of an available worktree in the same repository. It checks the resolved path and the identity of the shared Git directory against the values recorded when the list was loaded. If validation fails, Quetzal shows an error and clears the selection so the user can choose again.
- The CLI starts with the validated worktree root as its working directory. The sidebar is disabled while a session is starting, so the selection can't change during validation.

## Create a worktree

- Sending the first message on **New Worktree** creates the worktree in `<main worktree>/.worktrees/<description>` on a new branch `<type>/<description>`, using the [names generated from the message](work-naming.md). Quetzal waits for the names before creating anything.
- Quetzal reads the default branch from `refs/remotes/origin/HEAD` again when starting. If it isn't set, startup fails and suggests running `git remote set-head origin --auto`.
- Quetzal runs `git fetch origin <default-branch>` (without prompting for credentials, and for at most 30 seconds) and creates the branch from `origin/<default-branch>`. If the fetch fails or times out, Quetzal continues from the last fetched `origin/<default-branch>` and adds a notice at the top of the conversation with the reason. If `origin/<default-branch>` doesn't exist either, startup fails.
- Unless `git check-ignore` already reports `.worktrees/` as ignored (by `.gitignore`, `.git/info/exclude`, or `core.excludesFile`), Quetzal appends `/.worktrees/` to the main worktree's `.gitignore`, creating the file if needed. The change isn't committed.
- The branch is created with `--no-track`, so it has no upstream until it is first pushed.
- When the CLI has accepted the first request, the sidebar lists the new worktree and selects it. If startup fails after the worktree was created, the sidebar lists it and **New Worktree** stays selected; sending again creates another worktree with the next free name.
- **Cancel** stops a running fetch. Other Git commands run to the end before startup stops. A branch or worktree that was already created stays. Quetzal doesn't copy untracked files, such as `.env`, into the new worktree or run setup steps there.

## Switch worktrees during a session

- Selecting another worktree while viewing a conversation or after a disconnect prompts the user to end the current conversation. **Cancel** restores the previous selection. **End Session** switches to the chosen worktree, closes the current session, and returns to the setup screen. Send the first message to start the next session.
- **New Session** ends the conversation and keeps the selected worktree. You can open another repository from the setup screen.

See [GitWorktreeCatalog.swift](../Quetzal/GitWorktreeCatalog.swift), [GitWorktreeCreator.swift](../Quetzal/GitWorktreeCreator.swift), [WorktreeSessionStart.swift](../Quetzal/WorktreeSessionStart.swift), [WorktreeSidebar.swift](../Quetzal/WorktreeSidebar.swift), and [ContentView.swift](../Quetzal/ContentView.swift).
