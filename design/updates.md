# Updates

Released copies of Quetzal find, download, and install newer releases with [Sparkle 2](https://sparkle-project.org/documentation/). Quetzal adds a menu item and a setting. The permission request, the update window, progress, and errors are Sparkle's standard windows.

## Check for updates

- **Quetzal > Check for Updates…**, directly below **About Quetzal**, checks at once. Sparkle shows the new version with its release notes, says that Quetzal is up to date, or says why the check failed. The item has no keyboard shortcut.
- The item is disabled while Sparkle can't start a check, such as during another check or a download in the background. While an update window or the permission request is open, choosing the item brings that window to the front.
- Sparkle asks once, on the second launch, whether to check automatically. Then it checks once a day. An automatic check shows a window only when it finds an update. It shows nothing when there is none or it can't connect.
- **Automatically check for updates** in the **Updates** section of Settings turns the automatic checks on and off. It is off until the user answers Sparkle's question or turns it on, and Sparkle doesn't ask after the user has changed it. Manual checks work either way. Sparkle stores the setting, and Quetzal keeps no copy of it.
- If Sparkle can't start, for example because the app's public key is malformed, it shows an alert at launch. The menu item stays disabled, and the rest of Quetzal works.
- Quetzal shows no badges, banners, or messages about updates in its main window.

## Install an update

- When the user chooses to install an update, Sparkle downloads it, checks its signature, and then asks Quetzal to quit. This quit is the same as any other: it [asks first](chat-sessions.md#quit) while sessions or commands run, and stops every CLI and shell. Sparkle then replaces the app and opens the new version.
- **Cancel** in "Quit Quetzal?" keeps Quetzal, its sessions, and its commands running. **Check for Updates…** offers the prepared update again. It is also installed when the user later quits Quetzal.
- The user can turn on **Automatically download and install updates** in Sparkle's windows. An automatic check then downloads and prepares an update without showing a window, and never quits Quetzal. The update is installed when the user quits, and Quetzal isn't reopened: the next launch is the new version. **Check for Updates…** offers to install the prepared update at once. If Quetzal isn't quit for about a week, Sparkle shows the update.
- An update whose signature doesn't match isn't installed, and the current version stays.

## Builds that don't check

Debug builds never create Sparkle's updater, so they never contact the feed. Their build number is 1, and every release would look newer. Unit tests and UI fixtures run only in Debug builds. In a Debug build, the menu item and the setting are visible but disabled, and their help says "Debug builds don't check for updates." The UI fixtures show the setting as a release does and keep its value in memory.

## Trust

- Each release's DMG is signed with an EdDSA key. Quetzal contains the public key as `SUPublicEDKey` in `Quetzal/Info.plist` and accepts only updates signed with the matching private key.
- `SUVerifyUpdateBeforeExtraction` makes Sparkle check the signature before it opens the DMG.
- The app is signed ad hoc, so it has no Team ID in common with `Sparkle.framework`, and Hardened Runtime's library validation would stop the app at launch. The build setting `RUNTIME_EXCEPTION_DISABLE_LIBRARY_VALIDATION` adds the entitlement that turns library validation off. This lets Quetzal load libraries signed by anyone. Remove the setting when Quetzal is signed with a Developer ID ([#84](https://github.com/yyabumoto/quetzal/issues/84)).

## What released copies depend on

A released copy keeps the values it was built with. Changing these affects copies that are already installed:

| Value | Where | Effect of a change |
| --- | --- | --- |
| Feed URL, `https://github.com/yyabumoto/quetzal/releases/latest/download/appcast.xml` | `SUFeedURL` in `Quetzal/Info.plist` | Installed copies keep reading the old URL. After the repository is renamed or moved, they depend on GitHub's redirect. |
| Build number, the number of commits | `sparkle:version` in the appcast and `CFBundleVersion` in the app | If the number goes down, for example after the history is rewritten, installed copies treat a new release as older. |
| Public key | `SUPublicEDKey` in `Quetzal/Info.plist` | While the app is signed ad hoc, installed copies reject updates signed with another key and have to be replaced by hand. |
| Signature check before extraction | `SUVerifyUpdateBeforeExtraction` in `Quetzal/Info.plist` | The installed copy's value applies to its next update. A release without the key changes only the updates after that release. |
| Appcast name, `appcast.xml` | An asset of every release | Installed copies find no update while the latest release has no file with this name. |

To withdraw a bad release, publish a newer one that fixes it. Deleting a release doesn't bring back the previous version for users who have updated. If the latest remaining release has no `appcast.xml`, the feed can't be found.

See [AppUpdates.swift](../Quetzal/AppUpdates.swift), [UpdateSettings.swift](../Quetzal/UpdateSettings.swift), and [Info.plist](../Quetzal/Info.plist).
