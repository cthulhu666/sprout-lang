# Where TUI application state lives — v0

Status: **direction chosen (§6, 2027-01-02); step 1 of §7 is implemented.** Revision 3.
Non-normative: no language, spec, runtime or builtin change under any option. The applications this
was checked against are in `docs/tui-survey-2027-01-02.md`.

Revision 3 replaces two wrong statements. Revision 2 said the driver application needs several open
requests in tabs; Posting opens one. It also said nested focus is a large job; the fix is about 106
lines.

## 1. Problem

`App.update` gets a message and an opaque `Widget m`. A widget's state type is hidden, so the
application cannot read a field's text, a caret or a selection, and `App` has nowhere to keep a
value between messages. `docs/tui-content-update-v0.md` §6 chose that, to hold until an application
needs to *read* a widget's state.

The driver application does. It is a copy of Posting 2.11.2, read from its source
(`src/posting/app.py`, `src/posting/widgets/`):

- **One open request**, with eight section tabs holding roughly 30 controls.
- **Send and Save read every field**; `build_request_model` queries the widgets one by one.
- **Open writes every field**; `load_request_model` does the same in reverse.
- **Linked views.** The URL, the Query table and the Path table show the same data, kept in step by
  three `_sync_…` functions.
- **The fields shown change** with the section, the auth type and the body type.

The first version is smaller: method, URL, Send, response.

Nested focus is broken today. Tabs that each hold a `focus_ring`, under an outer ring, send one key
to every tab, and Tab never reaches a second field. `docs/tui-focus-v0.md` §2 lists nested rings as
a non-goal.

## 2. Goals and non-goals

**Goals**, most important first. Nothing lost silently. One owner per piece of state. A form of many
fields is easy to write. Handlers stay pure and testable without a terminal. No slower than today.
Small, reversible steps.

**Non-goals.** Overlays, key-binding lists, mouse hit-testing, styling. `table`, `select` and
`checkbox` are needed under every option and are separate work.

## 3. Prior art

| | field value and caret live in | the application reads many fields by |
|---|---|---|
| brick | the app's record; `zoom lens $ handleEditorEvent e` | reading its record |
| Brick.Forms | per-field state, plus a form-state copy tied by a lens | `formState` |
| druid (discontinued) | the app's data, lent to a child by `LensWrap` | reading its data |
| Bubble Tea | `textinput.Model`, a field of the parent model | `m.inputs[i].Value()` |
| Elm (value only) | the model record | reading the model |
| Textual, Posting 2 | the widget object | querying the widgets |

Raph Levien, druid's author, calls its lenses "confusing" and Elm-style messages "verbose". druid
derives its lenses and brick generates them; Sprout can do neither, so they are written by hand.

Sources: [brick guide](https://github.com/jtdaugherty/brick/blob/master/docs/guide.rst),
[Brick.Forms](https://hackage.haskell.org/package/brick-2.13/docs/Brick-Forms.html),
[druid](https://github.com/linebender/druid),
[Levien](https://raphlinus.github.io/rust/gui/2022/05/07/ui-architecture.html),
[bubbles textinput](https://github.com/charmbracelet/bubbles/blob/main/textinput/textinput.go),
[Elm forms](https://guide.elm-lang.org/architecture/forms),
[Posting 2.11.2](https://github.com/darrenburns/posting/tree/2.11.2).

## 4. Options

### 4.1 Widgets bound to part of the application's record

`Bound s m` is today's `View s m` without its `state` field, plus the ids it can focus. A `Part`
points it at a field. Edits change the record directly; messages are for actions.

```sprout
type Part s a = (get: s -> Maybe a, put: a -> s -> s)

part(p: Part s a, b: Bound a m) -> Bound s m
focused(id: WidgetId, at: s -> WidgetId, p: Part s a, b: Bound (a, Bool) m) -> Bound s m
focus_over(at: At s, b: Bound s m) -> Bound s m
as_widget(id: WidgetId, init: s, b: Bound s m, update: Update s m) -> Widget m
```

- For: one copy of every value. Send reads a record and Open writes one.
- For: a linked view is part of a setter, so there is no message loop to guard.
- For: Tab order is computed from what is shown. Nested rings are not needed.
- For: a test runs an event over a plain record.
- For: it imports only public `stdlib.tui` modules, so it can start outside `stdlib/`.
- Against: a named getter and setter per field. An inline `\(v, d) -> d with (url = v)` does not
  type-check.
- Against: a getter paired with another field's setter of the same type compiles. A put-then-get
  helper (`part_ok`) catches it, if the author runs it.
- Against: containers need a `Bound` form, and each widget the application must read has to
  export its state (§5, one implementation).

How the probe's layer works, for whoever builds it:

- **Focus is one value in the record.** `focused` compares it with the widget's id and hands the
  widget a `Bool` beside its value. Nothing stores that `Bool`, so it cannot be stale.
- **Tab order is `ids`**, asked of the tree on every Tab. A `Part` whose `get` finds nothing gives no
  ids and paints nothing, so a hidden field is skipped with no extra rule.
- **Every message reaches `update`**, a field's or a finished command's, with the record as its
  argument. `as_widget` addresses them to the widget that holds the record.
- **An ordinary widget can be kept in the record** (`live`). It is told about focus just before
  anything else reaches it, so no code has to remember to tell it.
- **The tree can depend on the record** (`dyn`): splits, sections and popups are built from it on
  each event.
- **A popup** replaces `ids`, keys and focus with its own, paints over the rest, and lets addressed
  messages through to what is below. Opening it stores the old focus; closing it puts that back.

### 4.2 One hand-written widget first, bound widgets later

The client is one widget whose state is its record, as `ide/editor.sprout` is. §4.1 is lifted out of
it when the section tabs arrive.

- For: no new types in the first version. A sum of fields makes a missing arm a compile error.
- Against: three arms per field, and hand-written Tab order and visibility.
- Against: dispatch, layout and the Tab tests of the first version are rewritten at the lift.

### 4.3 Today's widgets, with a copy in a record

`input` and `text_area` announce their whole value on every change. A holder widget stores it.

- For: the existing widgets and containers, unchanged. A missing message arm is a compile error.
- Against: two owners. `initial` is not announced and widgets normalise it (control characters
  become spaces, CRLF becomes LF), so Send after Open can send text the screen does not show unless
  the record stores the normalised form.
- Against: `text_area` builds the whole document on every key, about 1.3 ms at 1000 lines.
- Against: linked views are kept in step by messages. It needs the nested-focus fix (§5).

### 4.4 Widgets answer when asked

Each widget gets an `on_demand` decoder, as `ide/editor.sprout` has, and `update` reads the answer
in the same step through `widget.deliver`.

- For: one owner, additive.
- Against: a demand, a change and a content decoder per field. `ide/app.sprout` says of its own two
  handshakes: "Break any pairing and the step fails silently".
- Against: linked views and the nested-focus fix, as in §4.3.

### 4.5 Rejected

- **Rebuild all widgets from a model** (`model_view`): caret, scroll and focus move into the model
  anyway, every widget needs a stateless form, and each field needs a message. §4.1 does the same
  without the rebuild.
- **Typed query of the tree**: a wrong id or kind fails at run time.
- **Shared mutable state**: handlers become `!{IO}`, which ends terminal-free tests.
- **Change nothing**: every form application writes its own holder.

## 5. What was run

Throwaway probes, not committed.

**Bound widgets**, as a client with one request, section tabs and a URL linked to a query field. All
of it over a plain record with no terminal: opening from the list, editing either linked view with
the caret kept, Tab over the shown fields only, Enter sending the real values, a hidden auth field,
focus moved by hand. Today's `list_view` runs inside it unchanged.

**One implementation for both forms.** `input` was split into an opaque `InputState` and a `View`
over it, and today's `input(…)` became that view with its state sealed in. The 20 `test_tui_*`
suites pass unmodified, and the same view edits one field of a record. Done for `input` only. The
probe kept the focus flag in `InputState`; the landed form does not, since that would be a second
copy of where focus is.

**Shapes from other applications**, over a plain record with the binding layer unchanged:

- Two split panes on one document (Helix, WeeChat): typing in one shows in the other, each keeps
  its own caret, and a line added above moves the other caret down. Splitting and closing at run
  time changes the Tab order.
- A popup stack (lazygit, Yazi): only the top popup hears keys; closing it returns focus.
- Modal keys (Helix): one filter above focus decides before the focused widget.
- A list whose rows stay in the record (k9s): 1000 rows arrive and the selection stays. A key took
  4 µs at 1000 rows and 7 µs at 100000, one run each. The rows are a `Vec`.

`buffer_goto` walks the whole document and the shared-document probe calls it on every `get`, so a
large file needs a caret apart from the text, not this workaround.

**Nested-focus fix** for §4.3 and §4.4: about 106 lines in `widget`, `focus`, `tabs` and `button`,
with a new `Delivery` variant. Two levels of tabs work, and the 20 `test_tui_*` suites pass with one
match arm added in each of three. Still open: a widget built with `route_if` swallows Tab; entering
an unfocused group sends a blur; `examples/tui_dashboard.sprout` needs the new arm.

**Allocations** (`SPROUT_DEBUG_ALLOC`, objects per event, a list and five fields):

| | today | bound |
|---|---|---|
| typing in the URL (bound also updates the query) | 471 | 764 |
| typing in the last field | 487 | 64 |
| idle tick | 90 | 17 |

Whole frames (200×50, 21 fields) took 10.5–12.7 ms for today, `model_view` and an earlier bound
prototype, in one complete run on a busy machine: no measurable difference. §4.3 and §4.4 were not
measured.

## 6. Decision

**§4.1: widgets are bound to part of the application's record.** It is the only option with one
owner per value, no message to forget per field, and linked views and Tab order computed from the
record.

**There is one family of widgets.** A widget is written once, over a state it exports; today's
`Widget` form is that code with the state sealed in. A second copy of a widget is not allowed, since
two families drifting apart is the main long-term risk.

**A widget's state holds only what the user changes in it.** What it shows comes from the record
through the getter. A list owns its selection and scroll, not its rows: `list_view` keeps a copy of
its rows today. An editor pane owns its caret, not the text: `Buffer` holds both today, so a shared
document needs the pane to store a caret and `buffer_goto` it.

The binding layer starts beside the client and moves to `stdlib/tui` once the client has section
tabs and the frame cost is measured. `App` and `ide/` are not touched.

Must be right before the first version lands, and is not in the probe:

1. When the focused field stops being shown, focus moves to a shown one at once. In the probe, keys
   are dropped until the next Tab.
2. One event loop for the application and for tests; the probe has two.
3. A field's id is written once. In the probe a mismatch compiles and the field stays dead.

## 7. Steps

1. ~~`input` exports `InputState`, `input_state`, `input_text` and `input_over`; `input(…)` keeps
   its signature and behaviour.~~ Done: `docs/tui-input-v0.md` §5.
2. The binding layer and the client: method, URL, Send, response.
3. Section tabs, then `table`, `select` and `checkbox` as the client needs them.
4. Measure frames on the real client, then move the layer to `stdlib/tui`. `ide/` is a separate
   decision.

## 8. Tests

No terminal needed: Send sees the last key typed; Open replaces every field at once; Tab follows the
fields shown; hiding the focused field loses no key; one key reaches one field; each linked view
updates the other and keeps its caret; an answer that arrives late lands in the record; every `Part`
passes `part_ok`.

Error messages: no new diagnostics.
