# Development

How Biblio is built, tested, and released, and what comes next. The requirements are in
[apple/README.md](apple/README.md#specification), and how the shared core works is in [core/README.md](core/README.md).
Delete items under Next as they are resolved.

## Requirements

| Platform | Needs |
|---|---|
| All | Zig 0.17 |
| macOS, iOS, iPadOS | Xcode 26 or later |
| GNOME | GTK 4, libadwaita 1.6 or later, libsecret |
| Android | The Android SDK (API 36), NDK 29.0.14206865 (`sdkmanager "ndk;29.0.14206865"`), and JDK 17 or later; the Gradle wrapper fetches Gradle |
| Windows | The .NET 10 SDK and the Windows App SDK |
| Terminal | Nothing more |

## Building

| Platform | Steps |
|---|---|
| Apple | Open `apple/Biblio.xcodeproj`, choose the **Biblio** scheme, put your signing team in `apple/Local.xcconfig` (one line, `DEVELOPMENT_TEAM = <team ID>`; Git ignores it), and build. Xcode runs `zig build` in `apple/` (see [apple/build.zig](apple/build.zig)), which builds the core, with its `BiblioCore` module, into Xcode's derived files before compiling, even after a clean: only the architectures being built, and in Zig's Debug mode for a Debug build, so the core compiles in seconds. |
| GNOME | `cd gnome && zig build run` |
| Android | `cd android && ./gradlew installDebug` |
| Windows | `cd windows/Biblio && dotnet build -p:Platform=x64`; on a Mac, in a guest, as [windows/README.md](windows/README.md) says |
| Terminal | `cd tui && zig build run` |

To build and run in one step, from the root: `zig build run-mac` opens the Mac app on this Mac,
`zig build run-mac-vm` opens it in a terrarium macOS guest's window (ephemeral; close the window
to stop it), and `zig build run-terminal` runs the terminal app here. Add `-Dmock=books` (or
`video`) for the mock library, and `-Dterrarium=PATH` if `terrarium` isn't on your PATH. The
Mac builds are Debug, each in its own `.zig-cache/xcode/` derived data.

`zig build cross` at the root cross-compiles the core for Linux, Windows, and Android, plus
the GNOME app for Linux, into `zig-out/cross`. The GNOME app builds against Debian sysroots that
[gnome/debian-sysroot.sh](gnome/debian-sysroot.sh) downloads (it needs a POSIX shell, curl, xz,
and zstd), so it also targets 64-bit Raspberry Pi OS.

Details:

* root [build.zig](build.zig): `zig build cross`, and `zig build run-PLATFORM` to build an app and run it here, `run-PLATFORM-vm` in a guest: `run-mac` (Debug, signed by `apple/Local.xcconfig`'s team, opened on this Mac), `run-mac-vm` (Debug, ad hoc, in a `terrarium run` window on `-Dlayer`, default `macos-27.2-quiet`, ephemeral, 4 GB; closing the window stops it), and `run-terminal`; `-Dmock=books|video` runs against the mock library, and `-Dterrarium=PATH` names the terrarium CLI (default from PATH); [tools/run_mac.zig](tools/run_mac.zig) stages a copy of Xcode's build (with the fixtures inside, for the sandbox) and opens it.
* Apple apps build only on macOS; [apple/build.zig](apple/build.zig) builds the core as `lib/PLATFORM/libbiblio.a` and the `BiblioCore` module in `include`, which Xcode builds with `zig build` before compiling, into its derived files (`$DERIVED_FILE_DIR/core`), so a clean build needs no prior step and configurations never share a core; for speed (as in Phonotheque), it builds only Xcode's `ARCHS`, and a Debug configuration builds Zig's Debug (ReleaseFast otherwise).
* CI: [.github/workflows/ci.yml](.github/workflows/ci.yml).

## Project layout

| Folder | Contents |
|---|---|
| `core` | libbiblio, the shared Zig core, its C header, and its [developer guide](core/README.md) |
| `apple` | The SwiftUI app for macOS, iOS, and iPadOS, and [its guide](apple/README.md) |
| `gnome` | The GTK 4 and libadwaita app, in Zig |
| `android` | The Jetpack Compose app, and its Zig JNI shim |
| `windows` | The WinUI 3 app, in C#, and [how to build and test it](windows/README.md) |
| `tui` | The terminal app, in Zig |
| `docs` | [Screenshots](docs/screenshots/README.md) and [external specifications](docs/specifications/README.md) |
| `tools` | Developer tools: [blur.swift](tools/blur.swift) blurs private details in screenshots, and [coming-soon.swift](tools/coming-soon.swift) draws the placeholder sketches, and [gif.swift](tools/gif.swift) turns screen recordings into the README's GIFs |

The apps use the same gateway API as the BiblioCommons web app, and account settings go
through the website's own forms; [NOTES-API.md](NOTES-API.md) lists the endpoints. Requests are
throttled to be gentle on library servers.

## Testing

`zig build test` in `core`, `tui`, and `android/native` runs everything that needs no device
or library. CI ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs those, `zig build
cross`, and each app's build on every push, except one whose commits change only Markdown
files and `docs/`, so there's no need for `[skip ci]`.

- **The mock library:** [core/mock/README.md](core/mock/README.md).
- **Real libraries:** [AGENTS.md](AGENTS.md)'s exploration and testing rules.
- **Guests:** [AGENTS.md](AGENTS.md); the Windows guest in [windows/README.md](windows/README.md),
  and the iOS Simulator in [apple/README.md](apple/README.md).
- **Platforms:** iPhone 13 mini, iPhone 17, iPad mini (6th generation), iPad (A16), and iPod
  Touch (7th generation); Fedora Workstation and Raspberry Pi OS (GNOME);
  phone, foldable, and tablet emulators (Android); Windows 11 x64 and ARM64; Terminal.app and
  GNOME Terminal; narrow layouts (GNOME at 360 px, Android phones, Windows' minimum window).

## Releasing

1. Set the version (`X.Y`) in `MARKETING_VERSION` in `apple/Biblio.xcodeproj` (the build
   number follows it), `appVersion` in `android/app/build.gradle.kts` (`versionCode` follows
   it), `<Version>` in `windows/Biblio/Biblio.csproj`, and `core/src/version.zig` (`X.Y.0`),
   and add a `<release>` to `gnome/data/com.rbrian.Biblio.metainfo.xml`.
2. Rename the changelog's Unreleased section to `X.Y — DATE`.
3. Commit, tag `vX.Y`, and push both to `github`.

## Next

### To build

Bring the GNOME, Android, Windows, and terminal apps to the Apple app's features
([apple/README.md](apple/README.md#specification)), each by its platform's conventions.

| App | Missing |
|---|---|
| GNOME | metainfo screenshots |
| Windows | advanced search |
| Terminal | advanced search; facets beyond format; New Titles' On Order view; About |

| Feature | GNOME | Android | Windows | Terminal |
|---|---|---|---|---|
| Sections | `AdwNavigationSplitView` sidebar | `NavigationSuiteScaffold` | `NavigationView` pane | Tab |
| Item detail | `AdwOverlaySplitView` end pane; `AdwBottomSheet` when narrow | `ListDetailPaneScaffold` | Right-hand pane | Full screen, Esc returns |
| Refresh | Ctrl+R, F5, menu item | `PullToRefreshBox` | `RefreshContainer`, F5 | `r` |
| Multiple selection | Header-bar selection mode, bottom action bar | Long press, contextual top bar | `SelectionMode="Extended"`, `CommandBar` | Space |
| Confirmations | `AdwAlertDialog` | `AlertDialog` | `Flyout` on the control | y/n |
| Notices | `AdwToast` | `Snackbar` | `InfoBar` | Bottom line |
| Library card | Header-bar button, popover | Top-bar action, full screen, raised brightness | Header button, flyout | Account tab |
| Sessions | One per window, Ctrl+N | One per task; split screen on large screens | One per window, Ctrl+N | One per process |
| Guest sign-in | `AdwDialog` of the library's users | Modal bottom sheet | `ContentDialog` | Prompt |
| Drag to hold or search | `GtkDragSource`/`GtkDropTarget` | Within the app; across split screen | `CanDrag`/`AllowDrop` | None |
| Request status | Fading bottom bar | None | Fading status bar | Bottom line |
| About | `AdwAboutDialog` | Settings ▸ About | Version in the sidebar's foot | `--version`, help line |
| Restore at launch | Last windows' logins | Saved state survives process death | Last windows' logins | Last library |
| Branding | Accent color in CSS, contrast-checked | Brand color as scheme seed | Accent color resources | 256-color tint |
| Icon cache | `$XDG_CACHE_HOME/biblio` | `cacheDir` | `LocalCacheFolder` | None |

- **Localization:** Apple has a String Catalog in English only. Add translations, make the
  core's messages localizable, and format dates (due, pickup) with the system locale, by each
  platform's language settings (gettext on GNOME, `strings.xml` on Android, `.resw` on
  Windows), independent of the library account's language.
- **Packaging:** GNOME as a Flatpak on Flathub (x86_64, aarch64) and an RPM spec; Android as a
  signed App Bundle with an adaptive icon; Windows as MSIX for x64 and ARM64 with a winget
  manifest and tile assets; the terminal app as release archives, a Homebrew formula, and an
  RPM spec.

### Open

#### All platforms but Apple

- Item detail's Hold has a pickup location menu; drop it and hold at the preferred location.
- Show a hold's pickup location in item detail below its status, not in list rows.
- Digital holds: say "Ready to check out" (`biblio_digital_hold_status_name` when the hold's
  `digital` is set), hide the pickup location, and offer Check Out (`biblio_check_out`) in item
  detail. Windows and Android carry `digital` already; neither app uses it yet.
- Digital checkouts: say "Checked out until …" and never "Overdue" (the checkout's `digital`),
  and offer Listen Now or Read Now (`biblio_checkout_access_url`) and Return
  (`biblio_return_checkout`, when `can_return`) in item detail.

#### GNOME

- Untested: facets other than Format (the mock has only format), the sign-in retry banner,
  the hold-limit message, Sign In to Place Holds from the selection bar, Add User from the
  sign-in sheet with no saved users, pickup locations after the patron changes, account
  settings, Checked Out and Borrowing History, and the `.deb` and Flatpak packages.
- Cancel Hold's confirmation is an `AdwAlertDialog` centered on the window, not on the button.
- Item detail has no availability line.
- Detail's jacket doesn't fall back to the small image when the large one fails.
- The empty search can still ask for 363 px.

#### Android

- Untested signed in (account, holds, several cards, Code 128, language); card swiping shows
  only cards that signed in since it was added (it stores each card number at sign-in).
- New Titles: tapping the selected Just Arrived or On Order shows both (no `f_on_order`);
  untested against the server.
- Availability labels live in `strings.xml`; a core helper would share them.
- The debug APK is 84 MB.

#### Windows

- Drag from item detail is wired (cover, title, author) but no drop fired in the guest; try
  it on real hardware.
- Untested: catalog Place Holds on a selection, "Filter by" (the mock has no facets beyond
  format), and Use System Language (hidden when the languages match).
- The sort menu doesn't offer `CoreList.Sort`'s Due Date, Status, Server Title, or Author;
  of the new wrappers only `ExactFormatCounts` is called.
- `Views/ItemListView.cs`: `StatusLine` is unused.

#### Apple (found while taking screenshots)

- Retake `iphone-04-detail.png`, `ipad-04-detail.png`, `iphone-03-flow.gif`, and the Holds
  screenshots: item detail has no pickup location menu, and hold rows no longer show the
  pickup location.
- Test New Titles' Not Borrowed toggle: it appears to do nothing.
- A refined format repeats in a row's details when the edition says the same thing ("4K Ultra
  HD Blu-ray · 2024 · 4K Ultra HD Blu-ray"); Android drops it, Apple and the core don't.
- In a window with several cards, a list row shows one card's chip even when more than one card
  holds the title; item detail shows each.
- In a window with several cards, there's no "Card" filter ([apple/README.md](apple/README.md#authentication)), and lists select one item
  at a time (no multiple selection).
- On iPad, with the keyboard up in Search, the sidebar's "Biblio 1.9" footer rides up over the
  New Titles row.
- On iPad, after turning a card off in a two-card window, the status bar stayed up over five
  minutes until a refresh, `FetchStatus.active` above 0. `BiblioClient.run` always pairs
  `began` with `finished`, so a core call hadn't returned; not reproduced against the mock. The
  bar now fades after 20 seconds regardless; find the call (sample the process while it shows).
- The mock's Sanctuary Moon serial has no covers.

#### macOS

- **Squashed rows on a list's first visit.** Borrowing History briefly showed its rows a text
  line high until their covers arrived. The lists now have a minimum row height; confirm it
  against a live library, whose covers load slowly (the mock's never showed it).

#### Ideas and checks

- **Lock-screen barcode.** A Lock Screen control now opens the barcode. Showing it
  automatically when in the library needs a Wallet pass (Code128, not Codabar) or similar.
- **Disclose the throttling report.** Tell users, in the README and the About box or a privacy
  note, that Biblio keeps a local log of 429 and 5xx responses (time, status, method, host,
  masked path, retry delay, requests in flight), that nothing is sent unless they copy and
  share the report, and what the risks are: the log persists on the device until the app is
  deleted, and a copied report names the library host and the times of the user's activity.
- **Check the status bar on an iPod Touch.** The bottom status bar (`TITLE [SIZE KiB]`) is
  checked on the iPhone 13 mini, iPhone 17, iPad mini, iPad (A16), and Mac. No iPod Touch
  simulator exists, so look at it on a device. On iPhone the item sheet covers the bar while
  it loads locations.
- **Other library systems.** Polaris, Sierra, Koha, Aspen, and Evergreen, named in [I Built a
  25,000-Disc Netflix You Can Use for Free](https://www.youtube.com/watch?v=qy2FlFQecd8), as
  possible back ends beside BiblioCommons.
- **Windows test layers.** Replace steps 2 to 5 of [windows/README.md](windows/README.md) with
  terrarium layers, each on the one before (`commit` with `--save` or `--clone`; `squash` to
  flatten), keeping 45 GB free for the install's peak:

  | # | Holds | Kept |
  |---|---|---|
  | 0 | Windows 11 ARM64 ISO, in `~/Developer/Images`, read-only | 8.5 GB measured |
  | 1 | Clean install: user `terra`, the helper (`--accept-license --disk 40`) | 16 to 19 GB measured |
  | 2 | First-run quieting: `windows/no-sleep`, `windows/no-lock`, `windows/edge-quiet`, toasts off, OneDrive stopped | small |
  | 3 | Zig 0.17, the .NET 10 SDK ([guest-setup.ps1](windows/guest-setup.ps1)), and a NuGet cache warmed by `dotnet restore -p:Platform=ARM64`, trimmed with `Dism /StartComponentCleanup` | ≤ 8 GB (7.0 measured untrimmed) |
  | 4 | One offline build (`dotnet build -p:Platform=ARM64 --no-restore -m:1 -nodeReuse:false`) and a run against `BIBLIO_MOCK`, discarded | ≤ 4 GB |

  Rebuild layer 3 when the Zig or .NET version changes, layer 2 when the quieting changes,
  and layer 1 only for a new Windows build. To check: layer 3's size after the trim; whether
  tweaks persist in a saved layer; whether `-nodeReuse:false -m:1` always avoids the
  13-minute first-build stall; whether the toast and OneDrive settings apply, since the helper
  may not run as the logged-in user.

### Not planned

- **Input and output lists for Xcode's "Build libbiblio" phase**, in place of
  `alwaysOutOfDate`: Zig tracks its own inputs and its cached build is quick, while Xcode
  can't list `core/src` without a generated file list, and an incomplete one would let a
  stale library through.
- **Compiling the core once for both its static and shared libraries** (`core/build.zig`):
  linking both from one object loses the start code a Windows DLL needs.
