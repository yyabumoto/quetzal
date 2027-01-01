# Quetzal

Quetzal is a native macOS app for chatting with [Claude Code](https://docs.claude.com/en/docs/claude-code) and [Codex](https://github.com/openai/codex) in one UI. Pick a Git worktree, start a session with either agent, and review its approval requests in the chat.

## Requirements

- macOS 26.0 or later
- A Mac with Apple silicon (for the released app)
- Xcode 26.6 or later (to build from source)
- The Metal Toolchain component for Xcode (to build from source): Xcode > Settings > Components, or `xcodebuild -downloadComponent MetalToolchain`
- The `claude` and/or `codex` CLI, installed and signed in

## Install

1. Download `Quetzal-<version>.dmg` from the [latest release](https://github.com/yyabumoto/quetzal/releases/latest).
2. Open the DMG and drag Quetzal to the Applications folder.
3. Open Quetzal from the Applications folder. macOS blocks the first launch because the app isn't notarized. In the warning, click **Done**, not **Move to Trash**, which removes the app.
4. Open System Settings > Privacy & Security, scroll down to Security, and click **Open Anyway** for Quetzal. The button is available for about an hour after you try to open the app.
5. Confirm that you want to open Quetzal, and enter your login password if macOS asks for it.

macOS remembers the exception, so you can then open this copy of Quetzal normally. See [Open a Mac app from an unknown developer](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).

## Update

Choose **Quetzal > Check for Updates…** to find, download, and install a newer release. You don't need to allow the new version in System Settings again. Quetzal can also check once a day: it asks on the second launch, and you can change this in Settings under **Updates**.

If your copy of Quetzal has no **Check for Updates…** in its menu, install the latest release by hand once, as described in [Install](#install).

## Build from source

Open `Quetzal.xcodeproj` in Xcode and run the `Quetzal` scheme, or build from the command line:

```sh
xcodebuild build -project Quetzal.xcodeproj -scheme Quetzal -destination 'platform=macOS' -skipPackagePluginValidation
```

## Repository layout

| Path | Contents |
| --- | --- |
| `Quetzal/` | App source |
| `QuetzalTests/` | Unit tests |
| `QuetzalUITests/` | UI tests that capture screenshots of fixture states |
| `design/` | Specifications of current behavior. Start at [design/README.md](design/README.md) |
| `.github/workflows/` | Workflows that build the app and run the unit and UI tests on macOS 26 and 27, and publish releases |
| `.github/scripts/` | Scripts that the workflows run |

## License

Licensed under the [Apache License 2.0](LICENSE).

Quetzal uses [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), [Swift Markdown](https://github.com/swiftlang/swift-markdown), [Sparkle](https://github.com/sparkle-project/Sparkle), and [Lua](https://www.lua.org). The app contains their notices and license texts in [ThirdPartyLicenses.txt](Quetzal/ThirdPartyLicenses.txt).
