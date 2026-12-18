# Biblio

Biblio is a patron front-end to BiblioCommons library catalogs: a native SwiftUI app for macOS, iOS, and iPadOS, plus GNOME, Android, Windows, and terminal apps on one Zig core. A guide for agents: what Biblio does is specified in the docs below and in the code, each fact once, and this file restates none.

## Where each part is specified

* **The Apple app** (views, settings, authentication, and design): [apple/README.md](apple/README.md#specification).
* **The core** (libbiblio's C API, lists, borrowing history, formats): [core/README.md](core/README.md); the mock library in [core/mock/](core/mock/README.md).
* **The gateway endpoints used:** [NOTES-API.md](NOTES-API.md).
* **The other apps:** [windows/README.md](windows/README.md), and each app's directory.
* **Building, layout, testing, releasing, and next:** [DEVELOPMENT.md](DEVELOPMENT.md).
* **Screenshots:** [docs/screenshots/](docs/screenshots/README.md).
* **Users' guide:** [README.md](README.md).

## Documentation

* [README.md](README.md) for GitHub, for the apps' users: features, requirements to run, and license (BSD 3-Clause), linking [DEVELOPMENT.md](DEVELOPMENT.md).
* [NOTES-API.md](NOTES-API.md): the BiblioCommons gateway endpoints the app uses.
* [CHANGELOG.md](CHANGELOG.md): user-facing changes per version, tagged `vX.Y` at each version bump.
* [docs/specifications/](docs/specifications/README.md): external specifications.
* [DEVELOPMENT.md](DEVELOPMENT.md), for those working on Biblio: building, project layout, testing, releasing, and next (to build, open, not planned), linking each component's README for its own details; delete items as they're resolved.
* [docs/screenshots/](docs/screenshots): the README's screenshots, one patron's visit from first launch to returns, captured against the fictional mock library (`BIBLIO_MOCK`, [core/mock/](core/mock/README.md)); draw placeholders for apps not yet captured with [tools/coming-soon.swift](tools/coming-soon.swift); turn recordings into GIFs with [tools/gif.swift](tools/gif.swift); blur any private details with [tools/blur.swift](tools/blur.swift); never capture the host Mac's screen.
* keep the specification in [apple/README.md](apple/README.md#specification), the docs above, and this file's map current with each change.

## Exploration and testing

* if logins exist in the Keychain, you may test with those accounts; use caution with persistent changes.
* a .env file, if present, holds login information only for answering the current prompt.
* with a login, you may place and remove holds; find unheld "4K UHD Blu-Ray" items under "On Order"; up to 25 more should hit the "too many holds" error; leave preexisting holds alone.
* you may test changing each account setting, restoring the original value; don't turn borrowing history off on a real account.
* test detecting concurrent sessions with the same login.
* be gentle with the library website to avoid rate limiting.

## Guests and the user's screen

* agents never use `run-mac`, which opens the app on the user's screen; `run-mac-vm` opens a guest window there, so agents use it only when the user asks, and otherwise drive the terrarium tools headless.
* run Linux, Windows, and macOS guests with `terrarium` (the Mac app runs ephemeral from the shared layer `macos-27.2-quiet`, on `macos-27.2-base`, with `--memory 4096`; put the app and mock in with `put`, as the mock README says); avoid emulation and keep retained images small; guests are ephemeral, so [windows/README.md](windows/README.md) says how to rebuild the Windows one.
* test the GNOME, Android, Windows, and terminal apps, and capture their screenshots against `BIBLIO_MOCK`, in a guest.

## Miscellaneous

* delete .zig-cache and zig-out when cleaning up the workspace.
