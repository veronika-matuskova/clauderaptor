# shellcheck shell=bash
# Tests for apps/stats/kb.py: loading the KB articles and rendering their Markdown. Only made-up articles in $TMP.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

KB="$ROOT/apps/stats/kb.py"
cat >"$TMP/drv.py" <<'PY'
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("kb", sys.argv[1])
kb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(kb)
cmd = sys.argv[2]
if cmd == "render":
    print(kb.render_markdown(sys.stdin.read()))
elif cmd == "rendk":  # rendk <kb_dir> <scope>: the HTML
    print(kb.render_markdown(sys.stdin.read(), sys.argv[3], sys.argv[4], []))
elif cmd == "rendn":  # rendn <kb_dir> <scope>: the HTML, problems is None
    print(kb.render_markdown(sys.stdin.read(), sys.argv[3], sys.argv[4]))
elif cmd == "rendp":  # rendp <kb_dir> <scope>: the problems
    p = []
    kb.render_markdown(sys.stdin.read(), sys.argv[3], sys.argv[4], p)
    print(json.dumps(p))
elif cmd == "svg":  # svg <path> <scope>
    print(kb.inline_svg(sys.argv[3], sys.argv[4]))
elif cmd == "finddir":  # finddir: find_kb_dir() with no option
    print(kb.find_kb_dir())
elif cmd == "slugs":
    print(",".join(a.slug for a in kb.load_articles(sys.argv[3])))
else:  # get <dir> <slug> <field>
    a = next(a for a in kb.load_articles(sys.argv[3]) if a.slug == sys.argv[4])
    v = getattr(a, sys.argv[5])
    print(v if isinstance(v, str) else json.dumps(v))
PY
D="$TMP/kb"; mkdir -p "$D"
# g <slug> <field>: a field of an article in $D; slugs: the slugs in order
g() { python3 -I -B "$TMP/drv.py" "$KB" get "$D" "$1" "$2"; }
slugs() { python3 -I -B "$TMP/drv.py" "$KB" slugs "${1:-$D}"; }
# r <markdown>: its HTML
r() { printf '%s' "$1" | python3 -I -B "$TMP/drv.py" "$KB" render; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1"; printf '       got:      %s\n       expected: %s\n' "$2" "$3"; fi; }
# art <slug> <text...>: writes $D/<slug>.md
art() { local s="$1"; shift; printf '%b' "$*" >"$D/$s.md"; }
BT='`'; F3="$BT$BT$BT"
OKH='---\ntitle: T\ndate: 2026-11-29\nquestion: Q?\ntags: [a]\n---\nbody\n'

echo "-- only top-level *.md load (A1)"
mkdir -p "$D/sub"
art a "$OKH"; printf '%b' "$OKH" >"$D/sub/x.md"; printf '%b' "$OKH" >"$D/.hidden.md"; echo hi >"$D/notes.txt"
mkdir "$D/dir.md"
eq "one article" "$(slugs)" "a"
eq "slug" "$(g a slug)" "a"
eq "path" "$(g a path)" "kb/a.md"
eq "missing folder gives []" "$(slugs "$TMP/nope")" ""
printf 'x' >"$TMP/afile"
eq "a regular file as kb_dir gives []" "$(slugs "$TMP/afile")" ""
eq "a regular file as kb_dir prints an empty list" "$(python3 -I -B -c "
import importlib.util
s=importlib.util.spec_from_file_location('kb','$KB'); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.load_articles('$TMP/afile'))")" "[]"
eq "missing folder prints an empty list" "$(python3 -I -B -c "
import importlib.util
s=importlib.util.spec_from_file_location('kb','$KB'); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.load_articles('$TMP/nope'))")" "[]"
rm -rf "$D"; mkdir "$D"

echo "-- a good header (A2)"
art q '---\ntitle: "Quoted title"\ndate: 2026-11-29\nquestion: Why?\ntags: [x, y]\nextra: ignored\n---\nbody\n'
art u "---\ntitle: Plain title\ndate: 2026-01-05\nquestion: 'What now?'\ntags: []\n---\nbody\n"
art blk '---\ntitle: Block\ndate: 2026-01-05\nquestion: Q\ntags:\n  - one\n  - "two, three"\n---\nbody\n'
art em '---\ntitle: Empty tags\ndate: 2026-01-05\nquestion: Q\ntags:\n---\nbody\n'
art qt '---\ntitle: T\ndate: 2026-01-05\nquestion: Q\ntags: ["a, b", c]\n---\nbody\n'
art qd '---\ntitle: T\ndate: "2026-11-29"\nquestion: Q\n---\nbody\n'
eq "quoted date" "$(g qd date)" "2026-11-29"
eq "quoted date has no problems" "$(g qd problems)" "[]"
art bd '---\ntitle: T\ndate:\n  - 2026-11-29\nquestion: Q\n---\nbody\n'
eq "a block list as date is no date" "$(g bd problems)" '["no date"]'
art sq "---\ntitle: T\ndate: 2026-11-29\nquestion: Q\ntags: ['a, b']\n---\nbody\n"
eq "a comma inside a single-quoted flow tag" "$(g sq tags)" '["a, b"]'
eq "quoted title" "$(g q title)" "Quoted title"
eq "unquoted title" "$(g u title)" "Plain title"
eq "date" "$(g q date)" "2026-11-29"
eq "date_shown" "$(g q date_shown)" "29. 11. 2026"
eq "date_shown has no leading zeros" "$(g u date_shown)" "5. 1. 2026"
eq "question" "$(g q question)" "Why?"
eq "quoted question" "$(g u question)" "What now?"
eq "flow tags" "$(g q tags)" '["x", "y"]'
eq "empty flow tags" "$(g u tags)" '[]'
eq "block tags" "$(g blk tags)" '["one", "two, three"]'
eq "flow tags with a quoted comma" "$(g qt tags)" '["a, b", "c"]'
eq "empty tags: gives []" "$(g em tags)" '[]'
eq "empty tags: is no problem" "$(g em problems)" '[]'
eq "good header: no problems" "$(g q problems)" '[]'
eq "body rendered" "$(g q html)" "<p>body</p>"

echo "-- header problems (A3)"
rm -rf "$D"; mkdir "$D"
art my-first-note 'just text\n'
eq "no header" "$(g my-first-note problems)" '["no header"]'
eq "no header: title from slug" "$(g my-first-note title)" "my first note"
eq "no header: whole text is the body" "$(g my-first-note html)" "<p>just text</p>"
art my-first-note '---\ndate: 2026-11-29\nquestion: Q\n---\nbody\n'
eq "no title" "$(g my-first-note problems)" '["no title"]'
eq "no title: slug title" "$(g my-first-note title)" "my first note"
art my-first-note '---\ntitle:\ndate: 2026-11-29\nquestion: Q\n---\nbody\n'
eq "empty title" "$(g my-first-note problems)" '["no title"]'
art my-first-note '---\ntitle: T\nquestion: Q\n---\nbody\n'
eq "no date" "$(g my-first-note problems)" '["no date"]'
art my-first-note '---\ntitle: T\ndate: 2026-11-29\n---\nbody\n'
eq "no question" "$(g my-first-note problems)" '["no question"]'
art my-first-note '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\ntags: a, b\n---\nbody\n'
eq "tags is not a list" "$(g my-first-note problems)" '["tags is not a list"]'
art my-first-note '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\nbody\n'
eq "closed header, no tags key: no problem" "$(g my-first-note problems)" '[]'
art my-first-note '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\nbody\n'
eq "header not closed" "$(g my-first-note problems)" '["the header is not closed"]'
eq "header not closed: title from slug" "$(g my-first-note title)" "my first note"
art my-first-note '---\ntitle: T\n\ndate: 2026-11-29\nquestion: Q\n\n---\nbody\n'
eq "blank lines inside a header are fine" "$(g my-first-note problems)" '[]'
art my-first-note '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n\nIntro paragraph\n\n---\n\nmore\n'
eq "a later --- rule does not close the header" "$(g my-first-note problems)" '["the header is not closed"]'
assert_contains "a later --- rule: the intro is kept" "$(g my-first-note html)" "<p>Intro paragraph</p>"
assert_contains "a later --- rule: the text after it is kept" "$(g my-first-note html)" "<p>more</p>"
art my-first-note '---\ntitle: T\ndate: 2026-11-29\nquestion:\n---\nbody\n'
eq "empty question" "$(g my-first-note problems)" '["no question"]'
art my-first-note '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\ntags:\n  - a\n  -\n---\nbody\n'
eq "a bare - in a block list is dropped" "$(g my-first-note tags)" '["a"]'
eq "a bare - in a block list: no problem" "$(g my-first-note problems)" '[]'
for d in 2026-11-31 2026-1-5 2026-13-01 29.11.2026 2026-11-29x; do
  art my-first-note "---\ntitle: T\ndate: $d\nquestion: Q\n---\nbody\n"
  eq "bad date $d" "$(g my-first-note problems)" '["the date is not YYYY-MM-DD"]'
  eq "bad date $d: date empty" "$(g my-first-note date_shown)" ""
done
art my-first-note '---\ntitle: T\ndate: 2026-11-30\nquestion: Q\n---\nbody\n'
eq "a valid date passes" "$(g my-first-note problems)" '[]'
art my-first-note '---\n---\n'
eq "several problems, in order" "$(g my-first-note problems)" '["no title", "no date", "no question"]'

art my-first-note '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\ntags: [a, b\n---\nbody\n'
eq "an unclosed flow list is not a list" "$(g my-first-note problems)" '["tags is not a list"]'
art my-first-note '---\ntitle: "\ndate: 2026-11-29\nquestion: Q\n---\nbody\n'
eq "a lone quote is no quoted value" "$(g my-first-note title)" "&quot;"
art my-first-note '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\nbody\n'
eq "an unclosed header keeps the lines as body" "$(g my-first-note html)" "<p>title: T date: 2026-11-29 question: Q body</p>"

echo "-- order (A4)"
rm -rf "$D"; mkdir "$D"
art c '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\n'
art b '---\ntitle: T\ndate: 2026-11-30\nquestion: Q\n---\n'
art a '---\ntitle: T\ndate: 2026-11-30\nquestion: Q\n---\n'
art bad '---\ntitle: T\ndate: 2026-11-31\nquestion: Q\n---\n'
art aa 'nothing\n'
eq "newest first, then slug, undated last" "$(slugs)" "a,b,c,aa,bad"

echo "-- unusual files (A5)"
rm -rf "$D"; mkdir "$D"
art lf '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\ntags: [a]\n---\nline one\nline two\n'
art crlf '---\r\ntitle: T\r\ndate: 2026-11-29\r\nquestion: Q\r\ntags: [a]\r\n---\r\nline one\r\nline two\r\n'
printf '\xef\xbb\xbf---\ntitle: T\ndate: 2026-11-29\nquestion: Q\ntags: [a]\n---\nline one\nline two\n' >"$D/bom.md"
for f in title date question tags html problems; do
  eq "CRLF $f" "$(g crlf $f)" "$(g lf $f)"
  eq "BOM $f" "$(g bom $f)" "$(g lf $f)"
done
printf -- '---\rtitle: T\rdate: 2026-11-29\rquestion: Q\rtags: [a]\r---\rline one\rline two\r' >"$D/cr.md"
eq "CR-only problems" "$(g cr problems)" "$(g lf problems)"
eq "CR-only html" "$(g cr html)" "$(g lf html)"
eq "LF html" "$(g lf html)" "<p>line one line two</p>"
printf -- '---\ntitle: T\xff\ndate: 2026-11-29\nquestion: Q\n---\nbody\n' >"$D/bad.md"
eq "invalid UTF-8" "$(g bad problems)" '["not UTF-8"]'
eq "invalid UTF-8 is replaced" "$(g bad title)" "T$(printf '\xef\xbf\xbd')"
: >"$D/empty.md"
eq "empty file" "$(g empty problems)" '["no header"]'
eq "empty file title" "$(g empty title)" "empty"
eq "empty file html" "$(g empty html)" ""

echo "-- blocks (A6)"
eq "## is h3" "$(r '## Hi')" "<h3>Hi</h3>"
eq "# is h2" "$(r '# Hi')" "<h2>Hi</h2>"
eq "###### is h6" "$(r '###### Hi')" "<h6>Hi</h6>"
eq "####### is no heading" "$(r '####### Hi')" "<p>####### Hi</p>"
eq "heading needs a space" "$(r '#Hi')" "<p>#Hi</p>"
eq "two lines are one p" "$(r $'one\ntwo')" "<p>one two</p>"
eq "a blank line starts a new p" "$(r $'one\n\ntwo')" $'<p>one</p>\n<p>two</p>'
eq "an indented hash line stays in the paragraph" "$(r $'one\n  ## H')" "<p>one ## H</p>"
eq "a heading ends a paragraph" "$(r $'one\n## H')" $'<p>one</p>\n<h3>H</h3>'
eq "closed fence" "$(r "${F3}py"$'\n<b> **x**\n  keep\n'"$F3"$'\nafter')" $'<pre><code>&lt;b&gt; **x**\n  keep</code></pre>\n<p>after</p>'
eq "an info line does not close a fence" "$(r "$F3"$'\na\n'"${F3}py"$'\nb\n'"$F3")" $'<pre><code>a\n```py\nb</code></pre>'
eq "tilde fence" "$(r $'~~~\ncode\n~~~')" "<pre><code>code</code></pre>"
eq "an indented fence" "$(r $'  '"$F3"$'\n<b>\n  '"$F3"$'\nafter')" $'<pre><code>&lt;b&gt;</code></pre>\n<p>after</p>'
eq "a longer closing fence closes" "$(r "$F3"$'\ncode\n'"$F3${BT}"$'\ntext')" $'<pre><code>code</code></pre>\n<p>text</p>'
eq "a four-backtick fence is not closed by a three-backtick line" "$(r "$F3$BT"$'\n'"${F3}py"$'\nx\n'"$F3"$'\n'"$F3$BT"$'\nafter')" $'<pre><code>```py\nx\n```</code></pre>\n<p>after</p>'
eq "unclosed fence runs to the end" "$(r "$F3"$'\ncode\n\nmore')" $'<pre><code>code\n\nmore</code></pre>'
eq "a ~~~ line does not close a backtick fence" "$(r "$F3"$'\na\n~~~\nb\n'"$F3")" $'<pre><code>a\n~~~\nb</code></pre>'
eq "a fence interrupts a paragraph" "$(r $'text\n'"$F3"$'\nc\n'"$F3")" $'<p>text</p>\n<pre><code>c</code></pre>'
T=$'| a | b |\n| --- | :-: |\n| 1 | 2 |\n| 3 | 4 |'
eq "table" "$(r "$T")" '<table><thead><tr><th>a</th><th>b</th></tr></thead><tbody><tr><td>1</td><td>2</td></tr><tr><td>3</td><td>4</td></tr></tbody></table>'
eq "table without separator is a p" "$(r $'| a | b |\n| 1 | 2 |')" "<p>| a | b | | 1 | 2 |</p>"
eq "table ends at a blank line" "$(r $'a | b\n--- | ---\n1 | 2\n\ntext')" $'<table><thead><tr><th>a</th><th>b</th></tr></thead><tbody><tr><td>1</td><td>2</td></tr></tbody></table>\n<p>text</p>'
eq "table interrupts a paragraph" "$(r $'intro\n| a |\n| - |\n| 1 |')" $'<p>intro</p>\n<table><thead><tr><th>a</th></tr></thead><tbody><tr><td>1</td></tr></tbody></table>'
eq "table ends at a line without a pipe" "$(r $'| a |\n| - |\n| 1 |\ntext')" $'<table><thead><tr><th>a</th></tr></thead><tbody><tr><td>1</td></tr></tbody></table>\n<p>text</p>'
eq "a --- line without a pipe is no separator" "$(r $'a | b\n---')" "<p>a | b ---</p>"
eq "bullet list" "$(r $'- a\n* b\n+ c')" "<ul><li>a</li><li>b</li><li>c</li></ul>"
eq "nested list closes correctly" "$(r $'- a\n    - b\n    - c\n- d')" "<ul><li>a<ul><li>b</li><li>c</li></ul></li><li>d</li></ul>"
eq "two levels back up" "$(r $'- a\n  - b\n    - c\n- d')" "<ul><li>a<ul><li>b<ul><li>c</li></ul></li></ul></li><li>d</li></ul>"
eq "back up one level" "$(r $'- a\n  - b\n    - c\n  - d')" "<ul><li>a<ul><li>b<ul><li>c</li></ul></li><li>d</li></ul></li></ul>"
eq "numbered list" "$(r $'1. a\n2. b')" "<ol><li>a</li><li>b</li></ol>"
eq "ol inside ul" "$(r $'- a\n  1. b')" "<ul><li>a<ol><li>b</li></ol></li></ul>"
eq "ul then ol at the same level" "$(r $'- a\n1. b')" "<ul><li>a</li></ul><ol><li>b</li></ol>"
eq "indented continuation joins its li" "$(r $'- a\n  more\n- b')" "<ul><li>a more</li><li>b</li></ul>"
eq "blank line inside a list" "$(r $'- a\n\n- b')" "<ul><li>a</li><li>b</li></ul>"
eq "blank line then text ends a list" "$(r $'- a\n\ntext')" $'<ul><li>a</li></ul>\n<p>text</p>'
eq "unindented line ends a list" "$(r $'- a\ntext')" $'<ul><li>a</li></ul>\n<p>text</p>'
eq "tab indent nests" "$(r $'- a\n\t- b')" "<ul><li>a<ul><li>b</li></ul></li></ul>"
eq "a list interrupts a paragraph" "$(r $'text\n- a')" $'<p>text</p>\n<ul><li>a</li></ul>'
eq "a list followed by a newline" "$(r $'- a\n')" "<ul><li>a</li></ul>"
eq "empty text" "$(r '')" ""
eq "CR line endings" "$(printf 'one\r\ntwo' | python3 -I -B "$TMP/drv.py" "$KB" render)" "<p>one two</p>"

echo "-- inline (A7)"
eq "bold" "$(r '**x** y')" "<p><strong>x</strong> y</p>"
eq "italic *" "$(r '*x* y')" "<p><em>x</em> y</p>"
eq "italic _" "$(r '_x_ y')" "<p><em>x</em> y</p>"
eq "snake_case is not italic" "$(r 'a_b_c')" "<p>a_b_c</p>"
eq "underscore after a word char is not italic" "$(r 'a_b_ c')" "<p>a_b_ c</p>"
eq "lone star stays" "$(r '2 * 3 * 4')" "<p>2 * 3 * 4</p>"
eq "a star after a space does not close italic" "$(r '*a * b')" "<p>*a * b</p>"
eq "code" "$(r "${BT}a <b>$BT")" "<p><code>a &lt;b&gt;</code></p>"
eq "code is not parsed" "$(r "$BT"'**x** _y_ [a](https://e.com)'"$BT")" "<p><code>**x** _y_ [a](https://e.com)</code></p>"
eq "bold in a list item and heading" "$(r $'## **h**\n- *i*')" $'<h3><strong>h</strong></h3>\n<ul><li><em>i</em></li></ul>'
eq "https link" "$(r '[t](https://e.com/a?b=1&c=2)')" '<p><a href="https://e.com/a?b=1&amp;c=2">t</a></p>'
eq "http link" "$(r '[t](http://e.com)')" '<p><a href="http://e.com">t</a></p>'
eq "mailto link" "$(r '[t](mailto:a@b.c)')" '<p><a href="mailto:a@b.c">t</a></p>'
eq "scheme case" "$(r '[t](HTTPS://e.com)')" '<p><a href="HTTPS://e.com">t</a></p>'
eq "url with parens" "$(r '[t](https://e.com/a_(b))')" '<p><a href="https://e.com/a_(b)">t</a></p>'
eq "bold link text" "$(r '[**t**](https://e.com)')" '<p><a href="https://e.com"><strong>t</strong></a></p>'
eq "javascript link is text" "$(r '[click](javascript:alert(1))')" "<p>click</p>"
eq "the text of a refused link is escaped" "$(r '[<img src=x onerror=y>](javascript:z)')" "<p>&lt;img src=x onerror=y&gt;</p>"
eq "two-digit numbered item" "$(r '10. a')" "<ol><li>a</li></ol>"
eq "an opening _ before a space stays literal" "$(r '_ a_')" "<p>_ a_</p>"
eq "relative link is text" "$(r '[other](other-note.md)')" "<p>other</p>"
eq "protocol-relative link is text" "$(r '[x](//host/x)')" "<p>x</p>"
eq "data link is text" "$(r '[x](data:text/html,hi)')" "<p>x</p>"

echo "-- escaping (A8)"
X='<script>x</script> <img src=x onerror=y> & "q"'
rm -rf "$D"; mkdir "$D"
art xss "---\ntitle: $X\ndate: 2026-11-29\nquestion: $X\ntags: [\"$X\"]\n---\nbody $X\n\n$BT$X$BT\n\n[$X](https://e.com/\"><script>x</script>)\n\n$F3\n$X\n$F3\n\n- $X\n\n| $X |\n| - |\n| $X |\n\n## $X\n"
for f in title question; do
  v="$(g xss $f)"
  assert_not_contains "$f: no raw <script" "$v" "<script"
  assert_not_contains "$f: no raw <img" "$v" "<img"
  assert_contains "$f: escaped script" "$v" "&lt;script&gt;x&lt;/script&gt;"
  assert_contains "$f: escaped img" "$v" "&lt;img src=x onerror=y&gt; &amp; &quot;q&quot;"
done
v="$(g xss tags)"
assert_not_contains "tags: no raw <script" "$v" "<script"
assert_contains "tags: escaped" "$v" "&lt;script&gt;"
v="$(g xss html)"
assert_not_contains "html: no raw <script" "$v" "<script"
assert_not_contains "html: no raw <img" "$v" "<img"
assert_not_contains "html: no onerror= outside escapes" "${v//&lt;img src=x onerror=y&gt;/}" "onerror="
assert_contains "html: escaped script" "$v" "&lt;script&gt;x&lt;/script&gt;"
assert_contains "html: body text" "$v" "<p>body &lt;script&gt;x&lt;/script&gt; &lt;img src=x onerror=y&gt; &amp; &quot;q&quot;</p>"
assert_contains "html: code" "$v" "<code>&lt;script&gt;x&lt;/script&gt; &lt;img"
assert_contains "html: link url" "$v" 'href="https://e.com/&quot;&gt;&lt;script&gt;x&lt;/script&gt;"'
assert_contains "html: fence" "$v" "<pre><code>&lt;script&gt;"
assert_contains "html: heading" "$v" "<h3>&lt;script&gt;"
assert_contains "html: th" "$v" "<th>&lt;script&gt;"
assert_contains "html: td" "$v" "<td>&lt;script&gt;"
art 'x"y' '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\n'
eq "slug and path are escaped" "$(slugs)" "x&quot;y,xss"
rm -rf "$D"; mkdir "$D"
art s '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\n'
eq "the title of a plain file name" "$(g s path)" "kb/s.md"

echo "-- other markup is plain text (A9)"
eq "blockquote" "$(r '> quote')" "<p>&gt; quote</p>"
eq "rule" "$(r $'one\n\n---\n\ntwo')" $'<p>one</p>\n<p>---</p>\n<p>two</p>'
eq "div" "$(r '<div>hi</div>')" "<p>&lt;div&gt;hi&lt;/div&gt;</p>"
v="$(r $'> quote\n\n---\n\n<div>hi</div>')"
for t in "<blockquote" "<hr" "<div"; do assert_not_contains "no $t" "$v" "$t"; done

echo "-- images (A10)"
eq "svg image" "$(r '![A diagram](d.svg)')" '<p><span class="kb-image">A diagram</span></p>'
v="$(r '![x](https://example.com/a.png)')"
eq "remote image" "$v" '<p><span class="kb-image">x</span></p>'
for t in "<img" "<svg" "example.com" "d.svg"; do assert_not_contains "no $t" "$v$(r '![A diagram](d.svg)')" "$t"; done
eq "alt is escaped" "$(r '![<b>](d.svg)')" '<p><span class="kb-image">&lt;b&gt;</span></p>'
eq "image between text" "$(r 'a ![x](y.png) b')" '<p>a <span class="kb-image">x</span> b</p>'

echo "-- SVG figures (A1)"
# rk <markdown>: the HTML rendered with the kb dir $D and the scope kb_a; rp: its problems
rk() { printf '%s' "$1" | python3 -I -B "$TMP/drv.py" "$KB" rendk "$D" kb_a; }
rn() { printf '%s' "$1" | python3 -I -B "$TMP/drv.py" "$KB" rendn "$D" kb_a; }
rp() { printf '%s' "$1" | python3 -I -B "$TMP/drv.py" "$KB" rendp "$D" kb_a; }
# sv <svg text>: writes it to a fixture under $D and renders an image of it alone in a paragraph
sv() { printf '%s' "$1" >"$D/f.svg"; rk '![x](f.svg)'; }
W='<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'; E='</svg>'
BS=$'\\'
rm -rf "$D"; mkdir "$D"
printf '%s' "$W<rect/>$E" >"$D/d.svg"
art a '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\n![Alt](d.svg)\n\n![](d.svg)\n\n![<b>](d.svg)\n'
v="$(g a html)"
assert_contains "svg alone is a figure" "$v" '<figure id="kb_a_1" class="kb-figure"><svg'
assert_contains "figure has a figcaption" "$v" '<figcaption>Alt</figcaption></figure>'
assert_not_contains "figure is not in a p" "$v" "<p><figure"
assert_not_contains "no placeholder" "$v" "kb-image"
eq "inlined: no problems" "$(g a problems)" '[]'
assert_contains "second figure is kb_a_2" "$v" '<figure id="kb_a_2" class="kb-figure"><svg'
w="${v#*kb_a_2}"; w="${w%%kb_a_3*}"
assert_not_contains "empty alt: no figcaption" "$w" "figcaption"
assert_contains "the alt is escaped in the figcaption" "$v" "<figcaption>&lt;b&gt;</figcaption>"
eq "default scope" "$(printf '%s' '![x](d.svg)' | python3 -I -B -c "
import importlib.util,sys
s=importlib.util.spec_from_file_location('kb','$KB'); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.render_markdown(sys.stdin.read(), '$D')[:27])")" '<figure id="kb_1" class="kb'
eq "an xml declaration is accepted" "$(sv '<?xml version="1.0" encoding="UTF-8"?>'"$W<rect/>$E" | cut -c1-38)" '<figure id="kb_a_1" class="kb-figure">'

echo "-- only plain .svg names, alone in a paragraph (A2)"
printf '%s' "$W<rect/>$E" >"$TMP/d.svg"; printf '%s' "$W<rect/>$E" >"$D/D.SVG"
for t in https://example.com/d.svg sub/d.svg ../d.svg .d.svg d.png 'sub\d.svg'; do
  eq "not inlined: $t" "$(rk "![x]($t)")" '<p><span class="kb-image">x</span></p>'
  eq "not inlined, no problem: $t" "$(rp "![x]($t)")" '[]'
done
printf '%s' "$W<rect/>$E" >"$D/a..svg"
eq "a name with .. is not inlined" "$(rk '![x](a..svg)')" '<p><span class="kb-image">x</span></p>'
eq "a name with ..: no problem" "$(rp '![x](a..svg)')" '[]'
eq "image amid text" "$(rk 'a ![x](d.svg) b')" '<p>a <span class="kb-image">x</span> b</p>'
eq "image amid text: no problem" "$(rp 'a ![x](d.svg) b')" '[]'
eq "two images in a paragraph" "$(rk '![x](d.svg) ![y](d.svg)')" '<p><span class="kb-image">x</span> <span class="kb-image">y</span></p>'
eq "image in a list item" "$(rk '- ![x](d.svg)')" '<ul><li><span class="kb-image">x</span></li></ul>'
eq "image in a heading" "$(rk '## ![x](d.svg)')" '<h3><span class="kb-image">x</span></h3>'
eq "image in a table cell" "$(rk $'| a |\n| - |\n| ![x](d.svg) |')" '<table><thead><tr><th>a</th></tr></thead><tbody><tr><td><span class="kb-image">x</span></td></tr></tbody></table>'
eq "image with text on the next line" "$(rk $'![x](d.svg)\ntext')" '<p><span class="kb-image">x</span> text</p>'
assert_contains "upper case name is inlined" "$(rk '![x](D.SVG)')" '<figure id="kb_a_1"'
assert_contains "an image on a line of its own is inlined" "$(rk $'text\n\n![x](d.svg)\n\nmore')" '<figure id="kb_a_1"'
eq "part 1 image tests keep their output without a kb dir" "$(r '![x](d.svg)')" '<p><span class="kb-image">x</span></p>'

echo "-- missing and invalid SVGs (A3)"
mkdir "$D/dir.svg"
eq "missing file" "$(rp '![x](m.svg)')" '["image m.svg not found"]'
eq "a directory" "$(rp '![x](dir.svg)')" '["image dir.svg not found"]'
eq "missing: alt shown" "$(rk '![x](m.svg)')" '<p><span class="kb-image">x</span></p>'
eq "missing file, no problems list: the placeholder" "$(rn '![x](m.svg)')" '<p><span class="kb-image">x</span></p>'
eq "directory: alt shown" "$(rk '![x](dir.svg)')" '<p><span class="kb-image">x</span></p>'
printf '%s' '<svg><g></svg>' >"$D/broken.svg"; : >"$D/empty.svg"; printf '%s' '<html></html>' >"$D/root.svg"
printf '%s' '<!DOCTYPE svg><svg/>' >"$D/doctype.svg"; printf '%s' '<!doctype svg><svg/>' >"$D/lower.svg"
printf '%s' '<svg><!ENTITY a "b"></svg>' >"$D/entity.svg"
printf '%s' '<!DOCTYPE svg [<!ENTITY a "b">]><svg>&a;</svg>' >"$D/both.svg"
printf '\xff\xfe' >"$D/bytes.svg"
printf '%s' '<svg xmlns="urn:o"/>' >"$D/foreign.svg"
python3 -I -B -c "print('<svg>' + '<g>'*5000 + '</g>'*5000 + '</svg>')" >"$D/deep.svg"
for n in broken empty root doctype lower entity both bytes foreign deep; do
  eq "invalid $n: problem" "$(rp "![x]($n.svg)")" "[\"image $n.svg is not a valid SVG\"]"
  eq "invalid $n: alt shown" "$(rk "![x]($n.svg)")" '<p><span class="kb-image">x</span></p>'
done
eq "the name is escaped in the problem" "$(rp '![x](<b>.svg)')" '["image &lt;b&gt;.svg not found"]'
art hp '---\ndate: 2026-11-29\nquestion: Q\n---\n![x](m.svg)\n\n![y](m2.svg)\n'
eq "header problems come first, then the images in order" "$(g hp problems)" '["no title", "image m.svg not found", "image m2.svg not found"]'
eq "spaces around the image target: inlined" "$(rk '![x]( f.svg )' | grep -c '<figure id=\"kb_a_1\"')" "1"
eq "alt text of only spaces: no figcaption" "$(rk '![ ](f.svg)' | grep -c 'figcaption')" "0"
eq "a failed image does not use a figure number" "$(rk $'![x](m.svg)\n\n![y](d.svg)' | grep -c 'figure id="kb_a_1"')" "1"

echo "-- allowed elements and attributes survive (A4)"
ELS="svg g defs title desc style path rect circle ellipse line polyline polygon text tspan linearGradient radialGradient stop marker"
ATTRS="id class style viewBox width height x y x1 y1 x2 y2 cx cy r rx ry fx fy d points dx dy transform opacity fill fill-opacity fill-rule stroke stroke-width stroke-opacity stroke-dasharray stroke-linecap stroke-linejoin font-family font-size font-weight font-style text-anchor dominant-baseline offset stop-color stop-opacity gradientUnits gradientTransform marker-start marker-mid marker-end markerWidth markerHeight markerUnits refX refY orient preserveAspectRatio role aria-label"
A=""; for a in $ATTRS; do A="$A $a=\"1\""; done
v="$(sv '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9" width="9" height="9" preserveAspectRatio="none" role="img" aria-label="L" id="s" class="c" style="stroke: var(--axis, #888)" opacity="1"><title>t</title><desc>d</desc><style>.t {fill: red}</style><defs><linearGradient id="lg" gradientUnits="userSpaceOnUse" gradientTransform="scale(1)" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="red" stop-opacity="1"></stop></linearGradient><radialGradient cx="1" cy="1" r="1" fx="1" fy="1"></radialGradient><marker id="mk" markerWidth="3" markerHeight="3" markerUnits="strokeWidth" refX="1" refY="1" orient="auto"><path d="M0 0"></path></marker></defs><g transform="translate(1)"><rect x="1" y="1" width="2" height="2" rx="1" ry="1" fill="var(--text-primary, #0b0b0b)" fill-opacity="1" fill-rule="evenodd" stroke="red" stroke-width="1" stroke-opacity="1" stroke-dasharray="1" stroke-linecap="round" stroke-linejoin="round"></rect><circle cx="1" cy="1" r="1"></circle><ellipse cx="1" cy="1" rx="1" ry="1"></ellipse><line x1="0" y1="0" x2="1" y2="1" marker-start="url(#mk)" marker-mid="url(#mk)" marker-end="url(#mk)"></line><polyline points="0,0 1,1"></polyline><polygon points="0,0 1,1 2,0"></polygon><text x="1" y="1" dx="1" dy="1" font-family="serif" font-size="9" font-weight="bold" font-style="italic" text-anchor="middle" dominant-baseline="middle">hi<tspan>x</tspan></text></g></svg>')"
for e in $ELS; do
  case "$v" in *"<$e "*|*"<$e>"*) has=yes;; *) has=no;; esac
  eq "keeps <$e>" "$has" yes
done
for a in $ATTRS; do assert_contains "keeps $a=" "$v" " $a=\""; done
assert_contains "var() in an attribute is verbatim" "$v" 'fill="var(--text-primary, #0b0b0b)"'
assert_contains "var() in a style attribute is verbatim" "$v" 'style="stroke: var(--axis, #888)"'
assert_contains "the text survives" "$v" ">hi<tspan>x</tspan></text>"

echo "-- scripts, handlers and links are dropped (A5)"
v="$(sv "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" xmlns:o=\"urn:o\" onload=\"a()\" onClick=\"b()\" href=\"h\" xlink:href=\"#x\" foo=\"bar\"><script>alert(1)</script><foreignObject><div>hi</div></foreignObject><image href=\"h\"/><a href=\"h\"><rect id=\"ina\"/></a><use href=\"#x\"/><animate attributeName=\"x\"/><set attributeName=\"x\"/><o:thing/><rect id=\"keep\" onmouseover=\"c()\" ONCLICK=\"d()\"/></svg>")"
lc="${v,,}"
eq "an element with an allowed name in another namespace is dropped" "$(sv "$W<rect id=\"a\"/><o:rect xmlns:o=\"urn:o\" id=\"b\"/>$E" | grep -c 'kb_a_1_b')" "0"
for t in "<script" foreignobject "<image" "<a " "<use" "<animate" "<set" onload onclick onmouseover href xlink o:thing "foo=" alert ina; do
  assert_not_contains "dropped: $t" "$lc" "$t"
done
assert_contains "a sibling rect is kept" "$v" '<rect id="kb_a_1_keep"></rect>'

echo "-- url( is filtered, local references are rewritten (A6)"
v="$(sv "$W<rect id=\"p\" fill=\"url(http://x/a)\"/><rect id=\"q\" fill=\"URL(//x)\"/>$E")"
assert_not_contains "remote url( is dropped" "${v,,}" "url("
assert_contains "the rects stay" "$v" '<rect id="kb_a_1_p"></rect><rect id="kb_a_1_q"></rect>'
v="$(sv "$W<line marker-end=\"url(#m)\"/><rect fill=\"url('#g')\"/><rect fill=\"url(&quot;#h&quot;)\"/>$E")"
assert_contains "url(#m) is rewritten" "$v" 'marker-end="url(#kb_a_1_m)"'
assert_contains "url('#g') is rewritten" "$v" 'fill="url(#kb_a_1_g)"'
assert_contains "url(\"#h\") is rewritten" "$v" 'fill="url(#kb_a_1_h)"'
v="$(sv "$W<rect fill=\"url(#a) url(http://x)\"/><rect fill=\"url(#a/b)\"/>$E")"
assert_not_contains "one good and one bad url( drops the attribute" "$v" "fill="
v="$(sv "$W<rect style=\"fill: url(http://x); stroke: red\"/>$E")"
assert_contains "style attribute: the other declaration stays" "$v" 'style="stroke: red"'
assert_not_contains "style attribute: url( is gone" "$v" "url("
v="$(sv "$W<rect style=\"fill: url(data:image/svg+xml;base64,AA); stroke: red\"/>$E")"
eq "a ; inside url( does not leak a declaration" "$(printf '%s' "$v" | grep -o 'style="[^"]*"')" 'style="stroke: red"'
v="$(sv "$W<style>.t {fill: url(http://x); stroke: red}</style>$E")"
assert_contains "style rule: the other declaration stays" "$v" "stroke: red"
assert_not_contains "style rule: url( is gone" "$v" "url("
v="$(sv "$W<style>.t {fill: url(#g); stroke: red}</style><rect fill=\"u${BS}72l(x)\"/><rect style=\"fill: u${BS}72l(x); stroke: blue\"/>$E")"
assert_contains "url(#g) in CSS is rewritten" "$v" "fill: url(#kb_a_1_g)"
assert_not_contains "an escaped url is dropped (attribute)" "$v" "72l"
assert_contains "an escaped url is dropped, the sibling stays" "$v" 'style="stroke: blue"'
v="$(sv "$W<style>.t {fill: u${BS}72l(x); stroke: red}</style>$E")"
assert_not_contains "an escaped url is dropped (CSS)" "$v" "72l"
assert_contains "an escaped url is dropped (CSS), the sibling stays" "$v" "stroke: red"
v="$(sv "$W<style>.t {fill: image-set(\"x\" 1x); stroke: red}</style>$E")"
assert_not_contains "image-set is dropped" "$v" "image-set"
for f in 'image("x")' 'src("http://x/a")' 'cross-fade(a, b)' 'element(#a)' 'expression(1)' '-moz-binding: x' '@import x' 'javascript:x'; do
  v="$(sv "$W<style>.a {fill: $f; stroke: red}</style>$E")"
  assert_not_contains "dropped in CSS: $f" "$v" "${f%%(*}"
  assert_contains "dropped in CSS, sibling stays: $f" "$v" "stroke: red"
done
v="$(sv "$W<style>.a {fill: IMAGE-SET(\"http://x\" 1x); stroke: red} .b {fill: JavaScript:x; stroke: blue}</style>$E")"
assert_not_contains "upper-case IMAGE-SET( is dropped" "$v" "IMAGE-SET"
assert_not_contains "upper-case JavaScript: is dropped" "$v" "JavaScript"
assert_contains "upper-case image-set: the sibling stays" "$v" "#kb_a_1 .a {stroke: red}"
assert_contains "upper-case javascript: the sibling stays" "$v" "#kb_a_1 .b {stroke: blue}"
v="$(sv "$W<rect fill=\"URL(#g)\"/>$E")"
assert_contains "an upper-case URL(#g) is rewritten" "$v" 'fill="url(#kb_a_1_g)"'

echo "-- ids are prefixed per figure and per article (A7)"
eq "an id is prefixed" "$(sv "$W<g id=\"g\"/>$E" | grep -o '<g id="[^"]*"')" '<g id="kb_a_1_g"'
printf '%s' "$W<g id=\"g\"/>$E" >"$D/d.svg"
art a '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\n![](d.svg)\n\n![](d.svg)\n'
v="$(g a html)"
assert_contains "first figure's id" "$v" '<g id="kb_a_1_g">'
assert_contains "second figure's id" "$v" '<g id="kb_a_2_g">'
eq "an id with a dot is dropped" "$(sv "$W<g id=\"a.b\"/>$E" | grep -c 'a\.b')" "0"
assert_contains "the element with a bad id stays" "$(sv "$W<g id=\"a.b\"/>$E")" "<g></g>"
art 'a b' '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\n![](d.svg)\n'
art 'a.b' '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\n![](d.svg)\n'
art my-note '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\n![](d.svg)\n'
i1="$(g 'a b' html | grep -o '<figure id="[^"]*"')"; i2="$(g 'a.b' html | grep -o '<figure id="[^"]*"')"
eq "a b: figure id" "$i1" '<figure id="kbx_612062_1"'
eq "a.b: figure id" "$i2" '<figure id="kbx_612e62_1"'
eq "a b and a.b differ" "$([ "$i1" != "$i2" ] && echo yes)" yes
assert_contains "ids inside are prefixed with it" "$(g 'a b' html)" '<g id="kbx_612062_1_g">'
K8="$TMP/k8"; mkdir "$K8"; printf '%s' "$W<g id=\"g\"/>$E" >"$K8/d.svg"
printf '%b' '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\n![](d.svg)\n' >"$K8/"$'a\xff.md'
eq "a file name that is not UTF-8 gets a kbx_ id" "$(python3 -I -B -c "
import importlib.util
s=importlib.util.spec_from_file_location('kb','$KB'); m=importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.load_articles('$K8')[0].html)" | grep -o '<figure id="[^"]*"')" '<figure id="kbx_61ff_1"'
art a_1 '---\ntitle: T\ndate: 2026-11-29\nquestion: Q\n---\n![](d.svg)\n'
eq "a slug with an underscore gets a kbx_ id" "$(g a_1 html | grep -o '<figure id="[^"]*"')" '<figure id="kbx_615f31_1"'
eq "a slug with hyphens keeps its name" "$(g my-note html | grep -o '<figure id="[^"]*"')" '<figure id="kb_my-note_1"'

echo "-- style is scoped (A8)"
v="$(sv "$W<style>.t, rect > text {fill: red}</style>$E")"
assert_contains "selector list is prefixed" "$v" "#kb_a_1 .t, #kb_a_1 rect &gt; text {fill: red}"
v="$(sv "$W<style>#g {fill: red}</style>$E")"
assert_contains "#id is rewritten" "$v" "#kb_a_1 #kb_a_1_g {fill: red}"
v="$(sv "$W<style>@import url(x); @media (x) { .in {fill: red} } @font-face {font-family: ff; src: url(y)} .after {fill: blue}</style>$E")"
assert_not_contains "@-rules: no @" "$v" "@"
assert_not_contains "@media block: no .in" "$v" ".in"
assert_not_contains "@font-face: no font-family" "$v" "font-family"
assert_contains "the rule after them is kept and prefixed" "$v" "#kb_a_1 .after {fill: blue}"
v="$(sv "$W<style>/* } body { */ .ok {fill: red}</style>$E")"
assert_not_contains "a comment does not make a rule" "$v" "body"
assert_contains "the rule after a comment is kept" "$v" "#kb_a_1 .ok {fill: red}"
v="$(sv "$W<style>.a {fill: red</style><rect/>$E")"
assert_not_contains "unbalanced braces: no style text" "$v" "fill"
assert_not_contains "unbalanced braces: no style element" "$v" "<style"
v="$(sv "$W<style>.a {fill: red} .b {fill: blue</style>$E")"
assert_not_contains "a rule then an unclosed one drops the whole style" "$v" "fill"
v="$(sv "$W<style>.a {fill: red}} .b {fill: blue}</style>$E")"
assert_not_contains "a stray } drops the style" "$v" "fill"
v="$(sv "$W<style>.a {fill: red; .b {fill: blue}}</style>$E")"
assert_not_contains "nested rules are dropped" "$v" "fill"
v="$(sv "$W<style>.a:is(b, c) {fill: red} [x=\"1,2\"], .d {stroke: blue}</style>$E")"
assert_contains "commas in parens are not split" "$v" "#kb_a_1 .a:is(b, c) {fill: red}"
assert_contains "commas in quotes are not split" "$v" "#kb_a_1 [x=\"1,2\"], #kb_a_1 .d {stroke: blue}"
v="$(sv "$W<style>.a${BS}62 {fill: red} .c {fill: blue}</style>$E")"
assert_not_contains "a selector with a backslash is dropped" "$v" ".a"
assert_contains "the next rule is kept" "$v" "#kb_a_1 .c {fill: blue}"

v="$(sv "$W<style>.a {content: \"}\"} .b {fill: blue}</style>$E")"
assert_contains "braces inside quotes: the next rule is kept" "$v" "#kb_a_1 .b {fill: blue}"
v="$(sv "$W<style>.a {fill: red} /* .b {fill: blue}</style>$E")"
assert_contains "an unterminated comment: the rule before stays" "$v" "#kb_a_1 .a {fill: red}"
assert_not_contains "an unterminated comment is cut" "$v" ".b"
v="$(sv "$W<rect style=\"/* a: b */ fill: red\"/>$E")"
assert_contains "a comment in a style attribute is removed" "$v" 'style="fill: red"'
v="$(sv "$W<style>.a {fill: red} \"x</style>$E")"
assert_not_contains "an unclosed quote after a rule drops the style" "$v" "<style"
v="$(sv "$W<style>~ * {display:none} + p{color:red} &gt; g{fill:red} .ok{fill:blue}</style>$E")"
assert_not_contains "a selector starting with ~ is dropped" "$v" "~"
assert_not_contains "a selector starting with + is dropped" "$v" "+ p"
assert_contains "the rule that stays is prefixed" "$v" "#kb_a_1 .ok"
v="$(sv "$W<style>.a, ~ * {fill: red}</style>$E")"
assert_contains "in a list only the combinator selector is dropped" "$v" "#kb_a_1 .a {fill: red}"
v="$(sv "$W<style>&gt; g {fill: red} .ok {fill: blue}</style>$E")"
assert_not_contains "a rule whose selector starts with > is dropped" "$v" "&gt;"
assert_contains "the rule after the > one is kept" "$v" "#kb_a_1 .ok {fill: blue}"
v="$(sv "$W<style>@import 'x'; .a {fill: red}</style>$E")"
assert_contains "a rule after an @import statement is kept and prefixed" "$v" "#kb_a_1 .a {fill: red}"
v="$(sv "$W<style>.a {content: \"${BS}\"}\"} .b {fill: blue}</style>$E")"
assert_contains "an escaped quote inside a string: the next rule is kept" "$v" "#kb_a_1 .b {fill: blue}"
NL=$'\n'
v="$(sv "$W<style>x[t=\"$NL]{}${NL}body{background:red}${NL}x[t=\"]{fill:red}</style>$E")"
assert_not_contains "a string ended by a newline hides no rule: no body" "$v" "body"
assert_not_contains "a string ended by a newline: no rule text leaks" "$v" "background"
v="$(sv "$W<style>.ok {fill: blue} x[t=\"$NL]{}${NL}body{background:red}${NL}x[t=\"]{fill:red}</style>$E")"
assert_not_contains "a rule hidden after a newline in a string is not output" "$v" "body"
assert_not_contains "a newline in a string drops the whole style" "$v" ".ok"
v="$(sv "$W<style>x[t=\"}\"] {fill: red} .ok {fill: blue}</style>$E")"
assert_not_contains "a selector with a brace is dropped" "$v" "x[t"
assert_contains "the rule after the brace selector is kept" "$v" "#kb_a_1 .ok {fill: blue}"
v="$(sv "$W<style>.a {fill: red}${NL}.b {stroke: blue}</style>$E")"
assert_contains "a newline between rules is fine (first)" "$v" "#kb_a_1 .a {fill: red}"
assert_contains "a newline between rules is fine (second)" "$v" "#kb_a_1 .b {stroke: blue}"

echo "-- the output is well-formed and escaped (A9)"
printf '%s' "$W<rect/>$E" >"$D/d.svg"
v="$(python3 -I -B "$TMP/drv.py" "$KB" svg "$D/d.svg" kb_a_1)"
assert_contains "starts with <svg and the default xmlns" "$v" '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect></rect></svg>'
eq "starts with <svg" "${v:0:4}" "<svg"
v="$(sv '<s:svg xmlns:s="http://www.w3.org/2000/svg"><s:rect/></s:svg>')"
assert_not_contains "no ns0: or prefix" "$v" "s:"
assert_contains "a prefixed svg is accepted" "$v" '<svg xmlns="http://www.w3.org/2000/svg"><rect></rect></svg>'
v="$(sv '<svg viewBox="0 0 1 1"><rect/></svg>')"
assert_contains "an svg without xmlns is accepted" "$v" '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"><rect></rect></svg>'
assert_not_contains "no ns0:" "$v" "ns0:"
v="$(sv "$W<text>a &lt; b &amp; c</text>$E")"
assert_contains "text stays escaped" "$v" "<text>a &lt; b &amp; c</text>"
v="$(sv "$W<text aria-label=\"say &quot;hi&quot; &lt;b&gt;\">x</text>$E")"
assert_contains "a quote in an attribute is escaped" "$v" 'aria-label="say &quot;hi&quot; &lt;b&gt;"'
v="$(sv "$W<style><![CDATA[.a::after {content: \"</style><script>x</script>\"}]]></style>$E")"
eq "no raw </style> before the real one" "$(printf '%s' "$v" | grep -o '</style>' | wc -l)" "1"
assert_not_contains "no raw <script from a style" "$v" "<script"
assert_contains "the style text is escaped" "$v" "&lt;/style&gt;&lt;script&gt;"
v="$(sv "$W<text>a</text>tail<g>b</g>x &lt;i&gt;$E")"
assert_contains "tail text is escaped" "$v" "</g>x &lt;i&gt;</svg>"

echo "-- find_kb_dir and article_id (request 33, part 3)"
cat >"$TMP/drv3.py" <<'PYEND'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("kb", sys.argv[1])
kb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(kb)
if sys.argv[2] == "dir":
    print(kb.find_kb_dir(sys.argv[3] or None))
else:
    print(kb.article_id(sys.argv[3]))
PYEND
fd() { python3 -I -B "$TMP/drv3.py" "$KB" dir "$1"; }
eq "A1: the option beats the env" "$(CLAUDERAPTOR_KB_DIR=/env/kb fd /opt/kb)" "/opt/kb"
eq "A1: the env, with no option" "$(CLAUDERAPTOR_KB_DIR=/env/kb fd "")" "/env/kb"
eq "A7: the env beats CLAUDERAPTOR_DIR" "$(CLAUDERAPTOR_KB_DIR=/env/kb CLAUDERAPTOR_DIR=/cd HOME=/h fd "")" "/env/kb"
eq "A7: CLAUDERAPTOR_DIR/kb, with no option and no KB env" "$(env -u CLAUDERAPTOR_KB_DIR CLAUDERAPTOR_DIR=/cd HOME=/h python3 -I -B "$TMP/drv3.py" "$KB" dir "")" "/cd/kb"
eq "A7: ~/code/clauderaptor/kb with no variables" "$(env -u CLAUDERAPTOR_KB_DIR -u CLAUDERAPTOR_DIR HOME=/h python3 -I -B "$TMP/drv3.py" "$KB" dir "")" "/h/code/clauderaptor/kb"
eq "A7: an empty CLAUDERAPTOR_DIR counts as unset" "$(env -u CLAUDERAPTOR_KB_DIR CLAUDERAPTOR_DIR= HOME=/h python3 -I -B "$TMP/drv3.py" "$KB" dir "")" "/h/code/clauderaptor/kb"
eq "A7: the option beats everything" "$(CLAUDERAPTOR_KB_DIR=/env/kb CLAUDERAPTOR_DIR=/cd fd /opt/kb)" "/opt/kb"
eq "A7: no git lookup: a copy outside any repo gives the same path" "$(mkdir -p "$TMP/nogit"; cp "$KB" "$TMP/nogit/kb.py"; env -u CLAUDERAPTOR_KB_DIR -u CLAUDERAPTOR_DIR HOME=/h GIT_CEILING_DIRECTORIES="$TMP" PATH="$TMP/nopath" "$(command -v python3)" -I -B "$TMP/drv3.py" "$TMP/nogit/kb.py" dir "")" "/h/code/clauderaptor/kb"
eq "A1: it does not check that the folder exists" "$(fd "$TMP/does/not/exist")" "$TMP/does/not/exist"
ai() { python3 -I -B "$TMP/drv3.py" "$KB" id "$1"; }
eq "A2: a plain slug" "$(ai newer)" "kb-a-newer"
eq "A2: letters, digits and hyphens" "$(ai A-b-9)" "kb-a-A-b-9"
eq "A2: another slug: kb-ax- and the hex of its UTF-8 (the slug is the escaped field)" "$(ai 'a&amp;b')" "kb-ax-$(printf '%s' 'a&b' | od -An -tx1 | tr -d ' \n')"
eq "A2: non-ASCII" "$(ai 'café')" "kb-ax-636166c3a9"
eq "A2: a space is not plain" "$(ai 'a b')" "kb-ax-612062"

echo "-- the docstring (A10)"
doc="$(python3 -I -B -c "import importlib.util as u; s=u.spec_from_file_location('kb','$KB'); m=u.module_from_spec(s); s.loader.exec_module(m); print(m.__doc__)")"
for t in find_kb_dir article_id kb-ax- inline_svg kb-figure "image <name> not found" "image <name> is not a valid SVG"; do assert_contains "docstring names $t" "$doc" "$t"; done

echo "-- repo rules (A11)"
assert "no real article names in tests or apps" test -z "$(grep -rIil "lang""graph" "$ROOT/tests" "$ROOT/apps")"

echo "-- find_kb_dir: an empty env falls back to CLAUDERAPTOR_DIR/kb"
eq "an empty CLAUDERAPTOR_KB_DIR: CLAUDERAPTOR_DIR/kb" "$(CLAUDERAPTOR_KB_DIR="" CLAUDERAPTOR_DIR=/cd python3 -I -B "$TMP/drv.py" "$KB" finddir)" "/cd/kb"
eq "a set CLAUDERAPTOR_KB_DIR wins" "$(CLAUDERAPTOR_KB_DIR=/some/dir python3 -I -B "$TMP/drv.py" "$KB" finddir)" "/some/dir"

finish
