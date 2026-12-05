# macOS support and builds

- Quetzal is a SwiftUI app with a minimum deployment target of macOS 26.0. The Xcode project and build scheme are both named `Quetzal`.
- The app launches Git and agent CLIs and uses the selected worktree as the agent's working directory. App Sandbox is disabled for both Debug and Release builds of the app target.
- The GitHub Actions **Build** workflow runs on pushes to `main` and on pull requests, but only when they change a Swift file, the Xcode project, or the workflow itself. It has separate macOS 26 and macOS 27 jobs. Each prints the Xcode and SDK versions and builds the app and the `QuetzalUITests` target in Debug with code signing disabled.
- The **Build** workflow checks compilation and linking. App launch and test execution are separate checks.
- The `QuetzalUITests` target and its shared scheme capture screenshots of fixed states. Each scenario and appearance is a separate test that fails when its state is not reached, and attaches a PNG named `<scenario>-<appearance>` to the result bundle. Debug builds accept `--ui-fixture <scenario>` and `--ui-appearance <light|dark>`, which replace Git and the agent CLIs with fixture data. The `settings` scenario shows the Settings content in the main window, using the fixture's settings store instead of the user's. Release builds do not contain fixture mode. The shared `Quetzal` scheme builds only the app, and its test action runs only `QuetzalTests`.

- The [UI Tests workflow](../.github/workflows/ui-tests.yml) runs `QuetzalUITests` on macOS 26 and 27 for every pull request and push to `main`. Each job checks that Automation Mode can run without authentication and that Quetzal is idle, then runs the screenshot tests serially. Test failures fail the job. Each job uploads its result bundle and available screenshots, including those from failed tests.

See the [Xcode project](../Quetzal.xcodeproj/project.pbxproj) and [Build workflow](../.github/workflows/build.yml).
