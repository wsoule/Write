# Write

A dead-simple Markdown writing app for macOS. One window, one column of text,
and nothing else in the way. It follows the system's light and dark appearance
without a setting of its own.

<img width="878" alt="Write in dark mode" src="docs/images/screenshot-dark.png" />
<img width="878" alt="Write in light mode" src="docs/images/screenshot-light.png" />

This is a native macOS port of [Omawrite](https://github.com/omacom/omawrite),
which is written in Qt Quick and C++ for Omarchy. The typography, palette,
Markdown styling and editing behaviour come from there; the shell is AppKit.

## Install

```sh
brew install --cask wsoule/tap/write-md
```

Or grab `Write.app` from the [latest release](https://github.com/wsoule/Write/releases/latest).
It is a universal, notarized build for macOS 13 or later.

## Build

Requires macOS 13 or later and the Xcode command line tools.

```sh
./bin/build          # builds .build/Write.app
./bin/run            # builds and launches it
./bin/install        # builds and copies to /Applications
./bin/test           # runs the unit tests
```

There is no Xcode project. `Package.swift` is the whole build, and `bin/build`
wraps the resulting executable in an app bundle with `Resources/Info.plist`, the
icon and the bundled fonts. Open the package directly in Xcode (`File > Open`
on the repository folder) if you prefer to work there.

## Writing

The Return key is the one thing worth knowing about. In prose it leaves a blank
line, so paragraphs are separated the way Markdown wants them. In a list or a
quote it continues the list, numbering as it goes, and on an empty item it ends
the list. `⇧⏎` is a plain line break, and inside a fenced code block Return is
left alone. Backspace against a paragraph break removes the whole break, so it
undoes exactly one Return.

Write is modal, like vim. A document opens in **normal** mode: `i` `a` `o`
start writing, `Esc` goes back. `h j k l w b e 0 ^ $ gg G { } f t` move
(with counts: `3w`), `d c y` operate on a motion (`dw`, `d2j`, `yy`),
`x` deletes a character, `p` puts what was last deleted or yanked, `u`
undoes, `.` repeats, `v` and `V` select. `j` and `k` move by display line,
since in prose a line is a paragraph. The footer shows the mode.

The markers around **bold**, *italic*, `code` and [link](https://example.com)
text are collapsed to nothing once they are closed — the text styles itself and
the source stays plain Markdown. Put the caret on or next to a span and its
markers come back, dimmed, so you can edit them; the same goes for a heading's
`#`. Headings scale from H1 down to H6.

Tables keep themselves aligned. Start a line with `|`, type the header cells
and press Return: the `| --- |` row is written for you and the caret moves into
the first cell of a new row. `⇥` and `⇧⇥` move between cells, adding a row past
the last one, and Return on an empty last row ends the table. Every Return or
`⇥` pads the columns again, keeping `:--` / `:-:` / `--:` alignment.

Pasting a URL over selected text turns it into a Markdown link instead of
replacing it.

## Shortcuts

| | |
|---|---|
| `Esc` | Normal mode |
| `i` | Insert mode |
| `⌘N` | New document |
| `⌘O` | Open |
| `⌘K` | Open recent |
| `⌘S` / `⇧⌘S` | Save / Save As |
| `⌘P` | Print |
| `⌘Z` / `⇧⌘Z` | Undo / Redo |
| `⌘F` | Find |
| `⌥⌘F` | Find and Replace |
| `⌘G` / `⇧⌘G` | Next / previous match |
| `⌘B` / `⌘I` / `⌘L` | Bold / italic / link |
| `⌘+` / `⌘-` / `⌘0` | Bigger / smaller / actual size |
| `⌃⌘F` | Full screen |
| `⌘/` | This list |

## What macOS handles

Omawrite implements crash recovery, external-change detection and window
geometry itself. On macOS those belong to `NSDocument`, so `Write` uses them
instead of reimplementing them:

- **Drafts and recovery.** The app autosaves in place, so an unsaved draft
  survives a crash or a force quit and comes back with the window.
- **Versions.** File > Revert To walks back through earlier saves.
- **Files changed by other apps.** An untouched document reloads silently. One
  with unsaved work asks whether to keep your version or reload.
- **Window position, Open Recent, Rename, Move To, Duplicate.** Standard.

Two behaviours are deliberately different from Omawrite. Omawrite follows the
desktop's text-size setting; macOS has no such knob, so the size lives under
`⌘+` / `⌘-` / `⌘0` instead. And Omawrite reads the current Omarchy theme's
colours from `colors.toml`; there is no equivalent here, so the palette is the
one Omawrite falls back to.

## Layout

```
Sources/WriteKit/     Markdown scanning, word count, link and file-name rules.
                      Foundation only, so it is unit tested without a UI.
Sources/Write/        The app: document, window, editor, highlighter, menus.
Tests/WriteKitTests/  Tests for everything in WriteKit.
Resources/            Info.plist, the icon, and the bundled fonts.
bin/                  build, run, test, install, and the icon generator.
```

The editor is an `NSTextView` over a TextKit 1 stack whose `NSTextStorage` is
owned by the document. `MarkdownHighlighter` is the storage's delegate and
restyles the paragraphs an edit touched. Everything it needs to know about
Markdown comes from `MarkdownSyntax`, which is also what the text view uses to
step the caret over collapsed markers — one scan, one set of rules.

## Licence

MIT, carried over from Omawrite; see `LICENSE`.

The bundled iA Writer Mono S is licensed under the SIL Open Font License 1.1
(`Resources/Fonts/OFL.txt`). The font is copyright Information Architects Inc.
and is based on IBM Plex, copyright IBM Corp.
