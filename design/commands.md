# Command registry and keymaps

Quetzal owns one process-local command registry. The main and Settings windows share its AppKit key-down monitor. The registry provides the foundation for routing existing controls and keyboard shortcuts through the same command handlers.

## Commands and contributions

A definition specifies a stable ID, title, scene kind, and Swift argument type. Its argument validator checks the value, its target check resolves the captured identity against current scene state, and its availability predicate checks whether the action can run. Dispatch runs these checks and begins execution synchronously on the main actor. A scheduled operation revalidates its captured target when asynchronous work resumes.

Built-in IDs start with `quetzal.`. Other contributions use their own lowercase dotted namespace. Registration validates the whole contribution before publishing its definitions and bindings. A binding can refer to a command in the same contribution or a built-in that explicitly accepts extension bindings. An invoker retains the originating scene identity and contribution instance. Closing the scene or removing the contribution invalidates the invoker. Registering that namespace again creates a new instance.

## Keyboard dispatch

A single-stroke binding declares its modifiers, repeat rule, and eligible scene, focus surface, phase, and target classes. Registration compares the finite valid focus contexts for each matching stroke. Disjoint contexts can share a stroke, and any overlap is a registration error. Argument factories run after a match and can capture a stable target from the current focus.

The monitor uses the event's registered key window and its actual first responder. Sheets, application-modal input, focused terminals, unknown text responders, and text responders with marked input keep their events. Key normalization uses the AppKit layout translation for printable keys and maps Return and keypad Enter to the same key. A matching binding consumes the stroke even when its target is stale, its command is unavailable, or its repeat rule suppresses execution. Unmarked composer Escape yields unless the sidebar accepts focus.

Menu and native text gestures keep their native routes. Cmd–Option–M is reserved for macOS Minimize All, so the model picker shortcut proposed in the parent issue needs a different stroke when that picker moves to commands. [Apple’s Mac keyboard shortcuts](https://support.apple.com/en-us/102650)

Cmd–Return is reserved for the built-in Send command in main windows. The composer also reserves unmodified Escape for the built-in sidebar focus command. Existing controls keep their current shortcuts until their handlers migrate.
