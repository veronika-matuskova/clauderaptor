#!/usr/bin/env python3
"""artifacts-hook.py: records the user's claude.ai artifacts in private/artifacts.json.

A Claude Code PostToolUse hook, registered in claude/settings.json for the tools in TOOLS. It reads the hook's
JSON on stdin (tool_name, tool_input, tool_response, cwd) and adds or updates the artifacts the answer names.
It runs in every session on the machine, so whatever goes wrong it prints nothing, exits 0 and leaves the file
as it was. It writes only in the private/ folder next to its own scripts/ folder, and never creates that folder.

The file's format, and what the user may edit in it: README.md, "Artifacts list".
"""
import fcntl
import json
import os
import subprocess
import sys
import tempfile
from datetime import datetime, timezone

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
PRIVATE = os.path.join(ROOT, "private")
FILE = os.path.join(PRIVATE, "artifacts.json")
# The private repo ignores .tasks-*, so a temp file left by a killed run is never synced.
TMP_PREFIX = ".tasks-artifacts-"
VERSION = 1
GIT_TIMEOUT = 3  # seconds

LIST = "mcp__claude-artifacts__list_artifacts"
DELETE = "mcp__claude-artifacts__delete_artifact"
DOCS = ("mcp__claude_ai_Claude_Docs__batch", "mcp__claude_ai_Claude_Docs__update")
TOOLS = (LIST, DELETE, *DOCS,
         "mcp__claude-artifacts__publish_files", "mcp__claude-artifacts__publish_version",
         "mcp__claude-artifacts__edit_version", "mcp__claude-artifacts__create_from_type")
# A list with one of these inputs is not the whole list. Without them it holds at most limit items: 1 to
# LIST_MAX, and any other value means LIST_DEFAULT.
LIST_FILTERS = ("query", "type", "shared_only", "by_name", "cursor", "paged")
LIST_DEFAULT, LIST_MAX = 200, 500


def text(value):
    """value if it is a string (a lone surrogate, which UTF-8 can't hold, becomes ?), else None."""
    return value.encode("utf-8", "replace").decode("utf-8") if isinstance(value, str) else None


def obj(value):
    return value if isinstance(value, dict) else {}


def answers(response):
    """The JSON objects in the answer's text blocks: a block's whole text, or else its first line."""
    found = []
    for block in response if isinstance(response, list) else []:
        body = obj(block).get("text")
        if not isinstance(body, str):
            continue
        for part in (body, body.split("\n", 1)[0]):
            try:
                value = json.loads(part)
            except ValueError:
                continue
            if isinstance(value, dict):
                found.append(value)
            break
    return found


def utc(value):
    """An ISO time as YYYY-MM-DDTHH:MM:SSZ (one without an offset is taken as UTC), or None."""
    try:
        when = datetime.fromisoformat(value)
        when = when.astimezone(timezone.utc) if when.tzinfo else when.replace(tzinfo=timezone.utc)
    except (TypeError, ValueError, OverflowError):
        return None
    return when.replace(microsecond=0).isoformat().replace("+00:00", "Z")


def now():
    return utc(datetime.now(timezone.utc).isoformat())


def repo_of(cwd):
    """The folder name of the main checkout that cwd is in, or None."""
    if not isinstance(cwd, str) or not cwd:
        return None
    private = os.path.realpath(PRIVATE)
    if os.path.commonpath([private, os.path.realpath(cwd)]) == private:
        return os.path.basename(ROOT) or None  # private/ is a repo of its own, inside this checkout
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE")}
    try:
        out = subprocess.run(["git", "-C", cwd, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             env=env, timeout=GIT_TIMEOUT, check=True).stdout
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    return text(os.path.basename(os.path.dirname(os.fsdecode(out).rstrip("\n")))) or None


def find(entries, name):
    """The entry whose id, link or last part of the link is name, or None."""
    if not isinstance(name, str) or not name:
        return None
    for key in (lambda e: e.get("id"), lambda e: e.get("link"),
                lambda e: str(e.get("link") or "").rstrip("/").rsplit("/", 1)[-1]):
        for entry in entries:
            if isinstance(entry, dict) and key(entry) == name:
                return entry
    return None


def record(entries, entry, slug, values):
    """Sets the values that aren't None on entry; with no entry, adds one if there is an id, a title and a link."""
    if entry is None:
        if not slug or values.get("title") is None or not values.get("link"):
            return
        entry = {"id": slug, "title": None, "link": None, "kind": None, "updated": None, "repo": None,
                 "deleted": False, "manual": {}}
        entries.append(entry)
    entry.update({k: v for k, v in values.items() if v is not None})


def apply_list(entries, given, found):
    lists = [a["artifacts"] for a in found if isinstance(a.get("artifacts"), list)]
    if not lists:
        return
    items = [obj(item) for one in lists for item in one]
    listed = []
    for item in items:
        slug = text(item.get("slug"))
        entry = find(entries, slug)
        listed.append(entry)
        gone = item.get("soft_deleted") is True
        if item.get("rel") != "mine" or (gone and entry is None):
            continue
        record(entries, entry, slug, {"title": text(item.get("title")), "link": text(item.get("url")) or None,
                                      "kind": text(item.get("type_title")), "updated": utc(item.get("updated_at")),
                                      "deleted": gone})
        listed.append(find(entries, slug))
    limit = given.get("limit")
    if isinstance(limit, bool) or not isinstance(limit, (int, float)) or not 1 <= limit <= LIST_MAX:
        limit = LIST_DEFAULT
    complete = not any(key in given for key in LIST_FILTERS) and len(items) < limit
    if complete and all(text(item.get("slug")) for item in items):  # an item without an id could be any of them
        for entry in entries:
            if isinstance(entry, dict) and not any(entry is one for one in listed):
                entry["deleted"] = True


def apply_change(entries, tool, given, answer, repo, called):
    """One create, update or delete answer."""
    frame, container, ref = obj(answer.get("frame")), obj(given.get("container")), obj(given.get("ref"))
    create = obj(container.get("create"))
    if tool in DOCS:
        if answer.get("verdict") != "allow":
            return
        answer = {**frame, "title": frame.get("title", create.get("name")), "type_title": "Docs" if create else None}
    slug = text(answer.get("slug"))
    names = [slug] if slug else [given.get("slug"), container.get("id"),
                                 ref.get("id") if ref.get("object") == "project" else None]
    entry = next((e for e in (find(entries, name) for name in names) if e is not None), None)
    if tool == DELETE:
        if entry is not None and answer.get("deleted") is True:
            entry["deleted"] = True
        return
    record(entries, entry, slug, {"title": text(answer.get("title")), "link": text(answer.get("url")) or None,
                                  "kind": text(answer.get("type_title")),
                                  "updated": utc(answer.get("updated_at")) or called, "repo": repo,
                                  "deleted": False})


def load():
    """The list file's content, a new one if there is no file, or None if it isn't one this version understands."""
    try:
        with open(FILE, "rb") as f:
            data = json.loads(f.read())
    except FileNotFoundError:
        return {"version": VERSION, "artifacts": []}
    known = isinstance(data, dict) and type(data.get("version")) is int and data["version"] == VERSION
    return data if known and isinstance(data.get("artifacts"), list) else None


def dump(data):
    return json.dumps(data, ensure_ascii=False, indent=2) + "\n"


def save(content):
    fd, tmp = tempfile.mkstemp(prefix=TMP_PREFIX, dir=PRIVATE)  # mode 0600
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(content)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, FILE)
    except BaseException:
        os.unlink(tmp)
        raise


def main():
    call = json.loads(sys.stdin.buffer.read())
    tool, given, found = call["tool_name"], obj(call.get("tool_input")), answers(call.get("tool_response"))
    if tool not in TOOLS or not found:
        return
    called = now()
    lock = os.open(PRIVATE, os.O_RDONLY | os.O_DIRECTORY)  # fails when there is no private/
    repo = None if tool in (LIST, DELETE) else repo_of(call.get("cwd"))  # before the lock: git may take seconds
    fcntl.flock(lock, fcntl.LOCK_EX)  # until the process ends
    data = load()
    if data is None:
        return
    before = dump(data)
    if tool == LIST:
        apply_list(data["artifacts"], given, found)
    else:
        for answer in found:
            apply_change(data["artifacts"], tool, given, answer, repo, called)
    after = dump(data)
    if after != before:
        save(after.encode("utf-8"))


if __name__ == "__main__":
    try:
        main()
    except Exception:  # a hook must never disturb the session
        pass
