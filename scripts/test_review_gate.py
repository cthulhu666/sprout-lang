#!/usr/bin/env python3
"""Exercise scripts/review_gate.py in a throwaway repo.

Usage: python3 scripts/test_review_gate.py [scratch_dir]
"""
import itertools
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

HOOK = Path(__file__).resolve().parent / "review_gate.py"
S = Path(sys.argv[1] if len(sys.argv) > 1 else "/tmp/review-gate-scratch").resolve()

shutil.rmtree(S, ignore_errors=True)
S.mkdir(parents=True)


def g(*a):
    subprocess.run(["git", "-C", str(S), *a], check=True, capture_output=True)


def write(rel, body):
    p = S / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(body)


g("init", "-q")
g("config", "user.email", "t@t")
g("config", "user.name", "t")
write("stdlib/prelude.sprout", "a\n")
write("bootstrap/compile_driver.ll", "seed\n")
write("tests/golden/ir/examples__x.sprout.ll", "golden\n")
g("add", "-A")
g("commit", "-qm", "init")
write("preexisting.md", "dirt\n")


TURN = itertools.count()


def transcript(rel, *entries):
    """Write a JSONL transcript and return its path.

    Shorthand: a str entry is a user prompt, a list is one assistant message's
    tool_use names, and ("result",) is a tool_result coming back.
    """
    lines = []
    for e in entries:
        if isinstance(e, str):
            lines.append({"type": "user", "message": {"role": "user", "content": e}})
        elif e == ("result",):
            lines.append(
                {
                    "type": "user",
                    "message": {"role": "user", "content": [{"type": "tool_result"}]},
                }
            )
        else:
            lines.append(
                {
                    "type": "assistant",
                    "message": {
                        "role": "assistant",
                        "content": [{"type": "tool_use", "name": n} for n in e],
                    },
                }
            )
    p = S / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text("\n".join(json.dumps(x) for x in lines) + "\n")
    return str(p)


def report_path(wt, session):
    gd = subprocess.run(
        ["git", "-C", str(wt), "rev-parse", "--absolute-git-dir"], capture_output=True, text=True
    ).stdout.strip()
    return Path(gd) / "claude-review-gate" / f"{session}.md"


def run(label, expect, absent=None, present=None, session="sess1", prompt=None, cwd=None, chain=False, tpath=None):
    # CLAUDE_PROJECT_DIR is the MAIN checkout even for a session working in a linked
    # worktree, so `cwd` is the only field that tells the two apart. Each call gets its
    # own prompt_id (= its own user turn) unless a case pins one to spend the budget.
    wt = cwd or S
    payload = {
        "session_id": session,
        "cwd": str(wt),
        "hook_event_name": "Stop",
        "stop_hook_active": chain,
    }
    if prompt is not False:
        payload["prompt_id"] = prompt or f"auto-{next(TURN)}"
    if tpath is not None:
        payload["transcript_path"] = tpath
    p = subprocess.run(
        [sys.executable, str(HOOK)],
        input=json.dumps(payload),
        capture_output=True,
        text=True,
        cwd=str(wt),
        env={**os.environ, "CLAUDE_PROJECT_DIR": str(S)},
    )
    # A block is exit 0 plus one JSON object on stdout carrying additionalContext.
    context = None
    try:
        out = json.loads(p.stdout)
        context = out["hookSpecificOutput"]["additionalContext"]
    except (ValueError, KeyError, TypeError):
        pass
    got = "block" if context is not None else "pass"
    good = p.returncode == 0 and got == expect
    # The context is one line naming the report file; the checklist lives in the file.
    text = ""
    if context is not None:
        report = report_path(wt, session)
        text = report.read_text() if report.is_file() else ""
    for needle in absent or []:
        if needle in text:
            good = False
            label += f"  [{needle!r} should not be present]"
    for needle in present or []:
        if needle not in text:
            good = False
            label += f"  [{needle!r} missing]"
    print(f"{'OK  ' if good else 'FAIL'} {label}: exit {p.returncode}, {got} (expected {expect})")
    if p.stdout.strip() and context is None:
        print("     stdout:", p.stdout.strip())
    for line in text.splitlines():
        print("     >", line)
    for line in p.stderr.splitlines():
        print("     |", line)
    return good


def check_one_line_context():
    """On a block the context is one short line naming a report file with the checklist."""
    write("stdlib/oneline.sprout", "s\n")
    payload = {"session_id": "sess0", "cwd": str(S), "hook_event_name": "Stop", "prompt_id": "ol"}
    env = {**os.environ, "CLAUDE_PROJECT_DIR": str(S)}
    run_hook = lambda: subprocess.run(
        [sys.executable, str(HOOK)], input=json.dumps(payload), capture_output=True, text=True, cwd=str(S), env=env
    )
    run_hook()  # baseline
    write("stdlib/oneline.sprout", "s\nt\n")
    p = run_hook()
    try:
        ctx = json.loads(p.stdout)["hookSpecificOutput"]["additionalContext"]
    except (ValueError, KeyError, TypeError):
        ctx = ""
    rep = report_path(S, "sess0")
    body = rep.read_text() if rep.is_file() else ""
    good = (
        ctx != ""
        and "\n" not in ctx
        and len(ctx) <= 200
        and ctx.startswith("[review-gate]")
        and str(rep) in ctx
        and "REVIEW GATE" in body
        and "1) " in body
    )
    print(f"{'OK  ' if good else 'FAIL'} 0. block context is one line naming a report file: {ctx!r}")
    return good


results = [run("1. first Stop, pre-existing dirt -> baseline", "pass")]
results.append(run("2. nothing changed since baseline", "pass"))

write("stdlib/prelude.sprout", "a\nb\n")
results.append(
    run(
        "3. .sprout edit -> idiomatic + guidelines items",
        "block",
        absent=["preexisting.md"],
        present=["stdlib/prelude.sprout", "idiomatic-sprout.md", "guidelines.md", "spec"],
    )
)
results.append(run("4. same state re-presented", "pass"))

write("g.spr", "new\n")
results.append(run("5. new untracked file", "block", present=["g.spr"]))

(S / ".claude").mkdir(exist_ok=True)
write(".claude/settings.local.json", "{}\n")
results.append(run("6. .claude/ change only", "pass"))

# .claude/skills/ holds shipped code (the pr-tracker plugin), so it is reviewed.
write(".claude/skills/pr-tracker/scripts/review_ledger.sh", "echo hi\n")
results.append(
    run("6b. .claude/skills/ change -> block", "block", present=["review_ledger.sh"])
)

write("bootstrap/compile_driver.ll", "reseeded\n" * 100)
results.append(run("7. generated seed change only", "pass"))

write("tests/golden/ir/examples__x.sprout.ll", "regenerated\n")
write("build/compile_driver_bin_stage1", "binary\n")
results.append(run("8. golden IR + build/ change only", "pass"))

# A fresh session baselines the existing dirt, so only the docs file has moved.
results.append(run("9a. fresh session baselines current dirt", "pass", session="sess2"))
write("docs/spec-v0.md", "prose\n")
results.append(
    run(
        "9b. docs-only change -> spec item only",
        "block",
        absent=["idiomatic-sprout.md", "compiler-internals.md", "guidelines.md"],
        present=["docs/spec-v0.md", "AGENTS.md"],
        session="sess2",
    )
)

write("stdlib/compiler/infer.sprout", "x\n")
results.append(
    run(
        "10. stdlib/compiler edit -> GC/internals item",
        "block",
        present=["compiler-internals.md", "idiomatic-sprout.md"],
    )
)

# A worktree session must be reviewed for ITS OWN edits and must not be blocked on
# another checkout's: this repo has 66 worktrees, and a union over them reports other
# sessions' concurrent work as if it were this session's.
WT = S.parent / (S.name + "-wt")
shutil.rmtree(WT, ignore_errors=True)
g("worktree", "add", "-q", "-b", "wt-branch", str(WT))
results.append(run("12a. worktree session baselines", "pass", session="sess3", cwd=WT))

(WT / "stdlib/compiler").mkdir(parents=True, exist_ok=True)
(WT / "stdlib/compiler/types.sprout").write_text("edited in a worktree\n")
write("only-in-main.md", "a different session, editing the main checkout\n")
results.append(
    run(
        "12b. worktree session sees its own edit, not the main checkout's",
        "block",
        present=["types.sprout", "idiomatic-sprout.md", "compiler-internals.md"],
        absent=["only-in-main.md"],
        session="sess3",
        cwd=WT,
    )
)

# The budget is per USER TURN, spent within one turn and refilled by the next. The
# session-lifetime counter this replaced went dead here and never re-armed.
for i in range(4):
    write("stdlib/prelude.sprout", "a\n" + "b\n" * (i + 2))
    results.append(run(f"11.{i}. turn t1, block {i + 1} of 3", "block" if i < 3 else "pass", prompt="t1"))
for i in range(2):
    write("stdlib/prelude.sprout", "a\n" + "c\n" * (i + 2))
    results.append(run(f"11.{i + 4}. turn t2 refills the budget", "block", prompt="t2"))

# prompt_id is optional in the payload; stop_hook_active carries the same signal,
# being false exactly when this Stop opens a fresh turn.
write("stdlib/prelude.sprout", "a\nd\n")
results.append(run("15a. no prompt_id, fresh chain -> refilled", "block", prompt=False))
for i in range(3):
    write("stdlib/prelude.sprout", "a\nd\n" + "e\n" * (i + 1))
    results.append(
        run(f"15b.{i}. no prompt_id, same chain", "block" if i < 2 else "pass", prompt=False, chain=True)
    )

# An accepted review re-anchors the baseline, so the next report is scoped to what is
# new. Without it, both the report and the checklist filter grow to the whole session.
results.append(run("13a. fresh session baselines", "pass", session="sess4"))
write("stdlib/noisy.sprout", "s\n")
results.append(run("13b. sprout edit blocks", "block", session="sess4", present=["idiomatic-sprout.md"]))
results.append(run("13c. unchanged -> review accepted", "pass", session="sess4"))
write("docs/quiet.md", "d\n")
results.append(
    run(
        "13d. docs-only edit now shows only the spec item",
        "block",
        session="sess4",
        present=["docs/quiet.md", "AGENTS.md"],
        absent=["idiomatic-sprout.md", "guidelines.md", "noisy.sprout"],
    )
)

# Committing clears the tree. Nothing is pending review then, so the landed files must
# not come back as phantom deletions the next time something moves. Runs last: it
# commits every other case's leftovers too.
results.append(run("14a. fresh session baselines", "pass", session="sess5"))
write("stdlib/landed.sprout", "s\n")
results.append(run("14b. edit blocks", "block", session="sess5", present=["landed.sprout"]))
results.append(run("14c. unchanged -> review accepted", "pass", session="sess5"))
g("add", "-A")
g("commit", "-qm", "land the change")
results.append(run("14d. clean tree passes", "pass", session="sess5"))
write("docs/after-landing.md", "d\n")
results.append(
    run(
        "14e. next edit does not resurrect the landed file",
        "block",
        session="sess5",
        present=["docs/after-landing.md"],
        absent=["landed.sprout"],
    )
)

# A turn that stopped to ASK the user is not a finished change, and the agent cannot
# review-and-fix while blocked on an answer. It must pass through — and must record
# nothing, or answering the question would let the change past the gate for good.
results.append(run("16a. fresh session baselines", "pass", session="sess6"))
write("stdlib/asked.sprout", "s\n")
results.append(
    run(
        "16b. last tool call is AskUserQuestion -> pass through",
        "pass",
        session="sess6",
        tpath=transcript("t_ask.jsonl", "do the thing", ["Read", "Grep"], ("result",), ["AskUserQuestion"]),
    )
)
results.append(
    run(
        "16c. SAME tree still unreviewed: nothing was recorded",
        "block",
        session="sess6",
        present=["stdlib/asked.sprout", "idiomatic-sprout.md"],
        tpath=transcript("t_done.jsonl", "do the thing", ["Edit"]),
    )
)

# A real transcript interleaves entry types that are neither user nor assistant, and
# some carry a `message` — so keying off `type` first is what keeps `last-prompt` from
# reading as a turn boundary. Types observed in a live 2.4 MB transcript.
NOISE = [
    {"type": t, "message": {"role": "user", "content": "not a prompt"}}
    for t in ("last-prompt", "file-history-delta", "attachment", "queue-operation", "mode")
]
write("stdlib/noisy_transcript.sprout", "s\n")
results.append(run("16d. fresh session baselines", "pass", session="sess8"))
write("stdlib/noisy_transcript.sprout", "s\nt\n")
tp = S / "t_noise.jsonl"
tp.write_text(
    "\n".join(
        json.dumps(x)
        for x in [
            {"type": "user", "message": {"role": "user", "content": "go"}},
            {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "Read"}]}},
            *NOISE,
            {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "AskUserQuestion", "id": "x", "input": {}, "caller": None}]}},
            {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "content": "declined"}]}},
            *NOISE,
            {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "text", "text": "what would you like to clarify?"}]}},
        ]
    )
    + "\n"
)
results.append(
    run("16e. real-shaped transcript, noise types ignored -> pass through", "pass", session="sess8", tpath=str(tp))
)

# The three ways this must NOT fire, since a hook that stops gating is worse than a
# hook that nags: ordinary work, work resumed after an answer, and an unreadable file.
results.append(run("17a. fresh session baselines", "pass", session="sess7"))
write("stdlib/worked.sprout", "s\n")
results.append(
    run(
        "17b. question ANSWERED then edited -> still blocks",
        "block",
        session="sess7",
        present=["stdlib/worked.sprout"],
        tpath=transcript(
            "t_resumed.jsonl", "go", ["AskUserQuestion"], ("result",), ["Edit", "Bash"]
        ),
    )
)
write("stdlib/worked.sprout", "s\nt\n")
results.append(
    run(
        "17c. a NEW user message after the question -> still blocks",
        "block",
        session="sess7",
        tpath=transcript("t_superseded.jsonl", "go", ["AskUserQuestion"], "actually, do this instead"),
    )
)
write("stdlib/worked.sprout", "s\nt\nu\n")
results.append(
    run("17d. unreadable transcript -> fails safe and blocks", "block", session="sess7", tpath=str(S / "nope.jsonl"))
)
write("stdlib/worked.sprout", "s\nt\nu\nv\n")
(S / "garbage.jsonl").write_text("not json\n{\n")
results.append(
    run("17e. garbage transcript -> fails safe and blocks", "block", session="sess7", tpath=str(S / "garbage.jsonl"))
)

write("tests/conformance/type_error/x_new.err", "msg\n")
results.append(
    run(
        "17g. type_error .err -> fixed.spr item, and the line marker",
        "block",
        session="sess7",
        present=["x_new.err", ".fixed.spr", "#~^ ERROR"],
        tpath=str(S / "nope.jsonl"),
    )
)
(S / "tests/conformance/type_error/x_new.err").unlink()
write("stdlib/compiler/linear_check.sprout", "s\n")
results.append(
    run(
        "17i. a linear check change -> the linear grid item",
        "block",
        session="sess7",
        present=["linear_check.sprout", "gen_linear_grid.sh"],
        tpath=str(S / "nope.jsonl"),
    )
)
(S / "stdlib/compiler/linear_check.sprout").unlink()
write("tests/conformance/executable_error/x_new.err", "msg\n")
results.append(
    run(
        "17h. executable_error .err -> fixed.spr item too",
        "block",
        session="sess7",
        present=["executable_error/x_new.err", ".fixed.spr"],
        tpath=str(S / "nope.jsonl"),
    )
)

# Well-formed JSON of the wrong SHAPE must not raise: a hook that crashes on a
# malformed line stops gating. A bare list, a string, and a non-dict `message` or
# content block all reach the same .get() calls.
#
# ORDER MATTERS, and getting it wrong makes this test vacuous: the scan runs
# BACKWARDS, so malformed entries placed before the question are never reached and the
# case passes with or without the guards. They go at the END, after the last tool call.
# Verified by running the unguarded version against this file: AttributeError, exit 1.
write("stdlib/worked.sprout", "s\nt\nu\nv\nw\n")
(S / "wrongshape.jsonl").write_text(
    "\n".join(
        [
            json.dumps({"type": "user", "message": {"role": "user", "content": "go"}}),
            json.dumps(
                {"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "AskUserQuestion"}]}}
            ),
            json.dumps({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result"}]}}),
            "[1, 2]",
            '"just a string"',
            "null",
            json.dumps({"type": "assistant", "message": "not a dict"}),
            json.dumps({"type": "assistant", "message": {"content": ["a bare string block"]}}),
        ]
    )
    + "\n"
)
results.append(
    run(
        "17f. wrong-shaped entries do not crash, question still seen",
        "pass",
        session="sess7",
        absent=["Traceback"],
        tpath=str(S / "wrongshape.jsonl"),
    )
)

# The file list is grouped by directory, so a mass change cannot blow up the message.
results.append(run("18a. fresh session baselines", "pass", session="sess9"))
for n in "abc":
    write(f"many/{n}.md", "d\n")
write("lone/x.md", "d\n")
results.append(
    run(
        "18b. 3 files in one dir collapse; a lone file keeps its path; one-line verdicts asked",
        "block",
        session="sess9",
        present=["many/ (3 files)", "lone/x.md", "one line per item"],
        absent=["many/a.md", "many/b.md", "many/c.md"],
    )
)

# An item's instructions show once per turn; a new turn shows them again.
results.append(run("19a. fresh session baselines", "pass", session="sess10"))
write("stdlib/once.sprout", "s\n")
results.append(
    run("19b. first block shows the how-text", "block", session="sess10", prompt="o1",
        present=["idiomatic-sprout.md"])
)
write("stdlib/once.sprout", "s\nt\n")
results.append(
    run("19c. same turn: title only", "block", session="sess10", prompt="o1",
        present=["1) Is it idiomatic Sprout?"], absent=["idiomatic-sprout.md"])
)
write("stdlib/once.sprout", "s\nt\nu\n")
results.append(
    run("19d. new turn: how-text again", "block", session="sess10", prompt="o2",
        present=["idiomatic-sprout.md"])
)

results.append(check_one_line_context())

shutil.rmtree(WT, ignore_errors=True)
state = json.loads((S / ".git/claude-review-gate/sess1.json").read_text())
print("state:", {k: (v if k != "seen" else len(v)) for k, v in state.items()})
print("\nSUITE", "PASSED" if all(results) else "FAILED")
sys.exit(0 if all(results) else 1)
