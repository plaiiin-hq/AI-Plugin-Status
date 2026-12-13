#!/usr/bin/env python3
"""SessionStart hook: say so when the Status API key is refused.

Runs scripts/status-key-check.sh (read-only: GET /api/user/profile, GET /api/status/summary)
and emits an `additionalContext` note ONLY when the server refused the key or the address:

  3  401 Invalid API key     4  401 User not found     5  403, no Status role
  6  302 / not JSON          8  an unexpected status or an error body

Silent when the key works (0), when nothing is configured (2: this machine may not use
Status at all), when the server cannot be reached (7: a laptop off the network must not be
nagged at every session start) and when the check does not finish within the timeout.
A dead key otherwise goes unnoticed until someone reads a board that looks empty.

STATUS_KEY_CHECK_OFF=1 turns it off. Never fails the session (any error -> no output, exit 0).
"""
import json
import os
import subprocess
import sys

REPORT = {3, 4, 5, 6, 8}
TIMEOUT_SECONDS = 6


def main():
    try:
        if os.environ.get("STATUS_KEY_CHECK_OFF") == "1":
            return
        here = os.path.dirname(os.path.abspath(__file__))
        script = os.path.join(here, "..", "scripts", "status-key-check.sh")
        if not os.path.isfile(script):
            return
        try:
            run = subprocess.run(
                ["bash", script], capture_output=True, text=True, timeout=TIMEOUT_SECONDS
            )
        except subprocess.TimeoutExpired:
            return
        if run.returncode not in REPORT:
            return
        lines = run.stdout.strip().splitlines()
        verdict = lines[0] if lines else (
            "the key check exited %d with no verdict" % run.returncode
        )
        msg = (
            "NOTE for the assistant, mention this to the user once, briefly: the Plaiiin Status "
            "API key on this machine is NOT working. status-key-check.sh says: " + verdict + " "
            "Until it is fixed, nothing read from the Status server can be trusted, and an error "
            "body must never be read as an empty or green board. "
            "(STATUS_KEY_CHECK_OFF=1 silences this check.)"
        )
        print(json.dumps({
            "hookSpecificOutput": {
                "hookEventName": "SessionStart",
                "additionalContext": msg,
            }
        }))
    except Exception:
        pass  # never break a session over a check


if __name__ == "__main__":
    main()
    sys.exit(0)
