# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

MarginCall: a native macOS LaTeX editor (file list, editor, live PDF) built as a single SwiftPM executable target with AppKit, SwiftUI and PDFKit. No third-party dependencies. It compiles documents with the user's local `latexmk` and is designed to be used side by side with Claude Code editing the same project folder. `README.md` is the user-facing feature and key-binding reference; keep it in step when behaviour changes (its Layout section currently omits `Notes.swift`, `Comments.swift` and `ClaudeSessions.swift`).

## Commands

    ./build.sh              # release build, assembles and ad hoc signs ./MarginCall.app
    ./build.sh --install    # same, then replaces /Applications/MarginCall.app (ask first)
    open MarginCall.app --args path/to/paper     # run against a folder or a .tex file

- Always build through `build.sh`, not a bare `swift build`. The script keeps build products out of Google Drive (`~/Library/Caches/MarginCall-build`, override with `MARGINCALL_BUILD_DIR`) and, when only the command line tools are installed, pins `SDKROOT` to the newest `MacOSX26.*` SDK because the macOS 27 SDK needs the SwiftUIMacros plugin that ships only with full Xcode.
- A quick compile check without touching `MarginCall.app`: `swift build -c release --build-path ~/Library/Caches/MarginCall-build` (set `SDKROOT` the same way if it fails on `@State`).
- `MarginCall.app` in the repo root is build output, replaced on every build.
- There is no test target and no linter. Verification is done with the self-test hooks below.

### Self-test hooks (the only automated checks)

Environment variables read in `AppDelegate.applicationDidFinishLaunching` (`main.swift`) drive the app without clicking; results go to the trace file. Run the binary directly so the environment reaches it:

    MARGINCALL_DEBUG_LOG=/path/trace.log MARGINCALL_SELFTEST=40 \
      MarginCall.app/Contents/MacOS/MarginCall path/to/paper

| Variable | Exercises |
| --- | --- |
| `MARGINCALL_DEBUG_LOG=<file>` | Enables `debugLog()` tracing (compile start/done, reloads, changes, baselines) |
| `MARGINCALL_SELFTEST=<line>` | SyncTeX source→PDF from that line, then PDF→source; lists Claude sessions |
| `MARGINCALL_SELFTEST_COMMENT="quote\|note\|inline or margin"` | Places a PDF comment on the quoted phrase |
| `MARGINCALL_SELFTEST_NOTES=<group>` | Lists notes, removes the first note of that group |
| `MARGINCALL_SELFTEST_REVIEW=<reports file>` (+ `MARGINCALL_SELFTEST_DOI`) | Simulated outside edit, accept/reject, review import, compile, submission checks, letter export, citation lookup. The open file needs `OUTSIDE-EDIT` and `OUTSIDE-REMOVE` marker lines. This one writes to the test project |

When adding a feature that is hard to check by hand, extend these hooks rather than inventing a new mechanism.

## Architecture

One window per project: `AppDelegate` holds `ProjectWindowController`s, each owning one `ProjectModel`. Menus are built in code in `main.swift` (no nib, no storyboard); menu actions target `ProjectWindowController` through the responder chain.

**`ProjectModel` (`Model.swift`) is the hub.** It is the single `ObservableObject` the SwiftUI views observe, and it owns the two AppKit controllers, `EditorController` (`NSTextView` plus gutter) and `PDFController` (`PDFView` subclass), which SwiftUI embeds through `HostedView`. Features are added as `extension ProjectModel` in their own file, usually alongside a pure helper `enum` and the SwiftUI panel for that feature:

| File | Model extension for | Pure logic it leans on |
| --- | --- | --- |
| `Changes.swift` | reviewing outside edits | `LineDiff.swift` |
| `Citations.swift` | Add Citation, `.bib` appends | `CitationLookup`, `BibTeX.swift` |
| `Checks.swift` | submission checks | `PDFChecks`, `SourceChecks` |
| `Referee.swift` | reviewer points, response letter | `ReviewText.swift` |
| `Notes.swift`, `Comments.swift` | todo notes list, PDF comments → `\todo` | `NoteScanner`, `NoteStyle` |

Because Swift extensions cannot add stored properties, each feature's state is declared in the `ProjectModel` class body in `Model.swift`, grouped under a comment naming the feature file. New project-scoped state must also be cleared in `resetProjectState()`.

The editor and PDF controllers know nothing about the model; they talk back through closures wired in `ProjectModel.init` (`onSaved`, `onDidWrite`, `completionSource`, `citationInfo`, `onInverseSync`, `onComment`).

### Disk is the shared state with outside tools

The central design problem is that Claude Code, git and `latexmk` change files under the app. The pieces:

- **Detection:** `FileWatcher` (FSEvents) → `ProjectModel.handleEvents`, plus a 2 s poll and an app-activation check for the open file. Auxiliary extensions (`auxExtensions`) and dotfiles are ignored.
- **Open file:** `EditorController.checkDisk()` returns `.reloaded` (merged in place, undoable, lines flashed) or `.conflict` (unsaved keystrokes exist, so a banner asks). The editor autosaves 1.5 s after typing stops.
- **Whose edit was it:** two dictionaries keyed by path. `lastSeen` is the text last read from or written to disk; `baselines` is the text the author last accepted. Pending changes are `LineDiff.hunks(baselines → lastSeen)`. Every write the app itself makes must go through `authorWrote(path:text:)` (the editor does this via `onDidWrite`; for files not open in the editor use `writeOwn(_:to:)`), otherwise the app's own write shows up as an outside edit to review. When the author types in a file with pending changes, `LineDiff.rebase` carries their edit into the baseline.
- **Builds:** `compile()` runs `latexmk -synctex=1 -interaction=nonstopmode -file-line-error` in the main file's directory, in place. `compileWhenQuiet()` first checks `TeX.foreignBuildRunning` (pgrep + lsof on cwd) and waits if another `latexmk` is running there. A PDF that changes while the app is not compiling is treated as a foreign build and reloaded. `TeX.environment` sets `max_print_line=1000` so log lines stay unwrapped, which `LogParser` depends on.

### Conventions that are easy to break

- Paths are compared as strings, so normalize with `normPath`/`normURL` (`Support.swift`) before storing or comparing; `/tmp` vs `/private/tmp` and symlinks otherwise cause missed matches.
- Text positions are UTF-16 (`NSRange`, `NSString`) throughout, matching `NSTextView`. Lines are 1-based in the UI, issues and notes, and 0-based inside `LineHunk`.
- Read source files with `readTextFile` (UTF-8 with Latin-1 fallback) and write back in the encoding that was read. Write project files with `writeTextFile`/`writeFileSafely` (`Support.swift`), never a bare `Data.write`: they replace the file in one step, keep its permissions and attributes, and write through symlinks.
- Paths that come from the project's own data (the TeX log, SyncTeX, `reviews.json`) are untrusted: open them with `openFile(_:allowExternal: false)` and keep them inside the project. Only the types in `externalViewExtensions` are ever handed to another app by a click.
- Helper tools run through `runTool`, which has a timeout; pass a short one for calls made on the main thread.
- Background work (PDF checks, baseline snapshots, bibliography parsing) hops to a global queue and back to main; several refreshers use a `…Generation` counter to drop stale results. All model state is mutated on the main thread.
- Colours, fonts and button styles come from `Theme` (`Theme.swift`); do not hard-code them in views.
- Preferences (`autoCompile`, `engine`, `editorFontSize`, recents) live in `UserDefaults`. Per-project data lives in `<project>/.margincall/` (`reviews.json`); the response letter is written to `<project>/response-letter.md`.
- Compiling is off by default and only happens on explicit Recompile unless "Compile Automatically" is on. Preserve that: new code paths should call `scheduleCompile`/`compileWhenQuiet` only behind `autoCompile`.
- Every path that starts `latexmk` in a project folder (compile, clean) must pass `latexmkrcIsTrusted` first: a project's `latexmkrc` is arbitrary Perl, trusted per folder and per content hash (`trustedLatexmkrc` in `UserDefaults`). A self-test run against a project with an untrusted `latexmkrc` stops at that prompt.
- Network access is limited to the Add Citation lookup (doi.org, Crossref, arXiv), sending only what the author typed. The README promises this; do not add other network calls.

## Repository notes

- This folder lives in Google Drive and is a git repository published at github.com/eranto/MarginCall (public). `MarginCall.app` and `backups/` are git-ignored. `backups/<yyyymmdd>-before-<what>/` holds hand-made snapshots of source files taken before larger changes; treat them as history, do not edit them, and take a new snapshot of the files you are about to change before a substantial rewrite.
- `scripts/make-icon.swift` regenerates `Resources/AppIcon.icns`; `build.sh` runs it only when the icon is missing.
- Minimum deployment target is macOS 13 (`Package.swift` and `Resources/Info.plist` must agree).
