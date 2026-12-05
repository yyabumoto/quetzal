# UI style guide

Rules for SwiftUI views in Quetzal. Where an issue's UI section or screenshots are more specific, follow the issue. Existing views that don't follow a rule yet aren't a precedent: follow this guide in new or changed UI.

## Principles

- Use standard macOS controls with their default appearance, as described in the [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/).
- Don't invent colors, font sizes, or corner radii.
- Don't add effects nobody asked for, such as animations, tooltips other than the `.help` text this guide asks for, or messages that dismiss themselves.

## Text and color

- Use semantic text styles, such as `.font(.headline)` and `.font(.caption)`, and `.foregroundStyle(.secondary)` for less important text.
- Show errors with `.foregroundStyle(.red)`.
- Don't hard-code font sizes or color values, such as `.font(.system(size: 13))` or `Color(red: 0.2, green: 0.4, blue: 0.8)`.

## States

- Show an empty state with `ContentUnavailableView`.
- Show loading with a `ProgressView` that has a label, such as `ProgressView("Loading worktrees…")`.
- Show an error inline, in the view where it happened.

## Actions

- Confirm an irreversible action with an `.alert` whose button for the action has the `.destructive` role, like **Close Session** in [ContentView.swift](../Quetzal/ContentView.swift).
- Give an icon-only button an SF Symbol and a `.help` text that names the action, such as `Button("Send", systemImage: "paperplane.fill")` with `.labelStyle(.iconOnly)` and `.help("Send")`.
- Disable an action that is unavailable, and explain why with `.help`.

## Layout

- Use `.padding()` with its default amount.
- Use `.listStyle(.sidebar)` for the sidebar list.
- Use `.controlSize(.small)` for secondary controls, such as the model and effort menus below the composer.

## Review

Compare the UI with the issue's screenshots or mockups:

- The layout, control types, and states match. Small differences in spacing are fine.
- The UI looks right in both light and dark appearance.
- The window still works when narrowed to its minimum size.
