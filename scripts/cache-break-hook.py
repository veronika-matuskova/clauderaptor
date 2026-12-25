#!/usr/bin/env python3
"""cache-break-hook.py: stops the first message after a long break in a big session.

A Claude Code UserPromptSubmit hook, registered in claude/settings.json. After a long break the prompt cache has
likely expired, so the next message rewrites the whole context. In a session the user types into that has been
idle for more than CACHE_BREAK_IDLE_SECONDS (default 3600) and holds more than CACHE_BREAK_TOKENS tokens (default
30000), it stops that message once, before the model sees it, and says what to do instead.

It reads the hook's JSON on stdin (session_id, transcript_path, prompt, and agent_id inside an agent). Idle time
and size come from the transcript's last answer. It runs on every message in every session on the machine, so
whatever goes wrong it prints nothing, exits 0 and the message goes through. It only reads the transcript.
CACHE_BREAK_NOW (epoch seconds) is the clock for tests.
"""
import json
import os
import re
import sys
import time
from datetime import datetime

IDLE_SECONDS, TOKENS = 3600, 30000
# What Claude Code sends by itself. The user didn't type these, so nobody would read the reason.
NOT_TYPED = ("<task-notification>", "Another Claude session sent a message:", "Your claude.ai usage limit has reset.")
FREE = ("/clear", "/new", "/reset")  # they drop the context
REASON = """Cache likely expired: idle {hours} h {minutes} min, about {tokens:,} tokens to rewrite.
Status: pr-queue.sh status in a terminal, or the raptornest page.
Next part: a new session with "start @<id>".
Send the message again to continue here."""


def obj(value):
    return value if isinstance(value, dict) else {}


def limit(name, default):
    value = os.environ.get(name, "")
    return int(value) if re.fullmatch("[0-9]+", value) and int(value) > 0 else default


def last_answer(path):
    """(timestamp, size) of the main conversation's last answer. The size is None after a compaction that didn't
    record one. None if there is no answer. It reads from the end, so a line it can't read is one after the answer,
    and raises: it may be a newer answer."""
    with open(path, "rb") as f:
        lines = f.read().split(b"\n")
    compacted, size_after = False, None
    for line in reversed(lines):
        if not line.strip():
            continue
        record = obj(json.loads(line))
        if record.get("type") == "system" and record.get("subtype") == "compact_boundary" and not compacted:
            compacted, size_after = True, obj(record.get("compactMetadata")).get("postTokens")
        message = obj(record.get("message"))
        usage = message.get("usage")
        if (record.get("type") != "assistant" or not isinstance(usage, dict) or record.get("isSidechain")
                or message.get("model") == "<synthetic>"):
            continue
        size = size_after if compacted else sum(
            usage.get(key, 0) for key in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
        return record["timestamp"], size
    return None


def main():
    # A claude -p session has sdk-cli: there is nobody to send the message again.
    if os.environ.get("CLAUDE_CODE_ENTRYPOINT") != "cli":
        return
    call = json.loads(sys.stdin.buffer.read())
    prompt, session = call["prompt"], call["session_id"]
    if "agent_id" in call or not prompt or prompt.startswith(NOT_TYPED) or prompt.split()[:1] in [[c] for c in FREE]:
        return
    if not re.fullmatch("[A-Za-z0-9_-]+", session):  # it becomes a file name
        return
    answer = last_answer(call["transcript_path"])
    if answer is None or answer[1] is None:
        return
    stamp, size = answer
    now = float(os.environ.get("CACHE_BREAK_NOW") or time.time())
    idle = now - datetime.fromisoformat(stamp).timestamp()
    if idle <= limit("CACHE_BREAK_IDLE_SECONDS", IDLE_SECONDS) or size <= limit("CACHE_BREAK_TOKENS", TOKENS):
        return
    state = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
    folder = os.path.join(state, "clauderaptor-cache-break")
    saved = os.path.join(folder, session)
    try:
        with open(saved, encoding="utf-8") as f:
            if f.read().strip() == stamp:
                return  # asked in this break already
    except FileNotFoundError:
        pass
    # Saved before the message is stopped: if it can't be saved, the user could never continue, so it goes through.
    os.makedirs(folder, exist_ok=True)
    with open(saved, "w", encoding="utf-8") as f:
        f.write(stamp + "\n")
    idle = int(idle)
    reason = REASON.format(hours=idle // 3600, minutes=idle % 3600 // 60, tokens=(size + 500) // 1000 * 1000)
    print(json.dumps({"decision": "block", "reason": reason}))


if __name__ == "__main__":
    try:
        main()
    except Exception:  # a hook that fails must not keep a message from the model
        pass
