# annotex

**A LaTeX package for annotating existing PDFs with a semi-transparent coordinate grid, customizable sidebar or book-symmetric in-page note regions, pure-Lua vector-PDF sentence highlighting, auto-floating notes with automatic font-size fitting, and flexible numbering.**

- **Version:** 1.0.0
- **Date:** 2026-12-02
- **License:** LaTeX Project Public License (LPPL) version 1.3c or later
- **Maintainer:** Xufeng Zhang (`zhang.xufeng@foxmail.com`)

---

## Features

1. **Flexible Page Layout (Sidebar or In-Page Annotation Regions)**
   - Load any external PDF after `\begin{document}` with `\annotexload{file.pdf}`.
   - Automatically preserves the exact physical page dimensions of every source page.
   - **Sidebar mode (default):** Appends an extended margin panel (`1/4` of original page width by default; supports both ratios like `0.25`, `1/3` and explicit dimensions like `5cm`) on the `right` (default), `left`, `outer`, or `inner` side.
   - **No-sidebar mode (`sidebar=false`):** Define one or more rectangular annotation areas directly inside blank regions of the original PDF using grid coordinates (`\annotexarea{r1}{c1}{r2}{c2}` or `note-area={r1,c1,r2,c2}`).
   - **Book symmetry (`book=true`):** Automatically mirrors odd-page (recto) annotation regions horizontally onto even (verso) pages.

2. **Semi-Transparent Coordinate Positioning Grid (Default On)**
   - Overlays a uniform semi-transparent positioning layer (`opacity=0.35` by default) over every original PDF page without obscuring source content.
   - Dense edge ticks and row/column numbers along the page borders, major horizontal/vertical grid lines (every 10 units by default), periodic inline coordinate labels (`R10`, `C20`, ...), optional minor grid lines, and dashed frames around user-defined annotation regions when `sidebar=false`.
   - Grid resolution, tick/label density, line intervals, colors, and opacity are all customizable globally or per page.

3. **Three Annotation / Note Modes (inside `\begin{annotexpage}{<page>}`)**
   - **Coordinate notes (`\atxnote{row}{col}{content}`):** Places a translucent, multiply-blended numbered badge (default: yellow circle with black non-bold digit, never obscuring underlying text) at decimal `(row, col)` and typesets rich multi-paragraph/figure-capable notes aligned to that row.
   - **Vector-PDF sentence search & highlight (`\atxquote{sentence}{content}`):** Under LuaLaTeX (requiring **zero `--shell-escape`** and zero external binaries via built-in `pdfe`/`pdfscanner`), locates exact multi-line sentences directly in the vector PDF (supporting English, Latin, ligatures, end-of-line hyphenation, and CJK/UTF-8 text), highlights them in translucent yellow, places a marker beside them, and anchors the note automatically.
   - **Unanchored pure notes (`\atxmemo{content}`):** Adds numbered margin notes without marking the PDF body; automatically pins to the top when first on a page, or follows immediately after the preceding note (or accepts explicit `placement=top|bottom|follow` / `row=...`).
   - Bonus helpers: `\atxhl{sentence}` (standalone vector text highlight/underline/strike) and `\atxrect{r1}{c1}{r2}{c2}` (rectangular callout highlight).

4. **Anti-Collision Auto-Floating, Strict Box Containment & Auto-Fit Font Sizing**
   - Multiple notes on a page automatically float vertically (`cascade` or least-squares `balanced` PAVA) to prevent overlap while staying close to their anchors.
   - Every note is strictly contained and geometrically clipped inside its designated sidebar or annotation box.
   - **Auto-fit (`auto-fit=true`, default):** When notes exceed the vertical capacity of a page's container(s), `annotex` automatically reduces the note font size iteratively so all notes fit cleanly on the same page with zero extra pages.
   - **Forced font size (`auto-fit=false`):** Preserves the exact global or per-page `note-font-size` and cleanly clips excess content at the container boundary.

5. **Flexible Numbering & Unnumbered Lightbulb Icon**
   - Supports global `continuous` numbering (default), `per-page` reset from any starting integer, or `none` (unnumbered).
   - When `numbering=none` (or `numbered=false` on a single note), Type 1 and Type 2 markers display a translucent glowing vector **yellow lightbulb icon** (no enclosing yellow circle).
   - Per-page environments (`\begin{annotexpage}[inherit=false, ...]{p}`) allow complete local customization while preserving continuous numbering across pages by default.

---

## Engine Compatibility

| Engine | Core Features (Grid, Sidebar, Boxes, Book Mode, `\atxnote`, `\atxmemo`, Auto-Fit, Lightbulb) | Native Vector-PDF Text Search (`\atxquote`, `\atxhl`, no `--shell-escape`) |
| --- | :---: | :---: |
| **LuaLaTeX** *(recommended)* | Yes | Yes |
| **pdfLaTeX** | Yes | Graceful fallback (warning) |
| **XeLaTeX** | Yes | Graceful fallback (warning) |

**Dependencies:** LaTeX2e (2021-06-01 or newer), `expl3`, `xparse`, `l3keys2e`, `iftex`, `graphicx`, `xcolor`, `tikz`.

---

## Quick Start

```latex
% Compile with: lualatex mynotes.tex
\documentclass{article}
\usepackage{annotex}

\annotexsetup{
  sidebar        = true,
  sidebar-side   = right,
  sidebar-width  = 0.25,
  grid           = true,   % set grid=false for final reading copy
  opacity        = 0.35,
  note-font-size = 8pt,
  auto-fit       = true,
  numbering      = continuous,
}

\begin{document}
\annotexload{paper.pdf}

\begin{annotexpage}{1}
  \atxmemo{Key takeaway of page 1 (automatically pinned to top).}
  \atxquote{exact sentence from the vector PDF}{Highlighted and annotated!}
  \atxnote{45.5}{62.0}{Coordinate-based note with multi-paragraph support and figures.}
\end{annotexpage}
\end{document}
```

---

## Package Contents

- `annotex.sty` — Main LaTeX3/TikZ package file
- `annotex.lua` — Pure-Lua vector-PDF parser and sentence bounding-box locator (for LuaLaTeX)
- `annotex-doc.tex` / `annotex-doc.pdf` — English user manual and visual showcase
- `annotex-doc-zh.tex` / `annotex-doc-zh.pdf` — Chinese user manual and visual showcase
- `examples/` — Reproducible example `.tex` sources and sample PDFs:
  - `sample-source.tex` / `sample-source.pdf` — 4-page sample article & book target PDF
  - `sample-chart.tex` / `sample-chart.pdf` — Embedded vector figure example
  - `demo-grid.tex` — Positioning grid & custom density showcase
  - `demo-sidebar.tex` — Sidebar, all three note types, figures, and auto-floating
  - `demo-book-boxes.tex` — In-page annotation boxes with `book=true` odd/even mirroring
  - `demo-styles-bulb.tex` — Left sidebar, custom markers, `numbering=none` lightbulb, `inherit=false`
  - `demo-overflow.tex` — Default `auto-fit=true` font shrinking vs. forced font size clipping
- `README.md` — This file
- `CHANGELOG.md` — Release history
- `LICENSE` — LaTeX Project Public License (LPPL) v1.3c
- `Makefile` — Build automation for demos, manuals, and CTAN archive

---

## Installation (Manual / TDS)

If installing manually into your local `TEXMFHOME` tree:

- Copy `annotex.sty` and `annotex.lua` to `TEXMFHOME/tex/latex/annotex/`
- Copy `README.md`, `CHANGELOG.md`, `LICENSE`, `annotex-doc.*`, `annotex-doc-zh.*`, and `examples/` to `TEXMFHOME/doc/latex/annotex/`
- Run `mktexlsr` (if required by your TeX distribution).

---

## License

Copyright (c) 2026 Xufeng Zhang (`zhang.xufeng@foxmail.com`).

This work may be distributed and/or modified under the conditions of the
**LaTeX Project Public License (LPPL)**, either version 1.3c of this license
or (at your option) any later version. See `LICENSE` or
https://www.latex-project.org/lppl.txt for details.
