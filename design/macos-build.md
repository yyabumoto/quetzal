# macOS support and builds

- Quetzal is a SwiftUI app with a minimum deployment target of macOS 26.0. The Xcode project and build scheme are both named `Quetzal`.
- The app launches Git and agent CLIs and uses the selected worktree as the agent's working directory. App Sandbox is disabled for both Debug and Release builds of the app target.
- The GitHub Actions **Build** workflow runs on every push to `main`. It also runs on pull requests that change a Swift file, the Xcode project, or the workflow itself. It has separate macOS 26 and macOS 27 jobs. Each prints the Xcode and SDK versions, installs the Metal Toolchain, and builds the app and the `QuetzalUITests` target in Debug with code signing disabled.
- Quetzal depends on [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) through Swift Package Manager. The version rule is Up to Next Minor from 1.21.0, and the committed `Package.resolved` pins SwiftTerm and swift-argument-parser, which SwiftTerm's command-line tool uses, to exact versions. The 1.99 releases change APIs on the way to 2.0, so the rule isn't Up to Next Major.
- SwiftTerm contains a Metal shader, so building Quetzal needs Xcode's Metal Toolchain component. The Build, UI Tests, and Release workflows install it for each job's Xcode with `xcodebuild -downloadComponent MetalToolchain` before building. An Xcode update needs the component installed again.
- SwiftTerm runs a build tool plugin, which `xcodebuild` refuses to run until it is trusted in Xcode. The `xcodebuild` commands in [AGENTS.md](../AGENTS.md), the [README](../README.md), and the workflows pass `-skipPackagePluginValidation` instead. Building in Xcode asks to trust the plugin once. The workflows also pass `-onlyUsePackageVersionsFromResolvedFile`, so a build fails when `Package.resolved` is out of date.
- The **Build** workflow checks compilation and linking. App launch and test execution are separate checks.
- The `QuetzalUITests` target and its shared scheme capture screenshots of fixed states. Each scenario and appearance is a separate test that fails when its state is not reached, and attaches a PNG named `<scenario>-<appearance>` to the result bundle. Debug builds accept `--ui-fixture <scenario>` and `--ui-appearance <light|dark>`, which replace Git and the agent CLIs with fixture data. In this mode a terminal starts no shell, a command from the chat starts no process, and both show fixed output. The `settings` scenario shows the Settings content in the main window, using the fixture's settings store instead of the user's. Release builds do not contain fixture mode. The shared `Quetzal` scheme builds only the app, and its test action runs only `QuetzalTests`.

- The [UI Tests workflow](../.github/workflows/ui-tests.yml) runs `QuetzalUITests` on macOS 26 and 27 for every pull request and push to `main`. Each job installs the Metal Toolchain, checks that Automation Mode can run without authentication and that Quetzal is idle, and then runs the screenshot tests serially. Test failures fail the job. Each job uploads its result bundle and available screenshots, including those from failed tests.
- A screenshot settles when two consecutive frames match. With a visible progress indicator, the comparison masks the indicator and allows up to three 8-bit levels of difference per channel for its reflections in surrounding surfaces. The tests launch the app with a caret that doesn't blink, so a focused text field settles too.

## Releases

- The [Release workflow](../.github/workflows/release.yml) publishes a commit on `main` to GitHub Releases after both **Build** and **UI Tests** succeed for its push. Pull request runs never publish.
- It publishes only when the app has changed since the last release's tag. App changes are changes to `Quetzal/` except `Quetzal/UIFixture.swift`, to `project.pbxproj`, and to `Package.resolved`. While there is no release tag, the app counts as changed. A change whose checks failed is part of the next release.
- Releases are published one at a time. A commit that a release already contains is not published again, so rerunning the workflow for it does nothing.
- Tags are `v<major>.<minor>.<patch>`. `MARKETING_VERSION` holds `<major>.<minor>` and must be the same in Debug and Release. The patch number is one more than the highest existing tag with that major and minor, or 0 when there is none. To start a new minor or major version, change `MARKETING_VERSION` in a PR.
- The build number is the number of commits in the released commit's history. The workflow passes both values to the build and doesn't commit to `main`.
- [`plan-release.sh`](../.github/scripts/plan-release.sh) decides whether to publish and which version to use. To see its decision for a commit, fetch the tags and run `.github/scripts/plan-release.sh <commit>`.
- The app is archived in Release with Xcode 26.6 for `arm64` only and signed ad hoc, without notarization. The DMG, `Quetzal-<version>.dmg`, contains the app and a link to `/Applications`. The workflow checks the signature, architecture, and version of the app inside the DMG before publishing.
- The release stays a draft until the DMG is attached. Publishing it creates the tag on the commit that was built.
- `GITHUB_TOKEN` can't create a release for a commit whose workflow files differ from those on `main`. If a workflow change is merged before an earlier commit is published, the earlier commit's release can fail, and the next commit that passes both checks includes it.
- If a release run fails, check the repository's releases and tags before rerunning it:
  - The version's tag exists without a release: delete the tag with `git push --delete origin <tag>`, and then rerun all jobs. While the tag exists, the workflow treats the commit as released, so a rerun succeeds without publishing anything.
  - Neither exists: rerun the failed jobs. If another commit was released in the meantime, rerun all jobs instead.
  - Both exist: the release was published with its DMG, and there is nothing to do.

See the [Xcode project](../Quetzal.xcodeproj/project.pbxproj), [Build workflow](../.github/workflows/build.yml), and [Release workflow](../.github/workflows/release.yml).
