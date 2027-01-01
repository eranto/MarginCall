# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

MarginCall: a native macOS LaTeX editor (file list, editor, live PDF) built as a single SwiftPM executable target with AppKit, SwiftUI and PDFKit. No third-party dependencies. It compiles documents with the user's local `latexmk` and is designed to be used side by side with Claude Code editing the same project folder. `README.md` is the user-facing feature and key-binding reference; keep it in step when behaviour changes, including its Layout section when a source file is added.

## Commands

    ./build.sh              # release build, assembles and ad hoc signs ./MarginCall.app
    ./build.sh --install    # same, then replaces /Applications/MarginCall.app (ask first)
    open MarginCall.app --args path/to/paper     # run against a folder or a .tex file

- Always build through `build.sh`, not a bare `swift build`. The script keeps build products out of Google Drive (`~/Library/Caches/MarginCall-build`, override with `MARGINCALL_BUILD_DIR`) and, when only the command line tools are installed, pins `SDKROOT` to the newest `MacOSX26.*` SDK because the macOS 27 SDK needs the SwiftUIMacros plugin that ships only with full Xcode.
- A quick compile check without touching `MarginCall.app`: `swift build -c release --build-path ~/Library/Caches/MarginCall-build` (set `SDKROOT` the same way if it fails on `@State`).
- `MarginCall.app` in the repo root is build output, replaced on every build.
- `MARGINCALL_UNIVERSAL=1 ./build.sh` builds arm64 and x86_64 in one binary (needs full Xcode); `MARGINCALL_VERSION=1.2.0` stamps the bundle's version. The script finds the binary with `swift build --show-bin-path`, because a universal build puts it elsewhere.
- `install.sh` is what the README's one-line install runs (piped into bash, so it must not rely on `$0`, `BASH_SOURCE` or the current folder): it downloads `MarginCall.zip` from the latest GitHub release and checks its SHA-256 and signature, or builds from source when there is no release (`--source`, `--release` force one path; `MARGINCALL_APP_DIR` changes the destination). Test it with `MARGINCALL_APP_DIR` pointing at a scratch folder, never against `/Applications`.
- `.github/workflows/ci.yml` builds a universal app and runs `swift test` on every push and pull request. `release.yml` runs when a `v*` tag is pushed: it builds, zips with `ditto`, and publishes `MarginCall.zip` plus `MarginCall.zip.sha256`. `install.sh` depends on those two asset names. Releases are ad hoc signed, not notarized (there is no Developer ID); the tag, minus its `v`, becomes the app version.
- `swift test --build-path ~/Library/Caches/MarginCall-build` runs the unit tests in `Tests/MarginCallTests` (Swift Testing, `@testable import MarginCall`; the empty XCTest summary it also prints is expected). They cover pure helpers only; `EscapeForNoteTests` also compiles each escaped PDF comment with `pdflatex` and skips that part when TeX is not installed (as on CI). Add a test there when fixing a bug in a pure helper. There is no linter. Behaviour that needs the running app is checked with the self-test hooks below.

### Self-test hooks (checks that need the running app)

Environment variables read in `AppDelegate.applicationDidFinishLaunching` (`main.swift`) drive the app without clicking; results go to the trace file. Run the binary directly so the environment reaches it:

    MARGINCALL_DEBUG_LOG=/path/trace.log MARGINCALL_SELFTEST=40 \
      MarginCall.app/Contents/MacOS/MarginCall path/to/paper

| Variable | Exercises |
| --- | --- |
| `MARGINCALL_DEBUG_LOG=<file>` | Enables `debugLog()` tracing (compile start/done, reloads, outside changes) |
| `MARGINCALL_BACKGROUND=1` | Starts without coming to the front. Any `MARGINCALL_SELFTEST…` variable implies it. Set it on every test launch: a window that takes focus receives whatever the author is typing |
| `MARGINCALL_SELFTEST=<line>` | SyncTeX source→PDF from that line, then PDF→source; lists Claude sessions; counts editor characters left without a glyph (must be 0) |
| `MARGINCALL_SELFTEST_COMMENT="quote\|note\|inline or margin"` | Places a PDF comment on the quoted phrase |
| `MARGINCALL_SELFTEST_REFERENCE="key\|phrase in the PDF"` | Expands the key's BibTeX entry, then the reference behind each place the phrase appears in the PDF (a citation such as `[2]`, or words of a reference list entry) |
| `MARGINCALL_SELFTEST_PDFNOTE="phrase in the PDF"` | Logs which note a right-click would offer to delete at each place the phrase appears (with its source line), then at the two ends of the phrase and just above and below its line, then with the phrase selected and with its whole page selected, then deletes the first place's note. Writes to the test project |
| `MARGINCALL_SELFTEST_NOTES=<group>` | Lists notes, removes the first note of that group |
| `MARGINCALL_SELFTEST_REVIEW=<reports file>` (+ `MARGINCALL_SELFTEST_DOI`) | Types, then makes an outside edit with the cursor below it, then types again: logs that the edit was merged without asking, that the cursor kept its place, and that the three are separate undo steps; then that the autosave after an undo is not taken for an outside edit, that a conflict asks and "Use disk version" is undoable, and that touching another source file is not announced while editing it is. Every line of that part should end in `true`, review import, compile, submission checks, letter export, citation lookup. The open file needs `OUTSIDE-EDIT` and `OUTSIDE-REMOVE` marker lines. This one writes to the test project |

The hooks run on fixed timers after launch (the first step at 3 to 4 s; the review hook needs about 30 s, longer with a DOI lookup), act on the first window only, and can be combined in one launch. The app never quits by itself: run it in the background, wait, read the trace, then kill the process. A hook that finds nothing to work on (no PDF yet, phrase not found) logs that or stays silent, so an empty trace means the run failed, not that it passed.

When adding a feature that is hard to check by hand, extend these hooks rather than inventing a new mechanism.

## Architecture

One window per project: `AppDelegate` holds `ProjectWindowController`s, each owning one `ProjectModel`. Menus are built in code in `main.swift` (no nib, no storyboard); menu actions target `ProjectWindowController` through the responder chain.

**`ProjectModel` (`Model.swift`) is the hub.** It is the single `ObservableObject` the SwiftUI views observe, and it owns the two AppKit controllers, `EditorController` (`NSTextView` plus gutter) and `PDFController` (`PDFView` subclass), which SwiftUI embeds through `HostedView`. Features are added as `extension ProjectModel` in their own file, usually alongside a pure helper `enum` and the SwiftUI panel for that feature:

| File | Model extension for | Pure logic it leans on |
| --- | --- | --- |
| `Freshness.swift` | whether the PDF is older than its sources (the dot on Recompile), rebuild after outside edits | `PDFFreshness` |
| `Citations.swift` | Add Citation, `.bib` appends | `CitationLookup`, `BibTeX.swift` |
| `References.swift` | Expand Reference drawer (click or right-click a citation in the source or the PDF; `SyncPDFView.mouseDown` and `LaTeXTextView.mouseDown` intercept the click); keys resolve against `.bib` files, then `\bibitem` lists in `.tex` files and the main file's `.bbl` | `PDFReference`, `BibTeX.swift` |
| `Checks.swift` | submission checks | `PDFChecks`, `SourceChecks` |
| `Referee.swift` | reviewer points, response letter | `ReviewText.swift`, `LineDiff.swift` |
| `Notes.swift`, `Comments.swift` | todo notes list, PDF comments → `\todo`, Delete Note from the PDF's menu (`SyncPDFView.noteProbes` reads the text, `notes(shownIn:)` matches it to source notes) | `NoteScanner`, `NoteStyle`, `PDFNotes`, `NoteEscaping` (tokenizes a typed comment by LaTeX's category codes and escapes what would not compile) |

Because Swift extensions cannot add stored properties, each feature's state is declared in the `ProjectModel` class body in `Model.swift`, grouped under a comment naming the feature file. New project-scoped state must also be cleared in `resetProjectState()`.

The editor and PDF controllers know nothing about the model; they talk back through closures wired in `ProjectModel.init` (`onSaved`, `onDidWrite`, `onSaveFailed`, `completionSource`, `citationInfo`, `onExpandCitation`, `onInverseSync`, `onComment`, `onExpandReference`, `noteDeletion`).

### Disk is the shared state with outside tools

The central design problem is that Claude Code, git and `latexmk` change files under the app. The pieces:

- **Detection:** `FileWatcher` (FSEvents) → `ProjectModel.handleEvents`, plus a 2 s poll and an app-activation check for the open file. Auxiliary extensions (`auxExtensions`) and dotfiles are ignored.
- **Open file:** `EditorController.checkDisk()` returns `.reloaded` (merged in place, undoable, lines flashed) or `.conflict` (unsaved keystrokes exist, so a banner asks). The editor autosaves 1.5 s after typing stops, and at least every 20 s during unbroken typing.
- **Outside edits are accepted as they come.** There is no review queue (it was removed on 2026-12-09 at the author's request; do not bring back an accept/reject step). For the open file the merge is one step on the editor's undo stack, and Cmd-Z is the way back; undoing makes the buffer differ from disk, so the autosave then writes the author's version. Edits to files that are not open are only announced.
- **Undo steps for edits made between events.** `NSUndoManager` groups by event and closes a group only when the application fetches its next event. An edit registered from the file watcher, a timer or a finished helper tool therefore leaves its group open, and the author's next keystroke joins it. `EditorController.endUndoStep()` posts an empty application-defined event so the manager closes the group itself; `applyExternal` and `insert` call it. Do not close groups by hand with `endUndoGrouping()`: the next registration then throws and the app aborts.
- **Whose edit was it:** `seenFiles` maps each source file to a fingerprint (`ProjectModel.fingerprint(of:)`: a hash of the text, or size and date for figures), taken for the whole project at open and updated on every event. `handleEvents` skips an event that leaves the fingerprint as it was, which covers the app's own writes, a `touch`, and a sync client rewriting attributes. Every write the app itself makes must go through `authorWrote(path:text:)` (the editor does this via `onDidWrite`; for files not open in the editor use `writeOwn(_:to:)`, both in `Model.swift`), otherwise the app announces its own write as an outside edit and rebuilds for it. Renaming and trashing from the file list move or clear the entry for the same reason.
- **Banners** (`model.banner`, `showBanner`) announce a merged outside edit, a changed file that is not open, a conflict (unsaved keystrokes when the file changed: the one case that still asks), and a failed save. They float over the top of the editor as an overlay and fade after 8 s, except a conflict; do not put them back in the layout where they push the source down.
- **Builds:** `compile()` runs `latexmk -synctex=1 -interaction=nonstopmode -file-line-error` in the main file's directory, in place. `compileWhenQuiet()` first checks `TeX.foreignBuildRunning` (pgrep + lsof on cwd) and waits if another `latexmk` is running there. A PDF that changes while the app is not compiling is treated as a foreign build and reloaded. `TeX.environment` sets `max_print_line=1000` so log lines stay unwrapped, which `LogParser` depends on.

### Launching Claude Code

`ClaudeSessions.swift` lists earlier sessions by reading `~/.claude/projects/<encoded project path>/<uuid>.jsonl` (also trying the `/private`-prefixed path). `ProjectModel.openClaudeCode(arguments:prompt:)` at the end of `Model.swift` writes a self-deleting `.command` script to the temporary directory and opens it in Terminal. Nothing free-form may reach that shell: the only accepted arguments are none, `--continue`, or `--resume <uuid>`, and a prompt travels through a temporary file and the `MARGINCALL_PROMPT` environment variable, never interpolated into the command line. Every launch also passes `claudeContext()` (the open file, the main document, and an instruction to edit the files of this folder) the same way, through `MARGINCALL_CONTEXT` and `--append-system-prompt`. Keep both rules when adding ways to start a session. File names put into the context are stripped of control characters and line breaks first, since a name is the project's own data.

### Conventions that are easy to break

- Paths are compared as strings, so normalize with `normPath`/`normURL` (`Support.swift`) before storing or comparing; `/tmp` vs `/private/tmp` and symlinks otherwise cause missed matches.
- Text positions are UTF-16 (`NSRange`, `NSString`) throughout, matching `NSTextView`. Lines are 1-based in the UI, issues and notes, and 0-based inside `LineHunk`.
- Read source files with `readTextFile` (UTF-8 with Latin-1 fallback) and write back in the encoding that was read. Write project files with `writeTextFile`/`writeFileSafely` (`Support.swift`), never a bare `Data.write`: they replace the file in one step, keep its permissions and attributes, and write through symlinks.
- Paths that come from the project's own data (the TeX log, SyncTeX, `reviews.json`) are untrusted: open them with `openFile(_:allowExternal: false)` and keep them inside the project. Only the types in `externalViewExtensions` are ever handed to another app by a click.
- Helper tools run through `runTool`, which has a timeout; pass a short one for calls made on the main thread.
- Background work (PDF checks, baseline snapshots, bibliography parsing) hops to a global queue and back to main; several refreshers use a `…Generation` counter to drop stale results. All model state is mutated on the main thread.
- `EditorController.highlight` resets attributes in `didProcessEditing`, after the text storage has already substituted fonts for scripts the monospaced font lacks. It must end with `fixFontAttribute(in:)`, or Hebrew, Arabic and CJK text becomes invisible.
- Colours, fonts and button styles come from `Theme` (`Theme.swift`); do not hard-code them in views.
- Preferences (`autoCompile`, `compileOnOutsideEdit`, `engine`, `editorFontSize`, `recentProjects`) live in `UserDefaults`. So do three per-project settings, as dictionaries keyed by the project root path: `mainFiles` (the chosen main document), `checkSettings` and `trustedLatexmkrc`. Per-project data lives in `<project>/.margincall/` (`reviews.json`); the response letter is written to `<project>/response-letter.md`.
- The author's own edits compile only on explicit Recompile unless "Compile Automatically" is on. Preserve that: new code paths should call `scheduleCompile`/`compileWhenQuiet` only behind `autoCompile`. The one exception is an outside edit to a source file, which goes through `compileAfterOutsideEdit()` and compiles unless `compileOnOutsideEdit` (on by default) is switched off.
- `pdfOutOfDate` (`Freshness.swift`) drives the orange dot on the Recompile button. It compares the files listed in the document's `.fls`, plus `.bib` files, against the PDF, or against the start of the app's last successful build. Call `refreshFreshness()` after anything that can change the answer (a write, an outside edit, a build, a PDF reload, a change of file or main document).
- Every path that starts `latexmk` in a project folder (compile, clean) must pass `latexmkrcIsTrusted` first: a project's `latexmkrc` is arbitrary Perl, trusted per folder and per content hash (`trustedLatexmkrc` in `UserDefaults`). A self-test run against a project with an untrusted `latexmkrc` stops at that prompt.
- Network access is limited to the Add Citation lookup (doi.org, Crossref, arXiv), sending only what the author typed. The README promises this; do not add other network calls. The reference drawer's Google Scholar and DOI buttons only hand a URL to the browser with `NSWorkspace.open`.
- `PDFPage.characterIndex(at:)` does not line up with offsets into `PDFPage.string`. To read text at a spot, work from selections and their bounds (`selection(for:)`, `selectionsByLine()`), as `PDFReference` does.
- Text read from the PDF does not come in reading order where a margin note sits beside a paragraph: the note's lines alternate with the paragraph's, and wrapped lines are joined by a space or a line break unpredictably. `PDFNotes.find` therefore matches a note in pieces, on letters and digits only. Keep that in mind before comparing PDF text with source text by plain substring. Lines read together through one `selection(for:)` can also come back glued with nothing between them; split with `selectionsByLine()` first.

## Repository notes

- This folder lives in Google Drive and is a git repository published at github.com/eranto/MarginCall (public). `MarginCall.app` and `backups/` are git-ignored. `backups/<yyyymmdd>-before-<what>/` holds hand-made snapshots of source files taken before larger changes; treat them as history, do not edit them, and take a new snapshot of the files you are about to change before a substantial rewrite.
- `scripts/make-icon.swift` regenerates `Resources/AppIcon.icns`; `build.sh` runs it only when the icon is missing.
- Minimum deployment target is macOS 13 (`Package.swift` and `Resources/Info.plist` must agree).
