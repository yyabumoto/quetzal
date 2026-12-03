---
name: issue-ops
description: How issues are run in the quetzal repository. Covers labeling a new issue, setting its status to In Progress in the Quetzal project and naming the branch when work starts, linking the PR to the issue, and checking the issue and project after the PR merges. Use when creating an issue, starting work on issue #N, opening a PR for an issue, or closing one out ("create an issue", "start issue #N", "open a PR", "close the issue", "change the status"). Does not cover how to implement the change.
---

# Issue workflow

Applies to issues in `yyabumoto/quetzal` and the user project "Quetzal" (number 2, https://github.com/users/yyabumoto/projects/2). [AGENTS.md](../../../AGENTS.md) sets the conventions; this skill is the procedure for following them.

Write issues, PRs, and comments in English.

Project commands need the `project` scope on the `gh` token. If `gh` says it is missing, ask the user to run the following. Authentication is theirs to do; don't run it for them.

```bash
gh auth refresh -s project
```

## 1. Create: labels

Every issue gets exactly one type label and exactly one priority label. Don't skip the priority label.

| Kind | Label | Use for |
|---|---|---|
| Type | `enhancement` | A new feature or an improvement to an existing one |
| | `bug` | Something doesn't work as expected |
| | `documentation` | Docs-only changes |
| Priority | `priority: high` | Core chat in the native UI, shipped first |
| | `priority: medium` | Work-management features for the initial release |
| | `priority: low` | Features planned after the initial release |

- If the priority isn't clear from the request, ask the user. Don't guess.
- Add labels outside this table (`question`, `wontfix`, and so on) only when the user asks. Don't create new labels.
- Title: the behavior the issue delivers, in the imperative (e.g. "Compile the UI test target in CI").
- Body of an `enhancement` issue: follow the feature form, [.github/ISSUE_TEMPLATE/feature.yml](../../../.github/ISSUE_TEMPLATE/feature.yml). Write each field's `label` as a `### <label>` heading, in the form's order, and fill in the required fields. For **UI changes**, write one of the dropdown's options. If the issue adds or changes UI, fill in every UI field; otherwise write `_No response_` under them, as GitHub does for empty fields.
- Body of other issues: a short paragraph on the problem, then `## Scope` and `## Acceptance criteria` (a checklist).
- Images for **Screenshots or mockups**, such as a mockup the user gave you or a UI screenshot of the current app (see "UI screenshots" in AGENTS.md): reference each one in the body by its absolute path, for example `![pending-approval-dark](/<absolute-dir>/<file>.png)`, and add one `--attach <path>` per image with the same absolute path. gh uploads each image and replaces the reference. If you have no images, describe the UI in the other UI fields and tell the user that the issue has no images yet.

After creating the issue, add it to the project. New issues are not added automatically. Then set its status to Todo (same steps as section 2, with the Todo option), so it isn't left empty.

```bash
gh issue create --title "<title>" --body-file <body file> --label enhancement --label "priority: medium"
gh project item-add 2 --owner yyabumoto --url <issue URL>
```

## 2. Start: In Progress and a branch

When you decide to start an issue, set its status to In Progress before writing any code.

If the issue has no priority label, ask the user which one it should have, then add it.

```bash
# Find the issue's project item ID (item-add it first if there is none)
gh project item-list 2 --owner yyabumoto --format json --limit 200 \
  --jq '.items[] | select(.content.number == <N>) | .id'

gh project item-edit --project-id PVT_kwHOAzKlLc4BtDZV \
  --id <item ID> \
  --field-id PVTSSF_lAHOAzKlLc4BtDZVzhrOo0Y \
  --single-select-option-id 47fc9ee4
```

Status option IDs:

| Status | ID |
|---|---|
| Todo | `f75ad846` |
| In Progress | `47fc9ee4` |
| Done | `98236657` |

If the edit fails because an ID changed, look them up again with `gh project field-list 2 --owner yyabumoto --format json`.

Branch: `<type>/issue-<N>-<slug>`.

- Type: `feat` (enhancement), `fix` (bug), `docs` (documentation). Use `test`, `ci`, `refactor`, or `chore` when the work is mainly that.
- Slug: 2 to 4 words in kebab-case (e.g. `feat/issue-16-worktree-sidebar`).
- Codex may prefix it with `codex/`; leave that as is.

## 3. PR: link it to the issue

- The body includes `Closes #<N>`, so the merge closes the issue and the project shows the PR under "Linked pull requests".
- One issue per PR. For related issues the PR doesn't close, write `Refs #<N>`.
- Title: what the PR makes possible. It doesn't have to match the issue title.
- Body: follow [.github/pull_request_template.md](../../../.github/pull_request_template.md). Keep its headings in order and replace each comment with the content it asks for:
  - **Summary**: what the change makes possible. Use a text code block for structure and a table for decisions when they help.
  - **Visual Proof**: screenshots as described in the UI section of AGENTS.md, or `N/A` and why.
  - **Evidence**: how you checked it and the results: commands and test counts, what you saw running the app.
  - **Merge Danger**: **Door** is two-way or one-way, and how to undo it. **Blast Radius** is what it affects, and what it leaves unchanged.

Leave the status at In Progress when the PR is opened.

## 4. Close out: check after the merge

After the PR merges, check:

1. The issue is closed (`gh issue view <N> --json state`). If it isn't, check whether `Closes` is missing from the PR body and report it to the user. Don't close the issue yourself.
2. The project status is Done. The project moves it when the issue closes; if it didn't, set it to Done (`98236657`) with the steps in section 2.
3. Leftover work or unrelated problems found along the way: propose new issues to the user (title, labels, body). Create them only after the user agrees.

If the PR is closed without merging, leave the issue open and ask the user whether to set its status back to Todo.
