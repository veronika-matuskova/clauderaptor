# Knowledge base

The user's knowledge base (KB) is `~/code/clauderaptor/kb/`: Markdown articles with answers and research from earlier
sessions, for every repo. It is private: nothing from it goes into a public repo.

- **Before you search the web or start research to answer a user's question:** search the KB first, with two or three
  of the question's key words (`grep -ril -e <word> -e <word> ~/code/clauderaptor/kb/`).
  - An article answers it: answer from the article, and name its file and date. Research only what it leaves open or
    what has probably changed since that date.
  - No article answers it: research as usual.
- **When the user asks for a KB page or KB article:** write `~/code/clauderaptor/kb/<slug>.md`, whatever repo you are in,
  not a claude.ai doc or artifact. It starts with this header, then `## Short answer`:

      ---
      title: "<title>"
      date: <YYYY-MM-DD, today>
      question: <the question it answers>
      tags: [<tag>, <tag>]
      ---

  If an article on the topic exists, update it instead of adding a second one. A diagram is an SVG file next to the
  article, included with `![<alt>](<name>.svg)`, with colours as `var(--text-primary, #0b0b0b)`.
