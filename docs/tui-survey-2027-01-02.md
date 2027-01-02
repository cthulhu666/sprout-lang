# TUI survey — Posting, Textual and 16 popular applications

Non-normative. What was learned before writing the first Sprout TUI application that is not the
IDE. It backs `docs/tui-app-state-v0.md`; open work is filed in `BACKLOG.md` §4.

"Read" below means the source at the commit named. "Judged" means it follows from that reading and
was not run.

## 1. The driver: a copy of Posting 2.11.2

[Posting](https://github.com/darrenburns/posting/tree/2.11.2) is an API client for the terminal. It
needs forms, tables, linked fields, popups and background work, which the IDE barely touches.

- **Copy 2.11.2, not 3.** Posting 3 is a rewrite in Go
  ([changelog](https://posting.sh/CHANGELOG/)) on [Terma](https://github.com/darrenburns/terma),
  a framework by the same author.
- **The reason for the move is not stated** in the changelog, FAQ, migration guide, README or the
  author's blog. The author
  [worked on Textual for three years](https://darren.codes/posts/goodbye-textualize/), so it was not
  for lack of knowing Textual.
- **Left out of the copy:** Python scripting and the OpenAPI and Postman importers. Sprout has no
  YAML parser, so the file format is open.

How its state works is in `docs/tui-app-state-v0.md` §1.

## 2. Textual is a source of behaviour, not of architecture

Textualize, the company,
[closed in 2025](https://textual.textualize.io/blog/2025/05/07/the-future-of-textualize/); Textual
goes on as open source. Its queries, CSS and reactive attributes rest on Python's dynamic
classes. What a user sees is still worth copying, and Terma kept most of it:

| | Textual | Terma |
|---|---|---|
| keys | the focused widget, then its ancestors | same |
| key hints, command palette | built in | built in |
| styling | CSS files | typed values in code |
| state | inside widgets | signals created outside `Build()` |
| overlays | screens, layers | floating widgets with an anchor, optionally modal |

Terma is one year old and Posting is the only real application found on it, so it is a data point
and not proof. For each framework decision, compare Textual, Terma and brick.

## 3. Borders without cells

Ratatui maintainer Josh McKinney [proposed a terminal protocol](https://www.joshka.net/cell-borders)
for thin lines on the edges between cells, so a frame takes no row or column. It is a draft with an
experimental Ghostty patch; no released terminal with it was found. Until then a border is
box-drawing characters. When borders are added, a widget should ask for "a border" and not draw the
characters itself, so that this can replace them later.

## 4. Sixteen applications against the chosen design

The design is `docs/tui-app-state-v0.md` §6: the application has one record and widgets are bound to
parts of it. Stars are from the GitHub API on 2027-01-02. The fit is judged, except for the four
shapes in §5.

| Application | Stars | Its state, as read | Fit | Missing in Sprout |
|---|---|---|---|---|
| [fzf](https://github.com/junegunn/fzf) `f344eab2` | 85k | one struct: query, cursor, selections | good | keys while stdin is a pipe; inline mode; matching on many cores; images in the preview |
| [lazygit](https://github.com/jesseduffield/lazygit) `2a736d52` | 85k | model, 34 contexts, a context stack | good | terminal handover |
| [dive](https://github.com/wagoodman/dive) `a998451e` | 55k | views joined by listeners: a layer change sets the file tree | good | nothing found |
| [Helix](https://github.com/helix-editor/helix) `ffcec2ed` | 48k | documents, a split tree, one selection per view of a document | good, with rule 2 | long-running child processes |
| [Yazi](https://github.com/sxyazi/yazi) `7bce957f` | 44k | tabs of folders, each with cursor and offset; popups | good | images |
| [Zellij](https://github.com/zellij-org/zellij) `f9f665b2` | 37k | a terminal grid per pane; active tab per connected client | poor | pseudo-terminals |
| [btop](https://github.com/aristocratos/btop) `90b0b43b` | 36k | globals per box; graphs and one process list | good, little gained | mouse |
| [k9s](https://github.com/derailed/k9s) `edb183c0` | 35k | a stack of live tables | good, with rule 1 | `table`; terminal handover |
| [atuin](https://github.com/atuinsh/atuin) `02ef0815` | 33k | query with cursor, `ListState`, mode | good | inline mode |
| [glow](https://github.com/charmbracelet/glow) `a143912e` | 29k | a file list and a pager as nested models | good | images; terminal handover |
| [VisiData](https://github.com/saulpw/visidata) `42737ee3` | 9.6k | a stack of sheets, each with a cursor | good, with rule 1 | `table`; terminal handover |
| [spotify-player](https://github.com/aome510/spotify-player) `865125b7` | 7.4k | `history: Vec<PageState>`, `popup: Option<PopupState>` | good | HTTPS on Linux; mouse; images |
| [Harlequin](https://github.com/tconbeer/harlequin) `644a7b3e` | 6.6k | a Textual app: editors and result tabs | good | `table`; database drivers |
| [newsboat](https://github.com/newsboat/newsboat) `66372b8b` | 4.0k | a stack of screens | good | terminal handover |
| [NeoMutt](https://github.com/neomutt/neomutt) `71b77e21` | 3.9k | a window tree with a focused window; dialogs | good | terminal handover |
| [WeeChat](https://github.com/weechat/weechat) `4a73c162` | 3.4k | buffers shown in a binary window tree; scroll per window and buffer | good | plugin scripting |

Neovim and tmux were not read. Helix and Zellij stand in for them.

**Why Zellij is a poor fit.** Most of its state is the output of other programs, changed in place at
a high rate, and not fields a user edits. Focus is also per client, where the design has one. A
terminal multiplexer is not a goal.

**Why btop gains little.** It is mostly drawing. The design neither helps nor hurts.

## 5. What the survey adds to the design

Two rules, both in `docs/tui-app-state-v0.md` §6:

1. **A list owns its selection, not its rows.** atuin, Yazi and lazygit keep a cursor and an offset
   apart from the items. `list_view` keeps a copy of the items.
2. **An editor pane owns its caret, not the text.** Helix keys selections by view inside a document;
   WeeChat keys scroll by window and buffer. `Buffer` holds text, caret and history as one value.

Four shapes were run on the throwaway binding layer, which needed no change: two split panes on one
document, a popup stack, modal keys, and a live list. Results are in that document, §5.

## 6. What Sprout lacks, by how many of the sixteen need it

| Gap | Needed by | Today |
|---|---|---|
| terminal handover: leave the screen, run `$EDITOR`, come back | lazygit, k9s, glow, VisiData, newsboat, NeoMutt | `app.run` cannot pause, and `proc_run` always redirects the child's stdin, stdout and stderr; needs runtime work |
| images | fzf, Yazi, glow, spotify-player, Zellij | none |
| `table` | k9s, VisiData, Harlequin, and Posting | none |
| mouse | btop, spotify-player | events are decoded, never switched on |
| inline mode: draw below the prompt | fzf, atuin | `app.run` always takes the alternate screen |
| a child process that keeps running, or a pseudo-terminal | Helix, Zellij | `proc_run` returns when the child ends |
| keys while stdin is a pipe | fzf | keys are read from stdin only |
| work on many cores | fzf | the runtime is one OS thread |

The counts are what was seen in the source, so each is a minimum.
