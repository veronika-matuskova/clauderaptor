#!/usr/bin/env python3
"""Claude Code statusline."""
import datetime, json, math, os, re, subprocess, sys, time

RED = '1;38;2;206;73;73'
# The scheduled runs that leave a one-line status file, in the order their warnings show:
# (label, state folder, file, hours after which the last good run is stale)
RUNS = (('tasks sync', 'clauderaptor-tasks', 'sync-status', 72),   # scripts/tasks-sync.sh
        ('insights', 'clauderaptor', 'insights-status', 216))      # scripts/insights.sh, weekly

def run_state(folder, name, stale_hours):
    """A status file as (kind, text), or None. kind is 'failed' (text: the file's line) or 'stale' (text: the
    time of the last good run); None for a recent good run, a missing file, or one that can't be read or
    parsed."""
    try:
        base = os.environ.get('XDG_STATE_HOME') or os.path.join(os.path.expanduser('~'), '.local', 'state')
        # errors='replace': a reason can quote a command's output, cut in the middle of a character
        with open(os.path.join(base, folder, name), encoding='utf-8', errors='replace') as fh:
            line = fh.readline().rstrip('\n')
        if line.startswith('failed '):
            return ('failed', line)
        if line.startswith('ok '):
            t = datetime.datetime.fromisoformat(line[3:])
            if t.tzinfo is not None and (datetime.datetime.now(datetime.timezone.utc) - t).total_seconds() > stale_hours * 3600:
                return ('stale', line[3:])
    except Exception:
        pass
    return None

def sync_state():
    """(label, kind, text) of each run that needs a warning."""
    found = []
    for label, folder, name, stale_hours in RUNS:
        st = run_state(folder, name, stale_hours)
        if st is not None:
            found.append((label, *st))
    return found

def sync_warning():
    """The status line's warning texts."""
    return [f"{label} {kind}" for label, kind, _ in sync_state()]

def session_message():
    """The session-start message for the user, one line per warning, or ''."""
    lines = []
    for label, kind, text in sync_state():
        if kind == 'stale':
            lines.append(f"{label} stale: last ok {text[:16]}")
            continue
        m = re.match(r'failed (\d{4}-\d\d-\d\dT\d\d:\d\d)\S*: (.*)', text)
        lines.append(f"{label} failed {m.group(1)}: {m.group(2)}" if m else f"{label} {text}")
    return '\n'.join(lines)

if '--session-start' in sys.argv[1:]:
    # A SessionStart hook: stdin is ignored, and only a JSON systemMessage is printed (plain stdout would go
    # to Claude's context). Never fails.
    try:
        msg = session_message()
        if msg:
            sys.stdout.write(json.dumps({'systemMessage': msg}) + '\n')
    except Exception:
        pass
    sys.exit(0)

RAW = sys.stdin.read()
try:
    j = json.loads(RAW)
except Exception:
    j = {}

def f(path):
    cur = j
    for p in path.split('.'):
        if not isinstance(cur, dict) or p not in cur or cur[p] is None:
            return ''
        cur = cur[p]
    if isinstance(cur, bool):
        return 'true' if cur else 'false'
    return str(cur)

def num(v, default=0.0):
    try: return float(v)
    except (TypeError, ValueError): return default

def i(v): return max(0, int(num(v)))

out = []
def emit(codes, text):
    out.append(f"\x1b[{codes}m{text}\x1b[0m" if codes else text)

# Context thresholds (tokens) and their colours; marked as separators in the bar.
LIMITS = [(100_000, '38;5;226'), (200_000, '38;5;214'), (500_000, '38;5;167')]

def bar(pct, color, width=20):
    """Bar with a separator at each limit that falls inside the context window."""
    p = min(100.0, max(0.0, num(pct)))
    n = round(p * width / 100)
    cells = [(color, '█') if k < n else ('', '░') for k in range(width)]
    size = num(f('context_window.context_window_size'))
    if size > 0:
        for limit, lc in LIMITS:
            pos = round(limit * width / size)
            if 0 < pos < width:
                cells[pos] = ('1;' + lc, '│')
    return ''.join(f"\x1b[{c}m{t}\x1b[0m" if c else t for c, t in cells)

def tok(v):
    n = i(v)
    if n < 1000: return str(n)
    if n < 1_000_000:
        w, d = n // 1000, (n % 1000) // 100
        return f"{w}k" if d == 0 else f"{w}.{d}k"
    w, d = n // 1_000_000, (n % 1_000_000) // 100_000
    return f"{w}M" if d == 0 else f"{w}.{d}M"

def dur(ms):
    t = i(ms) // 1000
    if t < 60: return f"{t}s"
    m, s = divmod(t, 60)
    if m < 60: return f"{m}m {s}s" if s else f"{m}m"
    h, mm = divmod(m, 60)
    return f"{h}h {mm}m" if mm else f"{h}h"

def rel(v):
    if not v: return ''
    diff = math.floor(num(v) - time.time())
    if diff <= 0: return ''
    if diff < 60: return f"T-{diff}s"
    if diff < 3600: return f"T-{diff // 60}m{diff % 60:02d}s"
    return f"T-{diff // 3600}h{(diff % 3600) // 60:02d}m"

def git(*args):
    cwd = f('workspace.current_dir') or f('cwd')
    if not cwd: return ''
    try:
        # GIT_OPTIONAL_LOCKS=0: don't take index.lock, so we never block Claude's own git commands
        return subprocess.run(['git', '-C', cwd, *args], capture_output=True, text=True, timeout=2,
                              env={**os.environ, 'GIT_OPTIONAL_LOCKS': '0'}).stdout.strip()
    except Exception:
        return ''

# Line 1: model | effort | context bar | tokens | duration | cost
emit('1', f('model.display_name')); emit('', ' | ')
if f('thinking.enabled') == 'true':
    emit('', f('effort.level'))
emit('', ' | ')
used = num(f('context_window.total_input_tokens'))
size = num(f('context_window.context_window_size'))
# Not used_percentage: that counts against the auto-compact window, not the context window shown next to it
pct = used * 100 / size if size > 0 else 0
color = '38;5;167' if used > 500000 else '38;5;214' if used > 200000 else '38;5;226' if used > 100000 else '38;5;114'
emit('', bar(pct, color))
emit('', ' | ')
emit('', f"{tok(f('context_window.total_input_tokens'))}/{tok(f('context_window.context_window_size'))} ({i(pct)}%)")
emit('', ' | '); emit('', dur(f('cost.total_duration_ms')))
emit('', ' | '); emit('', f"${num(f('cost.total_cost_usd')):.2f}")
out.append('\n')

# Line 2: cwd | branch | dirty
cwd = f('workspace.current_dir'); home = os.path.expanduser('~')
emit('', '~' + cwd[len(home):] if home and cwd.startswith(home) else cwd)
emit('', ' | '); emit('', git('rev-parse', '--abbrev-ref', 'HEAD') or f('workspace.git_worktree'))
emit('', ' | ')
emit(RED, '✗') if git('status', '--porcelain') else emit('1;38;2;37;153;56', '✓')
out.append('\n')

# Line 3: rate limits as "label left% - time until reset", the prompt cache's countdown, warnings
def until(v):
    if not v: return ''
    t = math.floor(num(v) - time.time())
    if t <= 0: return ''
    d, t = divmod(t, 86400); h, t = divmod(t, 3600); m = t // 60
    return ' '.join(x for x in (f"{d}d" if d else '', f"{h}h" if d or h else '', f"{m}m") if x)

def limit(label, key):
    used = f(f'rate_limits.{key}.used_percentage')
    if used == '': return f"{label} --"
    left = max(0, 100 - round(num(used)))
    color = '38;5;114' if left > 50 else '38;5;226' if left > 20 else '38;5;167'
    reset = until(f(f'rate_limits.{key}.resets_at'))
    return f"{label} \x1b[{color}m{left}%\x1b[0m" + (f" - {reset}" if reset else '')

def cache():
    """How long until the session's prompt cache expires, or '' when Claude Code reports no cache."""
    if f('prompt_cache.caching_observed') != 'true': return ''
    expires = f('prompt_cache.expires_at')
    left = num(expires) - time.time()
    if left <= 0:   # no expires_at (null): the last answer used no cache
        size = i(f('prompt_cache.recache_tokens_if_cold'))
        return "cache: \x1b[38;5;167mcold" + (f", {tok(size)} to rewrite" if size else '') + "\x1b[0m"
    color = '38;5;114' if left > 1200 else '38;5;226' if left >= 300 else '38;5;167'
    return f"cache: \x1b[{color}m{until(expires) if left >= 60 else '<1m'}\x1b[0m"

out.append(limit('7d:', 'seven_day') + ' | ' + limit('5h:', 'five_hour'))
if cache_left := cache():
    emit('', ' | ' + cache_left)
for warning in sync_warning():
    emit('', ' | '); emit(RED, warning)

sys.stdout.write(''.join(out))
