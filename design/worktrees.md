# Repositories and worktrees

## Repository list

- The sidebar lists repositories. The list belongs to the whole app: every window's sidebar shows the same repositories in the same order, with the same sections collapsed.
- Each repository is a collapsible section titled with its folder name. Its header's disclosure control collapses the section to the header alone. While its worktrees load, the section shows "Loading worktrees…" with a progress indicator. Before any repository is listed, the sidebar shows an empty state with **Open Repository…**.
- **Open Repository…** stays at the bottom of the sidebar and works during a session. It adds the chosen folder at the bottom of the list, expanded, and the window that opened it selects its **New Worktree** once its worktrees load. During a session, that selection asks to end the session first, as switching worktrees does; **Cancel** keeps the current selection and the repository stays in the list. The selection is skipped if the window selects something else or opens another repository before the load finishes, or if a session is starting in it.
- A repository is added only once. Choosing a listed folder again, or another worktree folder of a listed repository (compared by the shared Git directory), expands the listed section, reads its worktrees again from its own folder, and selects its **New Worktree**. When the listed folder couldn't confirm the main worktree and the chosen folder does, as when following the sidebar's advice to open the main worktree's folder directly, the section switches to the chosen folder instead, keeping its place in the list. The listed worktrees stay visible until the new list arrives. Repositories that were saved before and turn out to be the same repository both stay listed.
- Drag a section header onto another section's header to move it before that section, or onto the area around **Open Repository…** to move it to the bottom.
- **Remove from Sidebar** in a section header's context menu removes the repository from the list. The folder, its worktrees, and its branches are not changed, except that a startup stopped this way still [removes the branch and worktree it created](#clean-up-after-a-failed-or-canceled-start). If a window has a session or a starting session in that repository (including a conversation that ended with a disconnect, and a startup that is removing what it created), Quetzal first asks "Remove “\<folder name\>” from the sidebar?" and says that the folder isn't changed except for that cleanup. **Remove** stops that startup or closes that session in every window. Windows that had selected a worktree in the repository return to "Select a worktree in the sidebar."
- Quetzal saves the list, its order, and each section's collapsed state, and restores them when it opens. Repositories are saved by folder path. A saved repository that can't be read stays in the list and shows the reason in red, for example "Couldn't open \<path\>: the folder no longer exists." Open the same folder again to retry, or remove it.
- Each window saves its selection and restores it when Quetzal reopens the window, once the repository has loaded. If the worktree is gone or unavailable, or the repository was removed or can't be read, the window selects nothing. A window with no saved selection, such as the first window when macOS doesn't restore windows, uses the selection last made in any window, once per launch. Selecting a worktree or opening a repository in the window before the restore happens cancels it.

## Choose a worktree

- Select **Open Repository…** in the sidebar and choose a local folder. Quetzal uses Git to identify the repository and lists its worktrees by folder name and path. The section shows progress while loading and an error if loading fails. Reopen the same folder to retry a repository that can't be read, or to read the worktrees of a listed repository again.
- Select a worktree from the list. Entries Git marks as `prunable` appear as **Unavailable** and cannot be selected. The setup screen shows the full path of the selected worktree.
- Opening a repository selects **New Worktree**. The setup screen shows "New Worktree" and that sending the first message creates a branch and worktree from `origin/<default-branch>`, named from the message. When `refs/remotes/origin/HEAD` isn't set, it says "origin's default branch" instead, and startup fails with a reason.
- **New Worktree** can't start a session in a bare repository, when Git can't locate the main worktree, or when the repository has no `origin` remote. The setup screen says why below "New Worktree", and **Send** is disabled with the same reason as its help text.
- Before a repository is open, the setup screen says "Open a repository in the sidebar to start a session." If validating a worktree clears the selection, it says "Select a worktree in the sidebar." **Send** is disabled in both cases.
- Opening another folder keeps the current selection until the new repository loads and its **New Worktree** is selected. Earlier list or validation results cannot overwrite a newer selection if they arrive late.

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
- Quetzal creates the branch with `git branch --no-track` at the commit `origin/<default-branch>` points to, so it has no upstream until it is first pushed, and then adds the worktree with `git worktree add`.
- When the CLI has accepted the first request, the sidebar lists the new worktree and selects it.
- **Cancel** stops a running fetch. Other Git commands run to the end before startup stops. Quetzal doesn't copy untracked files, such as `.env`, into the new worktree or run setup steps there.

## Clean up after a failed or canceled start

- If startup fails or is canceled after Quetzal created the branch, Quetzal removes the worktree and the branch that startup created. A branch counts as created by that startup only when its own `git branch` command created it, so a branch or worktree that already existed is never removed.
- Quetzal first stops the CLI and waits for it to exit. While removing, the setup screen shows "Removing \<branch\>…" without **Cancel**, and the composer and sidebar stay disabled. Closing the window or removing the repository from the sidebar doesn't stop the removal.
- Quetzal keeps both the worktree and the branch when another Quetzal window has a session starting or running in the worktree, when the worktree has uncommitted changes or untracked files, is locked, or no longer has the branch checked out, or when the branch no longer points to the commit it was created from. Files ignored by Git don't count as changes and are removed with the worktree. It keeps the branch when another worktree has it checked out. It runs `git worktree remove` without `--force` and deletes the branch with `git branch -D` only after checking that it has no new commits.
- Quetzal only knows about its own windows and Git's state. A terminal, editor, or other app with the worktree open doesn't keep it, although files changed there count as changes.
- Afterwards the setup screen shows the startup error, if any, and below it what was kept and why in secondary text, or, if a Git command failed, what is left and Git's reason in red. The message stays in the composer, **New Worktree** stays selected, and the sidebar shows the repository's worktrees read again.
- The `/.worktrees/` line added to `.gitignore` stays. If Quetzal quits before the removal finishes, what is left stays and isn't removed later.

## Switch worktrees during a session

- Selecting another worktree, including one in another repository, while viewing a conversation or after a disconnect prompts the user to end the current conversation. **Cancel** restores the previous selection. **End Session** switches to the chosen worktree, closes the current session, and returns to the setup screen. Send the first message to start the next session.
- **New Session** ends the conversation and keeps the selected worktree. **Open Repository…** stays available during a session.

See [RepositoryList.swift](../Quetzal/RepositoryList.swift), [GitWorktreeCatalog.swift](../Quetzal/GitWorktreeCatalog.swift), [GitWorktreeCreator.swift](../Quetzal/GitWorktreeCreator.swift), [WorktreeSessionStart.swift](../Quetzal/WorktreeSessionStart.swift), [WorktreeSidebar.swift](../Quetzal/WorktreeSidebar.swift), and [ContentView.swift](../Quetzal/ContentView.swift).
