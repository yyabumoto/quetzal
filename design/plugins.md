# Plugins

A plugin is a Lua file that adds commands and key bindings to Quetzal. The first goal is a plugin that combines existing operations into its own command and binds a key to it.

Quetzal loads plugins, runs their commands and keys, shows an alert for each error, and lists the plugins in Settings. These parts of the design aren't implemented:

| Part | Issue |
| --- | --- |
| Invoking built-in commands with `ctx:invoke`, and keys with `arguments`. `ctx` is an empty table until then. | [#137](https://github.com/yyabumoto/quetzal/issues/137) |
| Events with `quetzal.on` | [#139](https://github.com/yyabumoto/quetzal/issues/139) |

## Writing a plugin

```lua
-- ~/.quetzal/plugins/review/init.lua

-- Defines the command review.open.
quetzal.command("open", {
  title = "Open Review",
  run = function(ctx)
    -- Waits for the operation and returns its result.
    local draft = ctx:invoke("quetzal.example.append", { text = "Review this change" })

    -- A failed operation is a Lua error. Without pcall it ends the command.
    local ok, err = pcall(ctx.invoke, ctx, "quetzal.example.send", { revision = draft.revision })
    if not ok and err.code ~= "unavailable" then error(err) end
  end,
})

-- Works in the whole app.
quetzal.key("cmd-shift-r", "open")

-- Works in the named places only, and runs a built-in command with arguments.
quetzal.key("cmd-shift-l", "quetzal.example.append", {
  place = { "composer", "transcript" },
  arguments = { text = "LGTM" },
})

quetzal.on("example-finished", function(event)
  event:invoke("quetzal.example.append", { text = event.status })
end)
```

The `quetzal.example` commands and the event are placeholders. [#8](https://github.com/yyabumoto/quetzal/issues/8) and [#53](https://github.com/yyabumoto/quetzal/issues/53) move existing operations to commands, and #139 decides the events.

- `quetzal.command`, `quetzal.key`, and `quetzal.on` work only while `init.lua` runs. Quetzal registers everything at once when the file has finished, so a plugin that fails to load registers nothing.
- A key is written as modifiers (`cmd`, `option`, `shift`, `ctrl`) and a key, joined with hyphens. The key is the character that the keyboard layout produces without modifiers, or one of these names: `return`, `escape`, `up`, `down`, `left`, `right`, `page-up`, `page-down`, `home`, `end`, `backspace`, `forward-delete`, `tab`, and `space`.
- A command name in `quetzal.key` that starts with `quetzal.` is a built-in command. Any other is the plugin's own command. A key can run a built-in command that takes no arguments, such as `quetzal.plugins.reload`.
- A place is `sidebar`, `composer`, `transcript`, `approval`, `read-only-text`, `settings-field`, `terminal`, or `other`. [Command registry and keymaps](commands.md) describes reserved keys, priorities, and conflicts. A reserved key fails the plugin, so a key for Escape has to name places without the composer. A plain character key also takes the character away from typing in its places. Whether that is right is up to whoever writes the plugin.

## Decisions

### Audience and trust

- Users write plugins for themselves. Distribution stays possible later, but nothing is built for it.
- An installed plugin is fully trusted, like a shell configuration or an editor plugin. There is no permission system. Plugins can also invoke Allow and Decline for approvals, with the same check that rejects changed review details.

### Loading

- Each plugin is a folder, `~/.quetzal/plugins/<name>/`, with `init.lua` as its entry file. The folder name is the namespace, and there is no manifest, so there is one place to name a plugin. The folder can be a symbolic link. Hidden folders and files next to the plugins' folders are ignored. A name starts with a lowercase letter and contains lowercase letters, digits, and hyphens. `quetzal` is reserved. Dots are left out because the folder `a.b` with the command `c` and the folder `a` with the command `b.c` would define the same ID.
- Plugins in an opened repository aren't loaded, because opening a repository would then run its code.
- Plugins load when Quetzal starts, each on its own thread at the same time, so a slow one doesn't delay the windows or the others.
- When two plugins bind the same key, the first one in the order of the folder names keeps it. The other one loads without that key, and the conflict is reported. A plugin that finishes loading after a later-named one takes its key back: the host registers the later-named plugins again after it.
- Registering a plugin again invalidates the registry's invokers for it, but its running calls have to go on. The host therefore gets a new invoker for every operation, and decides whether a call is from before a reload by the loaded copy of the plugin that it belongs to.
- The command `quetzal.plugins.reload` reloads all plugins. **Reload Plugins** in the app menu, below **Check for Updates…**, and **Reload** in the **Plugins** tab of Settings both invoke it. They stay available while plugins load, because an `init.lua` may never end. Reloading removes their registrations and reads the files again, without waiting for running calls. Their Lua code can keep running in the background, but their next operation on Quetzal is an error. An operation that has already started isn't undone.

### Runtime

Plugins are written in Lua, and Quetzal embeds Lua 5.5 from lua.org.

| Candidate | Result |
| --- | --- |
| Lua 5.5 | Chosen. File and process functions are in the standard library, and it has numbered releases. Versions such as 5.4 and 5.5 aren't guaranteed to be compatible. |
| LuaJIT 2.1 | Based on Lua 5.1 and has no release packages. Its speed doesn't matter for commands that call existing operations. |
| Luau | Designed to isolate untrusted code. It removes `io` and most of `os`, which Quetzal would have to provide. |
| JavaScriptCore | Part of macOS, but Quetzal would have to provide the file and process functions. |
| Separate process | Any language, and a crash doesn't affect the app, but it needs a protocol and a runtime on the user's Mac. |

- Each plugin has its own Lua state and its own thread, so a plugin that waits or computes doesn't freeze the UI, and other plugins keep running. Some of Lua's process functions still wait for each other across plugins, as described in the prototype results. Calls to the same plugin run one at a time, in order.
- Operations on Quetzal run on the main actor, one at a time, while the plugin's thread waits. The state can change between two of them, so each one checks its target again.
- The main thread never waits for a plugin's thread. This is what keeps them from deadlocking.
- Plugins have Lua's standard library as it is. Quetzal doesn't replace, restrict, or guard its functions. What they do to the plugin, to other plugins, and to Quetzal is up to whoever writes the plugin, as in a shell configuration.
- `require` looks for Lua files in the plugin's own folder first, and then where Lua looks by default.
- Lua's sources are in `Quetzal/Lua/` and are compiled into the app. [macOS support and builds](macos-build.md) describes how to update them.
- `PluginLua.c` raises and catches every Lua error. `PluginRuntime` owns a plugin's thread, and `PluginHost` loads, registers, and reloads the plugins on the main actor.
- UI fixtures and unit tests don't load the user's plugins. The `settings-plugins-reload` fixture loads a plugin that it writes to a temporary folder, and the other fixtures load none.

### Commands

- Plugins can invoke every built-in command. `ctx:invoke` waits for an asynchronous operation to finish and returns its result.
- `ctx` holds the window and conversation that the command was invoked in, and its operations act on those even if the user has moved on. If either is gone, the operation is an error. In Settings, on the setup screen, and without a window there is no conversation.
- A built-in command returns the details of a pending approval and the identifier of a snapshot of them, which Quetzal keeps. Each pending request has its own latest snapshot. Reading it again returns the same identifier while the details are unchanged, so a plugin that reads them doesn't invalidate the approval card or another plugin. Allow takes the identifier, and fails when it isn't the request's latest snapshot or the request no longer equals it. The identifier stands for the reviewed details, not for the request. Details that went through Lua can't be compared, because a table has no null and doesn't tell an empty list from an empty object.
- A failed operation raises an error with a `code` (`unknown-command`, `invalid-arguments`, `unavailable`, `target-gone`, `cancelled`, `failed`, or `reloaded`) and a `message`.
- `ctx:invoke` doesn't run plugin commands. One of the plugin's own would wait for the thread that is waiting for it. A plugin calls its own Lua functions directly.
- Arguments are Lua tables with named fields. A missing, unknown, or mistyped field is an error, and so are functions, text that isn't UTF-8, numbers that aren't finite, lists with missing items, and tables nested more than 32 levels deep. An empty table is an empty list where a list is expected. In results, null is a missing field, or a gap in a list.

### Failures

- A plugin that fails to load isn't registered, and the others still load. An error while a command runs stops only that command. Quetzal keeps each error until the next reload, with the plugin, file, line, and message, and writes it to the log.
- The file and line of an error are those of the innermost Lua function that comes from a file. For a command or key that the registry rejects, they are those of the call that added it. An error without a known position, such as a memory error, has none.
- A plugin that lost a key to another plugin is loaded. An alert, the **Plugins** tab, and the log say which plugin has the key. Registering a plugin again returns the same conflicts again, so only a conflict that the previous registration didn't have is reported. A reload reports every conflict again.
- An alert appears for each plugin that fails to load, each error while a command runs, and each lost key. Its title names the plugin, and its message gives the file, the line, and the reason. The home folder is written as `~`. Errors aren't combined: the alerts open one after another.
- Alerts belong to the app and not to a window, so they also appear when every window is closed. While one is open, the app's windows and keys don't respond, but plugins, sessions, and other work go on. An alert waits while another modal window, such as the quit confirmation or a folder panel, or a menu is open. Quetzal doesn't come to the front for an alert.
- Reloading drops the alerts that still wait, because errors that remain are reported again. An alert that is already open stays.
- An alert's message is cut to 20 lines and 1,000 characters and then ends with `…`, because an alert grows with its text until its button is off the screen. The log has the whole message, and so does the **Plugins** tab for an error from loading.

### Settings

- The **Plugins** tab of Settings lists the plugins in the order of their names. A plugin is on while its folder is there, so there is no switch.

  | State | What the plugin's row shows |
  | --- | --- |
  | Loading | "Loading plugin…" with a progress indicator. The other plugins show their own state. |
  | Loaded | Its commands with their titles, IDs, and keys, in the order that `init.lua` defines them, followed by the built-in commands that its keys run |
  | Key lost to another plugin | The same without that key, and in red its position and the plugin that has it |
  | Failed to load | The error in red, with the file and line if they are known, and no commands |

- A key is written with the names that `init.lua` uses, and its modifiers always in the order `cmd`, `option`, `shift`, `ctrl`. Places follow in parentheses, such as `j (sidebar, transcript)`. A key without them works in the whole app. Alerts and the log write keys the same way, without the places.
- An error while a command runs isn't in the list, because the plugin stays loaded.
- When there are no plugins, the tab says where to put one.
- **Open Plugins Folder** opens `~/.quetzal/plugins/` in Finder and creates it first if it doesn't exist. **Reload** reloads the plugins. Both are always available. If the folder can't be read or opened, the reason appears in red above them.

### Events

- Not implemented (#139). An event only notifies the plugin. Quetzal doesn't wait for the function, so a slow plugin can't delay a conversation. The function runs on the plugin's thread, in order with its commands.
- `event` has the event's values and works like `ctx`, with the conversation that the event belongs to. Sessions outlive windows, so it belongs to no window.

### Compatibility

- The plugin API can change until Quetzal 1.0. Release notes describe the changes.

## Prototype results

The prototype is a command-line program with Homebrew's Lua 5.5.1 and the app's `CommandRegistry.swift` and `CommandKeymap.swift`. It loads plugins from a folder, routes their keys, invokes and removes their commands, runs sample built-in commands for them, reloads during calls that never end, and delivers events. None of the decisions had to change. These points need care:

- **Errors in Lua's C API.** Lua raises errors with `longjmp`. When a Swift function raised one, its `defer` block and the release of its objects were skipped. A small C layer has to raise and catch every error. Swift returns a status and encoded values to it, and calls only Lua functions that can't raise. Its callbacks have to be `nonisolated`.
- **Lua's standard library.** Some functions act on the whole process. Quetzal leaves them as they are, so plugins have to take them into account:
  - `os.exit` ends Quetzal at once, without its quit confirmation and without stopping the agent CLIs.
  - Writing to a process from `io.popen` that has ended stops Quetzal with SIGPIPE.
  - `os.execute` runs one command at a time for the whole process on macOS. While one runs, `os.execute` in other plugins waits, also after a reload.
  - `io.popen` waits while another plugin is reading from or writing to a process, also after a reload. Closing its file can wait for a command that another plugin started with `os.execute`.
  - `os.setlocale` changes number formatting in every plugin and in C code of the app: `1.5` became `1,5`.
- **Stack size.** Lua stopped the deepest recursion at 421 KB of stack, close to the 512 KB that a secondary thread gets by default. Plugin threads get 8 MB.
- **Working folder.** Relative paths resolve against Quetzal's working folder, not the plugin's. `debug.getinfo(1, "S").source` gives a file's full path.
- **Error positions.** Lua shortens paths in messages to 60 bytes. The full path and the line come from the stack while the error is handled. Syntax errors have the line only in the message, and memory errors have no position. Errors from the registry name a command or key, so the host keeps the line of each registration.
- **Alerts.** While an alert runs modally inside a main queue block, no other block on that queue runs, so every plugin's operations wait. `PluginAlerts` runs them from a timer in the main run loop's default mode instead, where the main queue goes on. That mode also makes an alert wait for other modal windows and menus.
- **Calls that never end.** Each reload leaves such a call's thread and memory behind until Quetzal quits. Quitting isn't delayed. How to stop such a call is undecided.

## Changes to the command registry

The [command registry](commands.md) needs these changes for the parts that aren't implemented.

| Change | Reason | Issue |
| --- | --- | --- |
| `CommandStart` carries a result: `performed` a value, and `scheduled` the task that produces one | It only says that a command ran, so a plugin can't use the first command's result in the second. Key routing compares these values and changes with them | #137 |
| Built-in arguments are `Codable`, and the registry can invoke a command and create a key binding from a converted Lua value | Arguments are Swift types that the caller has to know when it is compiled | #137 |
| `invalidArguments` carries a reason | The plugin's error has to say which argument is wrong | #137 |
| `CommandScene` supplies the conversation that its window shows, `CommandContext` carries that conversation, and an invocation can pass a captured one instead | The context has only the scene, and no conversation | #137 |
| Built-in commands for a conversation are defined for the application, and take the conversation from the context | A command defined for the main window can't run from an event or without a window | #53, #137 |
| The registry lists its built-in commands | A test checks that each one's arguments convert, and the documentation lists them | #137 |
| A built-in command returns the details of a pending approval and the identifier of a kept snapshot, and Allow takes that identifier | Allow needs evidence of what was reviewed, and the details themselves don't survive the conversion to Lua | #137 |
| The registry's generic functions state `Arguments: Sendable` | They leave it to inference. Without whole-module optimization, as in Debug builds, generic code in another file that calls them can fail to link | #137 |

The rest fits as it is. Plugin commands return `scheduled` and run on the plugin's thread, a scene for the application covers invocations without a window, and the registry already reports key conflicts and leaves a failed contribution out. The order of the folder names and the check for calls from before a reload are up to the plugin host.
