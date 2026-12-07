#!/usr/bin/env python3
"""kb.py: loads the knowledge-base articles (`kb/<slug>.md`) and renders their Markdown to safe HTML.

Stdlib only, no CLI, nothing from the network. Other code imports it with importlib, like report.py imports stats.py.

  load_articles(kb_dir)    a list of Article, one per top-level `*.md` file (subfolders, other files and dot-files
                           are skipped; a folder that does not exist gives []). Newest first, the same date by
                           slug, an article without a valid date last.
  render_markdown(text, kb_dir=None, scope="kb", problems=None)
                           the HTML of a Markdown text (the subset below). With a kb_dir, an SVG image is inlined
                           (see below); scope is the prefix of the figure ids (`<scope>_<n>`), and problems, when it
                           is a list, gets the image problems appended.
  find_kb_dir(option=None) the KB folder: the option, else $CLAUDERAPTOR_KB_DIR, else `<main checkout>/kb` (through
                           git's common dir, like tasks.find_tasks_dir); None when git fails. It never raises and
                           does not check that the folder exists.
  article_id(slug)         the HTML id of an article's reading pane entry: `kb-a-<slug>` for a slug of only
                           A-Za-z0-9-, else `kb-ax-<hex of the slug's UTF-8>`; the slug is the Article's (escaped) field.
  inline_svg(path, scope)  the cleaned `<svg>...</svg>` of an SVG file; raises OSError when the file cannot be
                           read and ValueError when it is not a valid SVG.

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

SVG diagrams. With a kb_dir, an image that is the only thing in its paragraph and whose target is a plain file name
ending in `.svg` (no `/`, no backslash, no `..`, not starting with a dot; any case) is read from kb_dir and inlined:
`<figure id="<fig>" class="kb-figure"><svg ...>...</svg><figcaption>alt</figcaption></figure>`, without the
figcaption when the alt text is empty. `<fig>` is `kb_<slug>_<n>` (n counts the article's figures from 1; a slug with
characters other than A-Za-z0-9- gives `kbx_<hex of the slug>_<n>`), so ids stay unique on a page with many articles.
Every other image keeps the alt-text placeholder and adds no problem. When the file cannot be read or is not a valid
SVG the alt text is shown and the article's problems get one of these (name is HTML-escaped):
  image <name> not found
  image <name> is not a valid SVG
Not valid: a DOCTYPE or ENTITY, not parseable, a root other than svg.
inline_svg cleans the file: only allow-listed elements and attributes stay (no script, foreignObject, image, a, use,
animations, no on* attributes, no href, nothing namespaced); `url(` stays only as `url(#id)`, rewritten to the
figure's ids, and a declaration or attribute with any other `url(` or a backslash is dropped; every id gets the
`<fig>_` prefix (an id with other characters is dropped); `<style>` loses comments and @-rules, and each selector is
prefixed with `#<fig> `. The result starts with `<svg` and has the SVG namespace as its default xmlns.
"""
import datetime
import html
import os
import re
import subprocess
import xml.etree.ElementTree as ET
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
IMAGE_RE = re.compile(r"!\[(?P<alt>[^\]]*)\]\((?P<src>[^)]*)\)")
LINK_SCHEMES = ("http:", "https:", "mailto:")

SVG_NS = "http://www.w3.org/2000/svg"
SVG_TAGS = frozenset("svg g defs title desc style path rect circle ellipse line polyline polygon text tspan "
                     "linearGradient radialGradient stop marker".split())
SVG_ATTRS = frozenset(
    "id class style viewBox width height x y x1 y1 x2 y2 cx cy r rx ry fx fy d points dx dy transform opacity "
    "fill fill-opacity fill-rule stroke stroke-width stroke-opacity stroke-dasharray stroke-linecap "
    "stroke-linejoin font-family font-size font-weight font-style text-anchor dominant-baseline offset "
    "stop-color stop-opacity gradientUnits gradientTransform marker-start marker-mid marker-end markerWidth "
    "markerHeight markerUnits refX refY orient preserveAspectRatio role aria-label".split())
DOCTYPE_RE = re.compile(r"<!(?:DOCTYPE|ENTITY)", re.I)
ID_RE = re.compile(r"[A-Za-z0-9_-]+")
URL_REF_RE = re.compile(r"url\(\s*(['\"]?)#([A-Za-z0-9_-]+)\1\s*\)", re.I)
BAD_VALUE_RE = re.compile(r"image-set\(|image\(|src\(|cross-fade\(|element\(|expression\(|-moz-binding|@import|javascript:",
                          re.I)
ID_SELECTOR_RE = re.compile(r"#([A-Za-z0-9_-]+)")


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


def _parse_article(slug, raw, kb_dir=None):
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
    # a file name that isn't UTF-8 keeps its surrogate escapes in the slug (for the id); the text shown has them as \xNN
    shown = slug.encode("utf-8", "surrogateescape").decode("utf-8", "backslashreplace")
    if not title:
        title = shown.replace("-", " ")
    if re.fullmatch(r"[A-Za-z0-9-]+", slug):
        scope = "kb_" + slug
    else:
        scope = "kbx_" + slug.encode("utf-8", "surrogateescape").hex()
    return Article(esc(slug), esc("kb/%s.md" % shown), esc(title), date, date_shown, esc(question),
                   [esc(t) for t in tags], render_markdown(body, kb_dir, scope, problems), problems)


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
            articles.append(_parse_article(name[:-3], f.read(), kb_dir))
    articles.sort(key=lambda a: a.slug)
    articles.sort(key=lambda a: a.date, reverse=True)
    # the articles without a date have "" and so are last; the reverse sort keeps their order by slug
    return articles


def find_kb_dir(option=None):
    path = option or os.environ.get("CLAUDERAPTOR_KB_DIR")
    if path:
        return path
    here = os.path.dirname(os.path.realpath(__file__))
    try:
        r = subprocess.run(["git", "-C", here, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                           capture_output=True, text=True)
    except OSError:
        return None
    if r.returncode != 0 or not r.stdout.strip():
        return None
    return os.path.join(os.path.dirname(r.stdout.strip()), "kb")


def article_id(slug):
    """The id of an article's element on the KB page, from its slug (the Article's field, so already escaped)."""
    plain = html.unescape(slug)
    if re.fullmatch(r"[A-Za-z0-9-]+", plain):
        return "kb-a-" + plain
    return "kb-ax-" + plain.encode("utf-8", "surrogateescape").hex()


# ---- SVG ----

def _split_top(text, sep):
    """Splits at sep outside quotes and parentheses."""
    parts, cur, quote, depth = [], [], "", 0
    for ch in text:
        if quote:
            if ch == quote or ch == "\n":
                quote = ""
        elif ch in "\"'":
            quote = ch
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth = max(0, depth - 1)
        elif ch == sep and depth == 0:
            parts.append("".join(cur))
            cur = []
            continue
        cur.append(ch)
    parts.append("".join(cur))
    return parts


def _safe_value(value, fig):
    """The value with its `url(#id)` rewritten to the figure's ids, or None when it must be dropped."""
    if "\\" in value or BAD_VALUE_RE.search(value):
        return None
    if len(re.findall(r"url\(", value, re.I)) != len(URL_REF_RE.findall(value)):
        return None
    return URL_REF_RE.sub(lambda m: "url(#%s_%s)" % (fig, m.group(2)), value)


def _css_decls(css, fig):
    out = []
    for decl in _split_top(css, ";"):
        decl = decl.strip()
        if ":" in decl:
            safe = _safe_value(decl, fig)
            if safe is not None:
                out.append(safe)
    return "; ".join(out)


def _css_rules(css):
    """The (prelude, body) of the top-level rules; @-statements ending in `;` are skipped. None when the braces or
    quotes do not balance."""
    rules = []
    quote, paren, depth, start, body_start, prelude, i = "", 0, 0, 0, 0, "", 0
    while i < len(css):
        ch = css[i]
        if quote:
            if ch == "\n":
                return None  # CSS ends a string at a newline: what follows is not inside it
            if ch == "\\":
                i += 1
            elif ch == quote:
                quote = ""
        elif ch in "\"'":
            quote = ch
        elif ch == "(":
            paren += 1
        elif ch == ")":
            paren = max(0, paren - 1)
        elif ch == ";" and depth == 0 and paren == 0:
            start = i + 1
        elif ch == "{":
            if depth == 0:
                prelude, body_start = css[start:i], i + 1
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth < 0:
                return None
            if depth == 0:
                rules.append((prelude.strip(), css[body_start:i]))
                start = i + 1
        i += 1
    return rules if depth == 0 and not quote else None


def _scope_css(css, fig):
    css = re.sub(r"/\*.*?(?:\*/|\Z)", "", css, flags=re.S)
    rules = _css_rules(css)
    if rules is None:
        return ""
    out = []
    for prelude, body in rules:
        if not prelude or prelude.startswith("@") or "\\" in prelude or "{" in prelude or "}" in prelude or "{" in body or "}" in body:
            continue
        decls = _css_decls(body, fig)
        sels = ["#%s %s" % (fig, ID_SELECTOR_RE.sub(lambda m: "#%s_%s" % (fig, m.group(1)), s.strip()))
                for s in _split_top(prelude, ",") if s.strip() and s.strip()[0] not in "~+>"]
        if decls and sels:
            out.append("%s {%s}" % (", ".join(sels), decls))
    return "\n".join(out)


def _clean_element(el, fig, root=False):
    tag = el.tag
    if not isinstance(tag, str):
        return ""
    if tag.startswith("{"):
        ns, _, tag = tag[1:].partition("}")
        if ns != SVG_NS:
            return ""
    if tag not in SVG_TAGS:
        return ""
    attrs = ' xmlns="%s"' % SVG_NS if root else ""
    for key, value in el.attrib.items():
        if key not in SVG_ATTRS:
            continue
        if key == "id":
            if not ID_RE.fullmatch(value):
                continue
            value = "%s_%s" % (fig, value)
        elif key == "style":
            value = _css_decls(re.sub(r"/\*.*?(?:\*/|\Z)", "", value, flags=re.S), fig)
        else:
            value = _safe_value(value, fig)
        if value:
            attrs += ' %s="%s"' % (key, esc(value))
    if tag == "style":
        body = _scope_css(el.text or "", fig)
        return "<style%s>%s</style>" % (attrs, html.escape(body, quote=False)) if body else ""
    inner = html.escape(el.text or "", quote=False)
    for child in el:
        inner += _clean_element(child, fig) + html.escape(child.tail or "", quote=False)
    return "<%s%s>%s</%s>" % (tag, attrs, inner, tag)


def inline_svg(path, scope):
    """The cleaned `<svg>` markup of the file at path; scope is the figure id that prefixes the element ids."""
    with open(path, "rb") as f:
        raw = f.read()
    try:
        text = raw.decode("utf-8").lstrip("\ufeff")
    except UnicodeDecodeError:
        raise ValueError("not UTF-8")
    if DOCTYPE_RE.search(text):
        raise ValueError("DOCTYPE or ENTITY")
    try:
        root = ET.fromstring(text)
    except ET.ParseError as e:
        raise ValueError("not parseable: %s" % e)
    if root.tag not in ("svg", "{%s}svg" % SVG_NS):
        raise ValueError("the root is not svg")
    try:
        return _clean_element(root, scope, root=True)
    except RecursionError:
        raise ValueError("nested too deep")


def _plain_svg_name(name):
    return (name.lower().endswith(".svg") and not name.startswith(".") and ".." not in name
            and "/" not in name and "\\" not in name)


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


def render_markdown(text, kb_dir=None, scope="kb", problems=None):
    lines = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    blocks = []
    figures = 0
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
            joined = " ".join(para)
            image = IMAGE_RE.fullmatch(joined)
            name = image.group("src").strip() if image else ""
            if kb_dir is not None and image and _plain_svg_name(name):
                fig = "%s_%d" % (scope, figures + 1)
                try:
                    svg = inline_svg(os.path.join(kb_dir, name), fig)
                except (OSError, ValueError) as e:
                    if problems is not None:
                        problems.append("image %s %s" % (esc(name), "not found" if isinstance(e, OSError)
                                                         else "is not a valid SVG"))
                else:
                    figures += 1
                    alt = image.group("alt")
                    blocks.append('<figure id="%s" class="kb-figure">%s%s</figure>' % (
                        fig, svg, "<figcaption>%s</figcaption>" % esc(alt) if alt.strip() else ""))
                    continue
            blocks.append("<p>%s</p>" % _inline(joined))
    return "\n".join(blocks)
