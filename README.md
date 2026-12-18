# MarginCall

A native macOS LaTeX editor: file list, editor, live PDF. Projects are plain folders, built with
your local MacTeX (`latexmk`), so your paper never leaves the machine. The one network feature is Add
Citation, which sends only what you type into its box to doi.org, Crossref or arXiv. The Google Scholar and DOI
buttons of the reference drawer open your browser; the app itself sends nothing.

## Install

    curl -fsSL https://raw.githubusercontent.com/eranto/MarginCall/main/install.sh | bash

This puts MarginCall in /Applications. It downloads the latest release (Apple silicon and Intel in one app)
and checks it against the published checksum; when there is no release to download it builds the app from
source instead, which needs the Xcode command line tools (`xcode-select --install`). Requires macOS 13 or
later, and MacTeX to compile documents.

- `... | bash -s -- --source` always builds from source; `--release` never does.
- `MARGINCALL_APP_DIR=~/Applications` installs somewhere else.
- To update, run the same command again. To uninstall, drag MarginCall out of /Applications.
- The app is signed ad hoc, not notarized by Apple. Installed through the script it opens normally. If you
  download `MarginCall.zip` from the Releases page in a browser instead, macOS refuses to open it the first
  time: allow it under System Settings > Privacy & Security > Open Anyway.

## Build from a checkout

    git clone https://github.com/eranto/MarginCall.git && cd MarginCall
    ./build.sh                             # builds ./MarginCall.app
    ./build.sh --install                   # builds and copies it to /Applications
    open -a MarginCall path/to/paper       # a folder or a .tex file

Intermediate build products go to `~/Library/Caches/MarginCall-build`, not into the checkout.

## Working with Claude Code

- The project folder is watched (FSEvents plus a 2 s poll as a fallback). When any tool edits the
  open file, the editor merges the change in place, flashes the changed lines, and recompiles (switch "Compile After Outside Edits" off to stop that).
  The merge is accepted as it comes: nothing asks you to approve it, and a short note says how many lines changed.
  It is one step on the undo stack, so Cmd-Z takes the whole outside edit back (and the next autosave writes
  your version to disk again).
- When another file changes, a short note offers to show it, and the PDF is rebuilt, unless "Compile After Outside
  Edits" is off. Edits to files that are not open are not undoable from MarginCall; use git or ask the tool that made them.
- If the file changes on disk while you have unsaved keystrokes (the editor autosaves after a 1.5 s pause in typing,
  so this window is small), a banner over the top of the editor asks which version to keep. Nothing is overwritten silently.
- Saves replace the file in one step, so a crash or a full disk cannot leave a half-written paper. If a
  save fails, a banner says why and the edits stay in the editor; closing the window, quitting or
  switching files asks before dropping edits that could not be saved.
- If Claude Code runs its own `latexmk` in the folder, MarginCall waits for it to finish instead of
  building on top of it, then picks up the new PDF.
- The "Claude Code" button (Shift-Cmd-K) opens Terminal in the project folder and starts `claude`.
  The session is told which file is open in the editor, and to make edits to "the paper" in this folder's files
  (so they show up in the editor) instead of in a copy elsewhere.
- Builds happen in place, so `main.log` and `main.pdf` are where Claude Code expects them.

## Citations

Cite (Shift-Cmd-B) takes a DOI, an arXiv identifier or link, or a title, looks the paper up, shows the BibTeX
for you to edit, and appends it to the `.bib` file the document loads, with a key like `toch2012privacy`. It
can insert the `\cite` at the cursor, and tells you when the paper is already in the bibliography. Hover a
citation key in the source to see its reference.

Click a citation, in the source or in the PDF, to slide a drawer up from the bottom of the pane (right-click
and Expand Reference does the same, and also works on an entry in the reference list). In the PDF, following
the citation's link to the reference list moved to the right-click menu, as Go to Reference List. In the
source it shows the BibTeX entry as it stands in the `.bib` file, or the `\bibitem` when the reference list is
written out in the document (or its `.bbl`), with a button to open the file there. In the
PDF it shows the full citation as the reference list prints it: right-click a citation link, a bracketed number
such as [12], or an entry in the reference list itself. The drawer can search Google Scholar for the reference,
open its DOI when the entry has one, and copy the text; the cross closes it.

## Submission checks

Review > Run Submission Checks (Shift-Cmd-U), or the Submission checks tab of the log. Set the page limit and
whether it counts the references; turn on Double-blind for the anonymity checks. Click a result to go to the
line or page. It checks: compile errors and a stale PDF, page count, paper size, leftover `\todo` notes,
undefined and duplicate references, `??` and placeholder text in the PDF, lines past the margin, the
bibliography (duplicate keys, the same paper twice, cited entries missing fields, cited keys with no entry,
entries never cited), and whether every font is embedded. With Double-blind on: author names in the PDF, the
PDF's author metadata, acknowledgements, funding, phrases such as "our previous work", and links to GitHub,
OSF and the like. The checks read text, so they miss what is only in a figure.

## Reviewer responses

Review > Import Reviews… takes the pasted referee reports and splits them into points, grouped by reviewer.
Each point is linked to the passage it seems to be about: a section, figure or table it names (resolved
through the `.aux` file), a phrase it quotes, or otherwise the paragraph sharing its rarer words. The link is
a guess; right-click a point to link it to the paragraph at the cursor instead. From the Reviews tab you can
write an answer, mark a point addressed, or hand it to Claude Code. Letter writes `response-letter.md` with
every point, your answer, and the before and after of the linked passage; once written it is rewritten
whenever the paper or an answer changes. Points are stored in `.margincall/reviews.json` in the project.

## Keys

| Key | Action |
| --- | --- |
| Cmd-Return | Save and recompile |
| Cmd-S | Save (also recompiles when "Compile Automatically" is on) |
| Cmd-. | Stop the build |
| "Show in PDF" button, Opt-Cmd-Right | Scroll the PDF to the cursor's line and highlight it |
| "Show in source" button, Opt-Cmd-Left | Jump the editor to the source of the last spot clicked in the PDF, or of the middle of the visible page |
| "Comment" button, Shift-Cmd-M, or right-click in the PDF | Write a comment on the selected PDF text (or the clicked spot); it is inserted in the source as `\todo{…}`, `\todo[inline]{…}`, or a note macro the document defines |
| Cmd-T (also Cmd-Return) | Recompile. Your own edits are compiled only on Recompile, unless "Compile Automatically" is switched on |
| Right-click a note in the PDF | Delete Note removes it from the source too (undo with Cmd-Z when its file is open). With text selected, the menu offers to delete every note the selection covers, after showing the list. The PDF updates on the next compile |
| Notes tab in the sidebar, Shift-Cmd-T | Every todo note in the project, grouped by signature or label; click to jump, hover for Resolve with Claude and Remove |
| Double-click or Cmd-click in the PDF | Jump to that exact source line. Never opens another application: where SyncTeX points at a temporary file (the `comment` package's `comment.cut`, used by the PoPETs template), the clicked words are searched for in the main document instead |
| Esc or Ctrl-Space | Complete commands, `\cite` keys, `\ref` labels, file names |
| Cmd-/ , Cmd-B, Cmd-I | Toggle comment, `\textbf`, `\textit` |
| Cmd-F, Opt-Cmd-F | Find, find and replace |
| Shift-Cmd-L | Errors, warnings, raw log |
| Ctrl-Cmd-S | Show or hide the file list |

## Details

- Main document: the `.tex` with `\documentclass` (preferring `main.tex`); change it by
  right-clicking a file. A `% !TEX root = ...` line in a sub-file is honoured.
- File list: clicking a text file opens it in the editor; a PDF or an image opens in its default app.
  Any other kind of file (a script, an installer) is only selected in the Finder, so a click never runs
  something that came with a project. "Open in Default App" in the right-click menu still opens anything.
- Engine: automatic (XeLaTeX when the preamble loads `fontspec`, `polyglossia` or `bidi`, or a
  `% !TEX program = ...` line says so; otherwise pdfLaTeX). Override it from the arrow next to
  Recompile. A `latexmkrc` that sets `pdf_mode` wins.
- Compiling: your own edits are compiled when you press Recompile. "Compile Automatically", in the arrow next to
  Recompile and in the Typeset menu, turns on compiling after saves and on opening a project. Edits made by
  another program (Claude Code, git) are compiled without asking; "Compile After Outside Edits", in the same
  arrow menu, turns that off.
- An orange dot on the Recompile button means the PDF is older than the source: a file the document reads, or a
  `.bib` file, was saved after the PDF was built, or the last build failed. Hover the button to see which file.
- Project `latexmkrc`: latexmk runs a project's own `latexmkrc` as a script on every build. The first
  time such a project would be compiled (or cleaned), MarginCall asks whether you trust it, and asks
  again if the file changes. Until you agree, nothing is compiled.
- Note macros: a one-line `\newcommand` that wraps `\todo`, such as
  `\newcommand{\claude}[1]{\todo[color=violet!25]{#1}}`, is highlighted in the source in its own `color=`
  (xcolor base names, `\definecolor`, `\colorlet` and mixes; other names fall back to the `\todo` yellow).
- Coloured text: the source shows text in the colour the PDF gives it. This covers `\textcolor`,
  `{\color{…} …}`, `\colorbox`, `\hl`, `\sout` and `\uline`, and any of the document's own macros whose
  body does one of these to its argument, such as latexdiff's `\DIFdel` (red, struck out) and `\DIFadd`
  (blue, underlined) or `\newcommand{\rev}[1]{\textcolor{rev}{#1}}`. Colours the editor cannot read
  against its background are lightened in Dark Mode or darkened in Light Mode. Names from xcolor's
  `dvipsnames`/`svgnames` options are not known and are left uncoloured.
- Auxiliary files are hidden from the file list, not deleted. "Remove Auxiliary Files" runs
  `latexmk -c`.

## Layout

    Sources/MarginCall/   main.swift (app, menus), Model.swift (project, build, watching),
                       Editor.swift, PDFPreview.swift, Views.swift, LogParser.swift,
                       Theme.swift (colours, button styles), FileWatcher.swift, Support.swift,
                       Citations.swift + BibTeX.swift (lookup, .bib parsing),
                       References.swift (reference drawer, reading citations out of the PDF),
                       Notes.swift (notes list, deleting notes from the list or the PDF),
                       Comments.swift (PDF comments written into the source),
                       NoteEscaping.swift (makes a typed comment safe inside \todo{…}),
                       ClaudeSessions.swift (earlier Claude Code sessions of the folder),
                       Checks.swift (submission checks),
                       Freshness.swift (is the PDF older than the source),
                       Referee.swift + ReviewText.swift + LineDiff.swift (reviewer responses)
    Tests/MarginCallTests/ unit tests for the pure helpers (swift test)
    Resources/         Info.plist, AppIcon.icns
    scripts/           make-icon.swift
    build.sh           builds MarginCall.app (intermediate products go to ~/Library/Caches/MarginCall-build)
    install.sh         installs from GitHub: the latest release, or a build from source
    .github/workflows/ ci.yml builds and tests every push; release.yml publishes MarginCall.zip when a v* tag is pushed

## License

MIT, see `LICENSE`.
