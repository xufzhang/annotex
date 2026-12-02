# Changelog

All notable changes to the `annotex` LaTeX package are documented here.

## [1.0.0] - 2026-12-02

### Added
- Initial CTAN release of `annotex` (`annotex.sty` + `annotex.lua`).
- External PDF loading via `\annotexload` with exact per-page physical dimension preservation and automatic remaining-page flushing (`\annotexflush` / `auto-flush`).
- Configurable extended sidebar (`sidebar=true`, default `0.25` width ratio or fixed TeX dimension, `right`/`left`/`outer`/`inner`) and in-page annotation region boxes (`sidebar=false`, `\annotexarea`, `note-area`) with automatic book-mode even/odd horizontal mirroring (`book=true`).
- Semi-transparent coordinate positioning grid overlay (default on, global `opacity=0.35`), dense border ticks and row/column labels, major/minor grid lines, periodic inline coordinate labels, and in-page region frames.
- Per-page annotation environment `\begin{annotexpage}[<options>]{<page>}` supporting full local overrides (`inherit=false` and local `\annotexsetup` / `\annotexarea`) while preserving continuous numbering by default.
- Three core note commands:
  - `\atxnote` — decimal `(row, col)` coordinate marker + aligned multi-paragraph/figure-capable margin note.
  - `\atxquote` — zero-shell-escape pure-Lua vector-PDF multi-line sentence search, yellow highlight, and linked margin note (supporting Latin, ligatures, hyphenation, and CJK UTF-8).
  - `\atxmemo` — unanchored margin note (default: top if first, otherwise immediately following previous note).
- Bonus helpers `\atxhl` (standalone vector text highlight/underline/strike) and `\atxrect` (rectangular callout highlight).
- Anti-collision vertical floating (`cascade` and exact 1D PAVA `balanced`), strict per-container geometric clipping, automatic page-level font-size shrinking (`auto-fit=true`, default) with zero extra pages, and forced fixed font-size clipping (`auto-fit=false`).
- Translucent multiply-blended yellow circle markers (non-obscuring over underlying PDF text), customizable marker shapes/styles/`marker-cmd`, and pure translucent glowing yellow lightbulb icon for unnumbered mode (`numbering=none`).
- Complete English (`annotex-doc.pdf`) and Chinese (`annotex-doc-zh.pdf`) documentation manuals with reproducible visual showcase examples.
