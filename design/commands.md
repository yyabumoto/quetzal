# Command registry and keymaps

Quetzal owns one process-local command registry. The main and Settings windows share its AppKit key-down monitor. The registry provides the foundation for routing existing controls and keyboard shortcuts through the same command handlers.

## Commands and contributions

A definition specifies a stable ID, title, scene kind, and Swift argument type. A command defined for the application runs in the main and Settings windows. Any other command runs only in its own kind of window. Its argument validator checks the value, its target check resolves the captured identity against current scene state, and its availability predicate checks whether the action can run. Dispatch runs these checks and begins execution synchronously on the main actor. A scheduled operation revalidates its captured target when asynchronous work resumes.

Argument types are `Codable`, so that a [plugin](plugins.md) can give them as a table. The registry converts such arguments and says which one is unknown, missing, or doesn't fit. A test sends arguments for every built-in command through a plugin and fails when they don't come back the same.

Starting a command returns its result, the task that produces the result, or the reason why it didn't start: the arguments are invalid, the command is unavailable or unknown, or it was canceled. A plugin's command returns neither a result nor a task, because it runs on the plugin's thread and nothing can wait for it.

Built-in IDs start with `quetzal.`. Other contributions use their own lowercase dotted namespace, which can contain hyphens, as can their command IDs. Registration validates the whole contribution before publishing its definitions and bindings. A binding can refer to a command in the same contribution or to any built-in command. A registration error says which command or binding caused it, by its position in the contribution, and has a readable message. A handler receives the scene that the command was invoked in, and the conversation to act on.

The conversation is the session that the scene's window shows when the command is invoked. The Settings window, the setup screen, and a scene without a window have none. An invocation can pass a conversation that it captured earlier instead, or that there was none. It ends when its session is closed, and invoking a command with one that has ended fails, whether or not the command uses it. A command that needs a conversation is unavailable without one. Commands for a conversation are defined for the application and take it from the context, so they don't depend on a window.

An invoker retains the originating scene identity and contribution instance. Closing the scene or removing the contribution invalidates the invoker. Registering that namespace again creates a new instance.

These are the built-in commands. None has a key. [Built-in commands](plugins.md#built-in-commands) describes their arguments and results.

| Command | What it does | Invoked by |
| --- | --- | --- |
| `quetzal.plugins.reload` | Reloads the plugins | **Reload Plugins** in the app menu, **Reload** in the **Plugins** tab of Settings |
| `quetzal.approval.list` | Returns the pending approvals of a conversation | Plugins |
| `quetzal.approval.allow` | Allows the approval with the reviewed details | **Allow** on the [approval card](chat-sessions.md#approve-requests-and-handle-disconnects) |
| `quetzal.approval.decline` | Declines the approval | **Decline** on the approval card |

## Keyboard dispatch

A single-stroke binding declares its modifiers, repeat rule, and eligible scene, focus surface, phase, and target classes. A binding applies in the places of its scope where its command runs. Registration compares these places for each matching stroke. Disjoint places can share a stroke. Argument factories run after a match and can capture a stable target from the current focus. A plugin's key has fixed arguments instead, which are converted and validated when the key is registered.

- A contribution's binding takes priority over a built-in binding for the same stroke, also when its command is unavailable. The built-in binding works again when the contribution is removed.
- When two contributions bind the same stroke and any of their places overlap, the one registered first keeps it. The later one is registered without that binding, and registration returns the binding, its position in the contribution, and the contribution that has the key. Removing the first contribution doesn't restore the binding; registering the later one again does.
- An overlap within one contribution, or between built-in bindings, is a registration error.
- A contribution's binding can apply in text fields and focused terminals, and can use the keys they use, including plain characters. Built-in bindings can't use the keys of text fields and don't run in a focused terminal.

The monitor uses the event's registered key window and its actual first responder. Sheets, application-modal input, and text responders with marked text, including terminals, keep their events, so no binding runs while an input method is composing text. The same applies while an inline prediction is shown as marked text. Text responders that the window doesn't classify keep their events from built-in bindings only. Key normalization uses the AppKit layout translation for printable keys and maps Return and keypad Enter to the same key. A matching binding consumes the stroke even when its target is stale, its command is unavailable, or its repeat rule suppresses execution. Unmarked composer Escape yields unless the sidebar accepts focus.

Menu keys keep their native routes. Keys that text fields use keep theirs unless a contribution binds them. Cmd–Option–M is reserved for macOS Minimize All, so the model picker shortcut proposed in the parent issue needs a different stroke when that picker moves to commands. [Apple’s Mac keyboard shortcuts](https://support.apple.com/en-us/102650)

Cmd–Return is reserved for the built-in Send command in main windows. The composer also reserves unmodified Escape for the built-in sidebar focus command. Menu keys, Tab, Cmd–Return in main windows, and unmodified Escape in the composer are reserved for contributions too. A binding whose scope includes a place where its stroke is reserved is a registration error, so a contribution that binds Escape has to leave out the composer. Existing controls keep their current shortcuts until their handlers migrate.
