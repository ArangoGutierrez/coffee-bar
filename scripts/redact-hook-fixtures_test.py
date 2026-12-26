#!/usr/bin/env python3
# Copyright 2026 Carlos Eduardo Arango Gutierrez
# SPDX-License-Identifier: Apache-2.0
"""End-to-end checks for scripts/redact-hook-fixtures.py.

The scrubber is the component that leaked. 599 characters of real session prose
reached origin/main inside permission-denied.json, because `reason` was not in
CONTENT_KEYS. It had no test at all, and that absence is HOW the key was missed.

These run the real script as a subprocess against a real temp capture. Nothing is
mocked: the scrubber reads argv at module scope, so importing it is not possible
without lying about argv, and the thing worth testing is the emitted file anyway.

Run: python3 scripts/redact-hook-fixtures_test.py
"""
import json
import pathlib
import subprocess
import sys
import tempfile

SCRIPT = pathlib.Path(__file__).with_name("redact-hook-fixtures.py")

# A sentinel that cannot collide with anything real, standing in for the prose
# that leaked. The real markers are NOT reproduced here; this file is tracked.
PROSE = ("SENTINEL-LEAK-PROSE-9f3a2c this stands in for free prose captured from "
         "a live session. It is long enough to matter and it must not survive "
         "the scrubber under any key that carries free text.")


def run_scrubber(events: list[dict]) -> dict[str, dict]:
    """Run the real script over `events`; return {filename: parsed json}."""
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        # Deliberately NOT the real capture filename: that name is itself one of
        # the forbidden content markers, and this file is tracked. The redaction
        # guard caught exactly that when this test was first written.
        src = tmp / "events.jsonl"
        dst = tmp / "out"
        src.write_text("".join(json.dumps(e) + "\n" for e in events))
        proc = subprocess.run([sys.executable, str(SCRIPT), str(src), str(dst)],
                              capture_output=True, text=True)
        if proc.returncode != 0:
            raise AssertionError(
                f"scrubber exited {proc.returncode}\nstdout: {proc.stdout}\nstderr: {proc.stderr}")
        return {p.name: json.loads(p.read_text()) for p in sorted(dst.glob("*.json"))}


def test_reason_is_scrubbed_on_permission_denied() -> None:
    """The named bug: a re-capture re-emits the prose that reached origin/main.

    `reason` carries free prose on PermissionDenied. If it is not treated as a
    content key, the scrubber passes it through untouched and the leak ships
    again. Deleting "reason" from CONTENT_KEYS turns this red.
    """
    out = run_scrubber([{"hook_event_name": "PermissionDenied",
                         "reason": PROSE,
                         "tool_name": "Write"}])
    doc = out["permission-denied.json"]

    assert doc["reason"] == "REDACTED", (
        f"reason survived the scrubber as {doc['reason'][:60]!r}...; "
        "free prose in this field is what reached origin/main")
    assert PROSE not in json.dumps(doc), "the prose survives somewhere in the document"


def test_reason_is_scrubbed_on_session_end_too() -> None:
    """Same key, unrelated meaning, same treatment.

    On SessionEnd `reason` is a short code such as `other`. Losing it to
    REDACTED is acceptable; letting the PermissionDenied sibling through is not.
    A key-based scrubber cannot tell the two apart, and this pins that choice.
    """
    out = run_scrubber([{"hook_event_name": "SessionEnd", "reason": "other"}])
    assert out["session-end.json"]["reason"] == "REDACTED"


def test_the_two_codes_for_a_change_of_session_survive() -> None:
    """The decoder reads them, so a fixture without them proves nothing.

    Only the exact words pass, and only on SessionEnd. The same key holds prose
    on PermissionDenied, and prose that starts with one of the words is prose.
    """
    out = run_scrubber([
        {"hook_event_name": "SessionEnd", "reason": "clear"},
        {"hook_event_name": "SessionEnd", "reason": "resume"},
        {"hook_event_name": "SessionEnd", "reason": "clear " + PROSE},
        {"hook_event_name": "SessionStart", "source": "clear"},
        {"hook_event_name": "SessionStart", "source": "compact"},
        {"hook_event_name": "SessionStart", "source": "startup"},
        {"hook_event_name": "PermissionDenied", "reason": "clear"}])
    assert {name: doc.get("reason") for name, doc in out.items()} == {
        "session-end-clear.json": "clear", "session-end-resume.json": "resume",
        "session-end.json": "REDACTED", "permission-denied.json": "REDACTED",
        "session-start-clear.json": None, "session-start-compact.json": None,
        "session-start.json": None}, out


def test_shape_survives_the_scrub() -> None:
    """Scrub VALUES, keep SHAPE — the decode boundary is tested against shape.

    A scrubber that dropped keys would make every fixture decode-test vacuous.
    """
    out = run_scrubber([{"hook_event_name": "PermissionDenied",
                         "reason": PROSE,
                         "tool_name": "Write",
                         "session_id": "deadbeef-0000-1111-2222-333344445555"}])
    doc = out["permission-denied.json"]
    assert set(doc) == {"hook_event_name", "reason", "tool_name", "session_id"}, (
        f"the scrubber changed the key set to {sorted(doc)}")
    assert doc["tool_name"] == "Write", "a value carrying no content was rewritten"


def test_the_real_home_directory_never_reaches_the_output() -> None:
    """A nested real home directory is scrubbed, in both of its alphabets.

    Named bug this catches: Claude Code slugifies a project path into the
    transcript filename, so one capture carries the same home directory as
    `/Users/<name>/...` AND as `-Users-<name>-...`. A literal replace fixes the
    first and sails past the second. Breaking either branch of `scrub_path`
    turns this red.

    The script also refuses outright if anything slips through, so this asserts
    the invariant the script promises rather than the branch it takes.
    """
    home = str(pathlib.Path.home())
    out = run_scrubber([{"hook_event_name": "PermissionDenied",
                         "reason": "x",
                         "note": {"plain": home + "/src/thing",
                                  "slug": home.replace("/", "-") + "-src-thing"}}])
    text = json.dumps(out["permission-denied.json"])
    assert home not in text, "the real home directory survived in its plain form"
    assert home.replace("/", "-") not in text, (
        "the real home directory survived in its slugified form; "
        "that is the encoding a literal replace sails past")


def test_a_background_task_keeps_only_its_type_and_status() -> None:
    """The decoder reads those two, so a fixture without them proves nothing.

    A task also carries the command line and a description of it. Those are
    content, and so is any key a later agent version adds.
    """
    out = run_scrubber([{"hook_event_name": "Stop",
                         "background_tasks": [
                             {"id": PROSE, "type": "shell", "status": "running",
                              "description": PROSE, "command": PROSE, "later": PROSE},
                             {"id": "2", "type": "subagent", "status": "completed"}]}])
    tasks = out["stop-background-task.json"]["background_tasks"]
    assert tasks == [
        {"id": "REDACTED", "type": "shell", "status": "running",
         "description": "REDACTED", "command": "REDACTED", "later": "REDACTED"},
        {"id": "REDACTED", "type": "subagent", "status": "completed"}], tasks


def test_a_background_task_list_of_another_shape_is_blanked() -> None:
    """Whatever an agent puts there next, its text does not pass through."""
    for value in ({"command": PROSE}, PROSE, [PROSE]):
        out = run_scrubber([{"hook_event_name": "Stop", "background_tasks": value}])
        assert PROSE not in json.dumps(out), value


def test_the_error_text_of_a_failed_call_is_scrubbed() -> None:
    """`error` holds what the command printed, on PostToolUseFailure.

    `error_details` is its sibling on StopFailure.
    """
    out = run_scrubber([{"hook_event_name": "PostToolUseFailure", "error": PROSE},
                        {"hook_event_name": "StopFailure", "error_details": PROSE}])
    assert out["post-tool-use-failure.json"]["error"] == "REDACTED"
    assert out["stop-failure.json"]["error_details"] == "REDACTED"


def test_the_title_of_a_notification_is_scrubbed() -> None:
    """It is written by the agent, as `message` beside it is."""
    out = run_scrubber([{"hook_event_name": "Notification", "title": PROSE,
                         "notification_type": "idle_prompt"}])
    assert out["notification-idle-prompt.json"]["title"] == "REDACTED"


def test_one_event_name_with_two_meanings_gives_two_fixtures() -> None:
    """A permission prompt and an idle prompt share an event name.

    One file per event name kept whichever came first, so the other transition
    would have had no recorded payload behind it.
    """
    out = run_scrubber([
        {"hook_event_name": "Notification", "notification_type": "permission_prompt", "message": PROSE},
        {"hook_event_name": "Notification", "notification_type": "idle_prompt", "message": PROSE},
        {"hook_event_name": "Stop", "background_tasks": []},
        {"hook_event_name": "Stop", "background_tasks": [{"type": "shell", "status": "running"}]}])
    assert sorted(out) == ["notification-idle-prompt.json", "notification-permission-prompt.json",
                           "stop-background-task.json", "stop.json"], sorted(out)
    assert out["notification-idle-prompt.json"]["message"] == "REDACTED"


def test_the_scratch_directory_names_no_machine() -> None:
    """The scratch path carries the user's numeric id and a session number.

    In both alphabets, for the reason the home directory test gives.
    """
    out = run_scrubber([{"hook_event_name": "Interrupt",
                         "scratchpad_dir": "/private/tmp/claude-777/s/123456789012/scratchpad",
                         "transcript_path": "/x/-private-tmp-claude-777-s-123456789012-scratchpad/t.jsonl"}])
    text = json.dumps(out["interrupt.json"])
    assert "777" not in text and "123456789012" not in text, text


def main() -> int:
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    failed = 0
    for t in tests:
        try:
            t()
            print(f"PASS {t.__name__}")
        except Exception as exc:  # a KeyError is a failure too, not the end of the run
            failed += 1
            print(f"FAIL {t.__name__}: {exc!r}")
    print(f"\n{len(tests) - failed}/{len(tests)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
