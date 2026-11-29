#!/usr/bin/env python3
"""kb.py: loads the knowledge-base articles (`kb/<slug>.md`) and renders their Markdown to safe HTML.

Stdlib only, no CLI, nothing from the network. Other code imports it with importlib, like report.py imports stats.py.

  load_articles(kb_dir)    a list of Article, one per top-level `*.md` file (subfolders, other files and dot-files
                           are skipped; a folder that does not exist gives []). Newest first, the same date by
                           slug, an article without a valid date last.
  render_markdown(text)    the HTML of a Markdown text (the subset below).

An article starts with a header: a `---` first line, `key: value` lines, a closing `---`. A value may be quoted
with "..." or '...'. Keys: `title`, `date` (YYYY-MM-DD), `question`, `tags` (a flow list `[a, b]`, `[]`, or a block
list of `- a` lines). Unknown keys are ignored. CRLF line endings and a UTF-8 BOM are read like LF. A broken header
still gives an article: the title is then the slug with hyphens as spaces, and `problems` lists what is wrong, each
one of: no header, the header is not closed, no title, no date, the date is not YYYY-MM-DD, no question,
tags is not a list, not UTF-8 (the file is then decoded with replacement characters).

Article fields: slug, path (`kb/<slug>.md`), title, date (YYYY-MM-DD or ""), date_shown (`29. 11. 2026`, no
leading zeros), question, tags (a list), html (the rendered body), problems (a list). Every text field is already
HTML-escaped (for a plain file name slug and path are unchanged), so a page can put them in the HTML as they are.

The Markdown subset: headings (level n becomes h(n+1), at most h6); paragraphs (lines joined with a space);
**bold**, *italic*, _italic_, `code` (nothing inside is parsed), [text](url) (a link only for http:, https: and
mailto:, any other link shows its text); bullet (- * +) and numbered (1.) lists that nest by indentation, an
indented line continues the item above; tables (header row, `| --- |` row, rows); fenced code (``` or ~~~, the
language is ignored, an unclosed fence runs to the end); images `![alt](file)` show only their alt text in a
placeholder. Anything else (blockquotes, rules, raw HTML) is shown as escaped text. All article text is escaped.
"""
import datetime
import html
import os
import re
from collections import namedtuple

Article = namedtuple("Article", "slug path title date date_shown question tags html problems")

DATE_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
KEY_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_-]*)[ \t]*:[ \t]*(.*)")
ITEM_RE = re.compile(r"[ \t]*-(?:[ \t]+(.*))?")
HEADING_RE = re.compile(r"(#{1,6})[ \t]+(.+?)[ \t]*")
LIST_RE = re.compile(r"([ \t]*)([-*+]|[0-9]+\.)[ \t]+(.*)")
SEPARATOR_RE = re.compile(r"[ \t]*\|?[ \t]*:?-+:?[ \t]*(\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*")
FENCE_RE = re.compile(r"[ \t]*(`{3,}|~{3,})")
INLINE_RE = re.compile(
    r"`(?P<code>[^`]+)`"
    r"|!\[(?P<alt>[^\]]*)\]\([^)]*\)"
    r"|\[(?P<text>[^\]]+)\]\((?P<url>(?:[^()\s]|\([^()\s]*\))+)\)")
LINK_SCHEMES = ("http:", "https:", "mailto:")


def esc(text):
    return html.escape(text, quote=True)


def _unquote(value):
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        return value[1:-1]
    return value


def _flow_items(inner):
    """Splits `a, "b, c", d` at the commas outside quotes."""
    items, cur, quote = [], "", ""
    for ch in inner:
        if quote:
            cur += ch
            if ch == quote:
                quote = ""
        elif ch in "\"'":
            quote = ch
            cur += ch
        elif ch == ",":
            items.append(cur)
            cur = ""
        else:
            cur += ch
    items.append(cur)
    return [_unquote(i) for i in items if i.strip()]


def _read_header(lines):
    """The key/value pairs of the header lines: a string, or a list for a block list."""
    fields = {}
    i = 0
    while i < len(lines):
        m = KEY_RE.fullmatch(lines[i])
        i += 1
        if not m:
            continue
        key, value = m.group(1).lower(), m.group(2).strip()
        if value:
            fields[key] = value
            continue
        items = []
        while i < len(lines) and ITEM_RE.fullmatch(lines[i]):
            items.append(_unquote(ITEM_RE.fullmatch(lines[i]).group(1) or ""))
            i += 1
        fields[key] = items
    return fields


def _parse_date(value):
    """The date as YYYY-MM-DD and as `29. 11. 2026`, or None when it is not a real date."""
    if not DATE_RE.fullmatch(value):
        return None
    try:
        d = datetime.date.fromisoformat(value)
    except ValueError:
        return None
    return value, "%d. %d. %d" % (d.day, d.month, d.year)


def _parse_article(slug, raw):
    problems = []
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        text = raw.decode("utf-8", errors="replace")
        problems.append("not UTF-8")
    text = text.lstrip("\ufeff").replace("\r\n", "\n").replace("\r", "\n")
    lines = text.split("\n")
    title = question = date = date_shown = ""
    tags = []
    body = text
    if lines[0].strip() != "---":
        problems.append("no header")
    else:
        end = next((n for n in range(1, len(lines)) if lines[n].strip() == "---"), None)
        # a `---` rule in the body of an article whose header was never closed is not the closing line:
        # the lines before it must all be header lines (blank, `key: value` or a list item)
        if end is not None and not all(not l.strip() or KEY_RE.fullmatch(l) or ITEM_RE.fullmatch(l)
                                       for l in lines[1:end]):
            end = None
        if end is None:
            problems.append("the header is not closed")
            body = "\n".join(lines[1:])
        else:
            body = "\n".join(lines[end + 1:])
            fields = _read_header(lines[1:end])
            title = fields.get("title") if isinstance(fields.get("title"), str) else ""
            title = _unquote(title)
            if not title:
                problems.append("no title")
            raw_date = fields.get("date")
            if not raw_date or not isinstance(raw_date, str):
                problems.append("no date")
            else:
                parsed = _parse_date(_unquote(raw_date))
                if parsed:
                    date, date_shown = parsed
                else:
                    problems.append("the date is not YYYY-MM-DD")
            question = fields.get("question") if isinstance(fields.get("question"), str) else ""
            question = _unquote(question)
            if not question:
                problems.append("no question")
            raw_tags = fields.get("tags", [])
            if isinstance(raw_tags, list):
                tags = [t for t in raw_tags if t]
            elif raw_tags.startswith("[") and raw_tags.endswith("]"):
                tags = _flow_items(raw_tags[1:-1])
            else:
                problems.append("tags is not a list")
    if not title:
        title = slug.replace("-", " ")
    return Article(esc(slug), esc("kb/%s.md" % slug), esc(title), date, date_shown, esc(question),
                   [esc(t) for t in tags], render_markdown(body), problems)


def load_articles(kb_dir):
    try:
        names = os.listdir(kb_dir)
    except OSError:
        return []
    articles = []
    for name in names:
        full = os.path.join(kb_dir, name)
        if name.startswith(".") or not name.endswith(".md") or not os.path.isfile(full):
            continue
        with open(full, "rb") as f:
            articles.append(_parse_article(name[:-3], f.read()))
    articles.sort(key=lambda a: a.slug)
    articles.sort(key=lambda a: a.date, reverse=True)
    # the articles without a date have "" and so are last; the reverse sort keeps their order by slug
    return articles


# ---- Markdown ----

def _emphasis(text):
    out = esc(text)
    out = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", out)
    out = re.sub(r"(?<!\*)\*(?![\s*])(.+?)(?<![\s*])\*(?!\*)", r"<em>\1</em>", out)
    out = re.sub(r"(?<!\w)_(?!\s)(.+?)(?<!\s)_(?!\w)", r"<em>\1</em>", out)
    return out


def _inline(text):
    out, pos = [], 0
    for m in INLINE_RE.finditer(text):
        out.append(_emphasis(text[pos:m.start()]))
        pos = m.end()
        if m.group("code") is not None:
            out.append("<code>%s</code>" % esc(m.group("code")))
        elif m.group("text") is None:
            out.append('<span class="kb-image">%s</span>' % esc(m.group("alt")))
        elif m.group("url").strip().lower().startswith(LINK_SCHEMES):
            out.append('<a href="%s">%s</a>' % (esc(m.group("url").strip()), _emphasis(m.group("text"))))
        else:
            out.append(_emphasis(m.group("text")))
    out.append(_emphasis(text[pos:]))
    return "".join(out)


def _cells(line):
    line = line.strip()
    if line.startswith("|"):
        line = line[1:]
    if line.endswith("|"):
        line = line[:-1]
    return [c.strip() for c in line.split("|")]


def _is_table_start(lines, i):
    return (i + 1 < len(lines) and "|" in lines[i] and "|" in lines[i + 1]
            and SEPARATOR_RE.fullmatch(lines[i + 1]) is not None)


def _render_list(items):
    out, stack = [], []  # stack: (indent, tag)
    for indent, tag, text in items:
        while stack and indent < stack[-1][0]:
            out.append("</li></%s>" % stack.pop()[1])
        if not stack:
            out.append("<%s><li>%s" % (tag, _inline(text)))
            stack.append((indent, tag))
        elif indent > stack[-1][0]:
            out.append("<%s><li>%s" % (tag, _inline(text)))
            stack.append((indent, tag))
        elif tag != stack[-1][1]:
            out.append("</li></%s><%s><li>%s" % (stack[-1][1], tag, _inline(text)))
            stack[-1] = (indent, tag)
        else:
            out.append("</li><li>%s" % _inline(text))
    while stack:
        out.append("</li></%s>" % stack.pop()[1])
    return "".join(out)


def render_markdown(text):
    lines = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    blocks = []
    i = 0
    while i < len(lines):
        line = lines[i]
        fence = FENCE_RE.match(line)
        heading = HEADING_RE.fullmatch(line.strip()) if not line.startswith((" ", "\t")) else None
        if not line.strip():
            i += 1
        elif fence:
            marker = fence.group(1)
            code = []
            i += 1
            while i < len(lines) and not (len(lines[i].strip()) >= len(marker)
                                          and set(lines[i].strip()) == {marker[0]}):
                code.append(lines[i])
                i += 1
            i += 1  # the closing fence (or past the end)
            blocks.append("<pre><code>%s</code></pre>" % esc("\n".join(code)))
        elif heading:
            level = min(len(heading.group(1)) + 1, 6)
            blocks.append("<h%d>%s</h%d>" % (level, _inline(heading.group(2)), level))
            i += 1
        elif _is_table_start(lines, i):
            head = _cells(line)
            i += 2
            rows = []
            while i < len(lines) and lines[i].strip() and "|" in lines[i]:
                rows.append(_cells(lines[i]))
                i += 1
            tr = lambda cells, tag: "<tr>%s</tr>" % "".join("<%s>%s</%s>" % (tag, _inline(c), tag) for c in cells)
            blocks.append("<table><thead>%s</thead><tbody>%s</tbody></table>"
                          % (tr(head, "th"), "".join(tr(r, "td") for r in rows)))
        elif LIST_RE.fullmatch(line):
            items = []
            while i < len(lines):
                m = LIST_RE.fullmatch(lines[i])
                if m:
                    tag = "ol" if m.group(2)[0].isdigit() else "ul"
                    items.append([len(m.group(1).expandtabs(4)), tag, m.group(3).strip()])
                    i += 1
                elif lines[i].strip() and lines[i][0] in " \t":
                    items[-1][2] += " " + lines[i].strip()
                    i += 1
                elif not lines[i].strip() and i + 1 < len(lines) and LIST_RE.fullmatch(lines[i + 1]):
                    i += 1
                else:
                    break
            blocks.append(_render_list(items))
        else:
            para = []
            while i < len(lines) and lines[i].strip() and not (
                    para and (FENCE_RE.match(lines[i]) or LIST_RE.fullmatch(lines[i])
                              or _is_table_start(lines, i)
                              or HEADING_RE.fullmatch(lines[i].strip()) and not lines[i].startswith((" ", "\t")))):
                para.append(lines[i].strip())
                i += 1
            blocks.append("<p>%s</p>" % _inline(" ".join(para)))
    return "\n".join(blocks)
