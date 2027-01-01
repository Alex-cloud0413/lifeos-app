# Life · OS 3.0 Personal Edition

[中文](README.md) · [Resume development](docs/resuming-development.md) · [Support](docs/support.md#english) · [Privacy](docs/privacy.md#english)

Manage lists, tasks and images on Mac and iPhone. The app opens to Today, including unfinished tasks carried forward from earlier days. Both devices work offline and sync through the same Apple Account’s private CloudKit database when connected. The interface is primarily in Chinese.

- **Tasks** include an inbox, custom lists, one level of subtasks, checklists, repeating schedules and reminders. Insert multiple images into a rich-text description at once.
- **Calendar** lets you drag tasks into day and week schedules. The year view shows task density by original planned date in blue and completions by actual completion date in green.
- **Quick capture** works through ⌘⇧Space on Mac, Home Screen widgets and Shortcuts on iPhone, and the system share sheet for images on both platforms.
- **Local agents** can use the optional Mac command-line interface. The interface now supports the ledger. Optional model-assisted reports and chat share settings across devices. See the [3.0 guide](docs/3.0.md).

[Mac tasks](docs/previews/four-mac-tasks.png) · [Today on iPhone](docs/previews/four-phone.png) · [Year view](docs/previews/four-year-light.png) · [3.0 requirements](docs/requirements-3.0.md) · [Original 66 requirements](<Life · OS 需求确认稿.md>)

## Local preview

[iOS App Store build 36](docs/app-store.md) uses the existing MoneyNote listing and ledger. The personal edition uses a separate development container. Its data is not automatically merged into the store edition.

The `main` branch includes the Mac and iPhone apps, CLI and tests for 3.0.0 (build 35). To update an existing checkout, run `git switch main && git pull --ff-only origin main` after saving your work. For a fresh checkout, run the following commands in the directory where you want to keep the project.

```sh
git clone --branch main https://github.com/Alex-cloud0413/lifeos-app.git
cd lifeos-app
```

Install the full version of Xcode with the macOS and iOS SDKs. Both previews were tested with Xcode 27.3. The minimum deployment targets are macOS 14 and iOS 17.

```sh
zsh scripts/build-personal.sh
open build/mac/Build/Products/Preview/Dayline.app
```

The script also builds the iPhone Simulator app at `build/ios/Build/Products/Preview-iphonesimulator/Dayline.app` and the Mac CLI at `build/lifeos`. Preview uses a separate local store with CloudKit and shared containers disabled. Preview data does not transfer automatically to a signed build.

## Device builds and iCloud

For a new installation, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and fill in your Apple team, bundle ID, CloudKit container, App Group and URL scheme. Keep the Preview overrides and leave the local file out of Git. To resume an existing installation, preserve its identifiers and cloud environment.

Build the `Dayline-Mac` and `Dayline-iOS` schemes in Debug. Both devices need the same Apple Account, CloudKit container and environment. Check the App Group entitlements for the host apps, share extensions and widget. See [signing and iCloud setup](docs/building.md).

SwiftData syncs the full change history. A separate `LifeOSRecent` record speeds up foreground updates. `LifeOSImage` stores thumbnails and originals separately, so a task can arrive before its full-resolution images. See the [foreground sync results](docs/foreground-sync.md) and [two-image tests](docs/image-sync.md).

## Local agents

On Mac, open Settings → Local Agent → Enable Connection (「设置 → 本地 Agent → 启用连接」) and confirm. Local processes running as your Mac user can then read and modify all tasks and attachments through a Unix socket. Only enable this for tools you trust. For a signed build, set `LIFEOS_BUNDLE_ID` and `LIFEOS_URL_SCHEME` to match your app before running these read-only checks.

```sh
build/lifeos status
build/lifeos lists
build/lifeos tasks --view today
build/lifeos history --limit 10
```

Run `build/lifeos help` to list commands. A successful write confirms local storage. Read the task back on the other device to confirm sync. See the [CLI reference](docs/cli.md) and [agent workflow](docs/agent-workflow.md) for batch creation, attachments and undo.

## Regression checks

After building the previews, run these commands from the repository root.

```sh
swift test
zsh scripts/verify-inline-images.sh
zsh scripts/verify-mac-share.sh
zsh scripts/verify-calendar-widget.sh build/ios/Build/Products/Preview-iphonesimulator/Dayline.app
python3 scripts/check-personal.py
```

The final command exercises an isolated Mac preview store through the CLI. To test backup transfer, boot a dedicated iPhone simulator named `Life OS Preview` and run `python3 scripts/check-personal.py --simulator <UDID>` with its simulator ID. The script installs the preview, restores synthetic tasks and two original images, then exports and compares them.

GitHub Actions runs the core tests and builds the Mac preview and CLI. See the [validation record](docs/personal-development.md) for UI, image sync and device coverage.

[Architecture](docs/architecture.md) · [Interaction research](docs/REA-TickTick.md) · [Assets](docs/assets.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [MIT](LICENSE)
