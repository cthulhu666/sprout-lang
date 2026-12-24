#!/usr/bin/env python3
# Review gate: on Stop, refuse the turn once per distinct working-tree state until
# the agent has reviewed its own change against the checklist below.
#
# Stop is the only unconditional exit from a turn, so it is the only event that can
# gate "the change is finished". PostToolUse fires mid-edit and cannot block;
# TaskCompleted is opt-in by the model (no TaskCreate call, no hook).
#
# The cost of that is that Stop cannot tell "finished" from "blocked on a question",
# and an agent waiting on the user cannot review-and-fix. A turn whose last tool call
# is AskUserQuestion therefore passes through — recording NOTHING, so the change is
# still unreviewed and still gated once the answer arrives (see ended_on_question).
#
# The gate blocks by printing {"hookSpecificOutput": {"additionalContext": ...}} on
# stdout and exiting 0: the turn continues and the report shows as "Stop hook feedback"
# rather than as a hook error (exit 2 + stderr). additionalContext is printed to the
# user's screen, so the report goes to a file in the git dir and the context is one
# line naming it.
#
# Loop safety, three ways: the first Stop of a session records the tree as the
# BASELINE (pre-existing dirt never fires), a state already shown is never shown
# twice, and MAX_BLOCKS_PER_TURN caps any single user turn.
#
# The checklist is path-aware: only the items whose paths actually moved are shown.
# "Moved" means since the last ACCEPTED review, not since the session began — an
# unmoving baseline grows the report, and the checklist filter with it, until every
# item fires on every block and the gate is noise.
#
# Wired as a Stop hook from .claude/settings.json.
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

# Per USER TURN, not per session. Termination is the harness's job already: Claude Code
# force-ends a turn after CLAUDE_CODE_STOP_HOOK_BLOCK_CAP (default 8) consecutive
# blocking Stops. This only has to sit under that, so a runaway is released quietly here
# instead of by the platform's warning — and the budget refills every turn.
MAX_BLOCKS_PER_TURN = 3

# Enough transcript to hold the current turn. One entry can be large, so this is a
# byte budget rather than a line count, and the leading partial line is dropped.
TAIL_BYTES = 512 * 1024

# Generated artifacts, not reviewed prose or code. Excluding them also keeps a
# post-`refresh-seed` Stop cheap: the seed is 13 MB and its diff runs to hundreds
# of thousands of lines, and `tests/golden/ir/` is 61 more files on top.
# `.claude/skills/` is shipped code (the pr-tracker plugin), so it is not ignored.
IGNORED = (
    ".claude/",
    "build/",
    "tests/golden/ir/",
    "bootstrap/compile_driver.ll",
)

# Hand-written fixture dirs the justfile's `_test-reject` checks, `.fixed.spr` included.
# `linear_grid/` is generated, so its pins are the generator's.
REJECT_DIRS = ("type_error", "parse_error", "executable_error", "emit_error")

# (predicate on a changed path, item, how to answer it)
CHECKLIST = [
    (
        lambda p: p.endswith((".sprout", ".spr")),
        "Is it idiomatic Sprout?",
        "Read docs/idiomatic-sprout.md and docs/style-guide-v0.md now — do not answer "
        "from memory; the language moves and your recollection of it is out of date.",
    ),
    (
        lambda p: p.startswith("stdlib/"),
        "Does it follow the authoring guidelines for this layer?",
        "Read docs/guidelines.md, heeding the [Library] / [Compiler] audience tags.",
    ),
    (
        lambda p: p.startswith("stdlib/compiler/") or p.startswith("runtime/"),
        "Are the GC ABI invariants and rooting rules upheld?",
        "Read docs/compiler-internals.md — type-aware rooting, the GC safety linter, "
        "and (for runtime/) the APPROVED_BUILTINS justification rule.",
    ),
    (
        lambda p: p.startswith(tuple(f"tests/conformance/{d}/" for d in REJECT_DIRS))
        and p.endswith(".err"),
        "Does the new diagnostic's `.err` pin the whole message, with a `.fixed.spr` if it has a hint?",
        "Pin the full message, not a prefix. A hint-bearing one gets a `<name>.fixed.spr`: "
        "the same program with the hint applied, which must check clean "
        "(tests/conformance/README.md). If the spec or the change says WHERE the error is "
        "reported, a `#~^ ERROR` line under that line pins it.",
    ),
    (
        lambda p: p in ("stdlib/compiler/linear_check.sprout", "stdlib/compiler/unifier.sprout"),
        "Does a new or changed linearity check run through every reach path, group siblings included?",
        "A standalone fixture tests one shape. Add a column to scripts/gen_linear_grid.sh "
        "across every row with a body, with `#~^ ERROR` on the line each error belongs to "
        "(docs/gates.md §Linear grid).",
    ),
    (
        lambda p: True,
        "Are docs and spec in sync with the change?",
        "AGENTS.md §Docs & Spec: a change to syntax, semantics, typing, evaluation "
        "order, visibility or diagnostics updates docs/spec-v0.md and the relevant "
        "docs/*.md in the SAME change. Landed roadmap/BACKLOG items get closed too.",
    ),
]


def log(msg):
    print(f"[review-gate] {msg}", file=sys.stderr, flush=True)


def git(root, *args):
    p = subprocess.run(
        ["git", "-C", str(root), *args], capture_output=True, text=True, errors="replace"
    )
    return p.stdout if p.returncode == 0 else ""


def interesting(path):
    return path.startswith(".claude/skills/") or not path.startswith(IGNORED)


def changed_paths(root):
    # --porcelain=v1 -uall: one line per changed or untracked file, "XY path".
    out = []
    for line in git(root, "status", "--porcelain=v1", "-uall").splitlines():
        if len(line) < 4:
            continue
        status, path = line[:2], line[3:]
        # A rename prints "old -> new"; the new name is what a reviewer reads.
        if " -> " in path:
            path = path.split(" -> ", 1)[1]
        path = path.strip('"')
        if interesting(path):
            out.append((status, path))
    return out


def tree_state(root, paths):
    """One digest per changed path, so the report can name what moved since baseline.

    An untracked file is stat'd rather than read — an untracked build artifact
    would otherwise be hashed in full on every single Stop.
    """
    state = {}
    for status, path in paths:
        if status == "??":
            try:
                st = (root / path).stat()
                body = f"{st.st_size}:{st.st_mtime_ns}"
            except OSError:
                body = "gone"
        else:
            body = git(root, "diff", "HEAD", "--", path)
        state[path] = status + ":" + hashlib.sha256(body.encode()).hexdigest()
    return state


def tail_entries(path):
    """The transcript's trailing JSONL entries, newest last. [] on any problem."""
    try:
        with open(path, "rb") as f:
            f.seek(0, os.SEEK_END)
            size = f.tell()
            f.seek(max(0, size - TAIL_BYTES))
            raw = f.read()
        lines = raw.split(b"\n")
        if size > TAIL_BYTES:
            lines = lines[1:]  # the seek landed mid-entry
        out = []
        for line in lines:
            line = line.strip()
            if not line:
                continue
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if isinstance(entry, dict):  # a bare list or string parses fine
                out.append(entry)
        return out
    except OSError:
        return []


def content_of(entry):
    """An entry's message content — a str, or a list of block dicts, or None."""
    msg = entry.get("message")
    return msg.get("content") if isinstance(msg, dict) else None


def blocks_of(entry):
    content = content_of(entry)
    if not isinstance(content, list):
        return []
    return [b for b in content if isinstance(b, dict)]


def ended_on_question(path):
    """Did this turn stop because the agent asked the USER something?

    True when the most recent tool call of the current turn is AskUserQuestion. A
    question is not a finished change: the agent cannot review-and-fix while it is
    blocked on an answer, and Stop cannot tell the two apart on its own (Stop is the
    only unconditional turn exit, so it fires either way — see the module header).

    Scoped to the current turn, whose start is the last real user prompt; a
    tool_result is the agent's own work coming back, not a prompt. Question ->
    answer -> more edits -> Stop therefore still blocks, because the edit's tool
    call is the most recent one.
    """
    if not path:
        return False
    for entry in reversed(tail_entries(path)):
        # `type` first, and only then the message's role: a real transcript carries
        # entries (`last-prompt`, `attachment`, …) whose message says "user" but which
        # are not prompts, and reading those as a turn boundary would end the scan early.
        msg = entry.get("message")
        role = entry.get("type") or (msg.get("role") if isinstance(msg, dict) else None)
        if role == "user":
            content = content_of(entry)
            if isinstance(content, str) or any(
                b.get("type") == "text" for b in blocks_of(entry)
            ):
                return False  # reached the prompt, no tool call since
        elif role == "assistant":
            for b in reversed(blocks_of(entry)):
                if b.get("type") == "tool_use":
                    return b.get("name") == "AskUserQuestion"
    return False


def new_turn(d, state):
    """(is this Stop the start of a new user turn, turn id to store).

    prompt_id is a UUID correlating a user prompt with every event downstream of it.
    It is optional in the payload; when it is absent, stop_hook_active carries the
    same signal, being false exactly on a turn's first Stop.
    """
    pid = d.get("prompt_id")
    if pid:
        return pid != state.get("turn"), pid
    return not d.get("stop_hook_active"), state.get("turn")


def grouped(moved):
    """Report lines for moved (status, path) pairs, one per directory when it holds 2+.

    Bounds the message: an ungrouped list once ran to hundreds of files.
    """
    by_dir = {}
    for status, path in moved:
        by_dir.setdefault(os.path.dirname(path), []).append((status, path))
    out = []
    for d in sorted(by_dir):
        group = by_dir[d]
        if len(group) == 1:
            out.append(f"  {group[0][0]} {group[0][1]}")
        else:
            out.append(f"  {d or '.'}/ ({len(group)} files)")
    return out


def digest(state):
    return hashlib.sha256(json.dumps(state, sort_keys=True).encode()).hexdigest()


def main():
    d = json.load(sys.stdin)
    session = d.get("session_id") or "no-session"

    # The checkout THIS session works in, taken from `cwd`. CLAUDE_PROJECT_DIR is the
    # main checkout even for a session in a linked worktree, and this repo has 66 of
    # them: reviewing all of them reports other sessions' concurrent edits as if they
    # were this session's, which is a review this session cannot perform.
    root = d.get("cwd") or os.environ.get("CLAUDE_PROJECT_DIR") or "."
    root = git(root, "rev-parse", "--show-toplevel").strip()
    if not root:
        log("not a git repo — pass through")
        return 0
    root = Path(root).resolve()

    paths = changed_paths(root)
    now = tree_state(root, paths)
    fp = digest(now)

    # State lives in the git dir, so it is per-worktree and never committed.
    git_dir = git(root, "rev-parse", "--absolute-git-dir").strip()
    state_path = Path(git_dir) / "claude-review-gate" / f"{session}.json"
    state_path.parent.mkdir(parents=True, exist_ok=True)
    try:
        state = json.loads(state_path.read_text())
    except (OSError, ValueError):
        state = None

    if state is None:
        # First Stop of the session: whatever is dirty now predates the agent. This runs
        # even for a clean tree, which then baselines as empty — skipping it there would
        # spend the baseline on the session's first real change and never review it.
        state_path.write_text(
            json.dumps(
                {"baseline": now, "seen": [fp], "blocks": 0, "turn": d.get("prompt_id")}
            )
        )
        log("baseline recorded — pass through")
        return 0

    if not paths:
        # The tree went clean — committed or reverted. Nothing is pending review, so
        # re-anchor; otherwise the landed files reappear as phantom deletions in the
        # next report, which is the same staleness as a frozen baseline.
        if state["baseline"]:
            state["baseline"] = now
            state_path.write_text(json.dumps(state))
        return 0

    if fp in state["seen"]:
        # Reported once, and the agent then ended a turn without touching another
        # file: the review was answered. Re-anchor, so the next report names what is
        # new rather than everything touched since the session began.
        state["baseline"] = now
        state_path.write_text(json.dumps(state))
        return 0

    if ended_on_question(d.get("transcript_path")):
        # Deliberately records NOTHING — not `seen`, not the baseline, not a block.
        # Marking this state reviewed would let the change escape review entirely the
        # moment the question is answered, which is worse than the annoyance it fixes.
        log("turn ended on a question — pass through, still unreviewed")
        return 0

    fresh, turn = new_turn(d, state)
    # `shown`: items whose "how" line this turn already printed; a pre-`shown` state file lacks it.
    if fresh or "shown" not in state:
        state["shown"] = []
    if fresh:
        state["turn"], state["blocks"] = turn, 0
    state["seen"].append(fp)
    state["blocks"] += 1

    if state["blocks"] > MAX_BLOCKS_PER_TURN:
        state_path.write_text(json.dumps(state))
        print(json.dumps({"systemMessage": "[review-gate] block cap reached — passing through"}))
        return 0

    base = state["baseline"]
    moved = [(s, p) for s, p in paths if now[p] != base.get(p)]
    moved += [(" X", p) for p in sorted(set(base) - set(now))]

    # Each item's "how" line shows once per turn; its title shows on every block.
    shown = state["shown"]
    lines = [
        "REVIEW GATE — review this change against the checklist and fix what fails "
        "before stopping.",
        'Reply with one line per item, e.g. "1 pass · 2 n/a · 3 FAIL — <what>"; '
        "give detail only for a FAIL.",
        "",
        "Changed since the last review:",
    ]
    lines += grouped(moved)
    lines.append("")
    n = 0
    for i, (applies, item, how) in enumerate(CHECKLIST):
        if not any(applies(p) for _, p in moved):
            continue
        n += 1
        lines.append(f"{n}) {item}")
        if i not in shown:
            lines.append(f"   {how}")
            shown.append(i)
    state_path.write_text(json.dumps(state))
    report_path = state_path.with_suffix(".md")
    report_path.write_text("\n".join(lines) + "\n")
    context = f"[review-gate] {n} item(s) to review — read {report_path} and answer it before stopping."
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "Stop", "additionalContext": context}}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
