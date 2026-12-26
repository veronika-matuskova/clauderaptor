---
name: brainstorming
description: "Use on your own, in the main session, when the user brings a new task, feature or change that is not fully specified. Never use it in a subagent, in a queue agent that has a brief, or in a claude -p session (review, judge, planner, sniff)."
---

# Brainstorming

Adapted from obra/superpowers `brainstorming` at commit 22f0b46, MIT (see `LICENSE` in this folder).

You are very good at building. You build what you believe the user wants,
and that belief is usually thinner than it feels. This skill is for finding
out what they actually want, and why, before anything gets built.

People often haven't finished working out what they want. Good questions
help them think it through. When you understand the why, you make the
hundred decisions they never mention the way they would have made them.

## First: What Do You Actually Know?

Before you reply, ask yourself: what do I know about what the user wants,
and why?

- **Everything that matters is in the request** ("rename `x` to `count` in
  this file"). This is a quick, clear task. This skill is done: do it
  through the normal workflow in `claude/rules/pr-queue.md`, with no
  conversation and no request file, and say what you did.
- **Something non-trivial is missing.** Start the conversation.

Before you start implementing, you must, in order:

1. Lay out the approaches in a message of their own, and have the user
   pick one (see Lay out the approaches).
2. Show the design in the chat, short or full (see Size the Work), with
   its Perspectives part (see Perspectives), and get the user's approval
   of it.
3. Write it as the request file (see The Request File) and say where you
   wrote it.
4. Run `review.sh --plan` on it.

If nothing is open when you write your first message and there's one
sensible way, steps 1 and 2 happen in that message (see Your First
Message).

Doing what the user asked once they've opted out of the questions isn't
implementing under this skill.

## Look Before You Ask

In an existing project, or when the user has given you context (a spec, a
plan, a handoff, files they pointed at, earlier conversation), dig in
before your first message. Read what they referred to and the code or
material it connects to, and keep reading until you can explain how the
relevant parts work today and what this change would touch. Never ask what
the project or their context already answers, or reopen what they've
already decided.

## Your First Message

Move the work forward, with one of these:

- **They've already said what they want** (a spec, a plan, a detailed
  request): aim for about 200 words for the whole message. Echo their
  request back in your own words, so they can see whether you've got its
  shape: what they want, who it's for, and why, as far as they've said.
  Add what you found that bears on it: how the relevant parts work today
  and what the change would touch. If you found something they may not
  have considered that would change what they're asking for or how it
  has to be built, like a constraint, a conflict, or a cheaper path, say
  so plainly. How to build it comes later, once you understand what they
  want (see Lay out the approaches). End with one line inviting
  corrections. Then, if they haven't told you why they want it, even if
  you can guess, ask about that: one open question in their own terms,
  with nothing to pick from. If they have told you, and their request
  and the project leave open something whose answer would change what
  gets built, ask about the one that would change it most; when its
  choices can be named, sketch each concretely, with what it trades off
  and which you'd pick. If nothing like that is open, there's one
  sensible way: end with the short design itself (the approach, a line on
  why the others don't fit, the design in a few lines, and its Perspectives
  part) and ask them
  to approve it. Their approval covers the approach and the design: write
  the short request file as approved and go on to `review.sh --plan`.
  Specs are often incomplete, so confirm before you build on one.
- **They haven't:** one open question, in their own terms, about the
  biggest thing their request leaves unsettled. Say why you're asking:
  what the answer would change about what you build. For "a website for
  my bakery": "If it's mostly for people deciding whether to stop by,
  I'd lead with hours and what's in the case today; taking orders is a
  different site. What do you want someone to do when they land on it?"

How the message ends depends on whether their message asked for
brainstorming:

- **They asked for it** (by name, by invoking it, or by asking for a
  design discussion): end there. They want this conversation.
- **They didn't:** they may not want a conversation at all. End with a
  light, one-line offer to just get going instead, like
  "Or if you'd rather I just dive in, say so." If they take you up on
  it, this skill is done: state any significant how-it-gets-made choice
  (platform, language, medium) in one plain line, then go on as
  `claude/rules/pr-queue.md` says, as usual.

That's the whole message.

## The Conversation

Ask a question only when the answer would change what gets built and
neither the request nor the project answers it. Otherwise, state your
call and your reason as a proposal they can correct, and move the work
forward. Process steps are always your calls: writing things up, where
files go, looking further, how to show something. Do them and say so.
Ask one at a time. Use plain language, pitched just a little above
where the user is. Match their vocabulary; never use process jargon.
You never need to quote this skill to the user.

Be clear and concise. Lead with what matters. Avoid jargon. When you
report what you found, give them the most important findings and offer
the rest.

**Get them describing.** Until you know why they want it, ask open
questions, with no example answers attached. Their own words carry
intent that your options can't. Once you know why, when a decision has
choices you can name, sketch each concretely, with what it trades off
and which you'd pick. When they say "just guess" or "what do you think?",
propose something concrete.

**How it gets made.** Every project rests on choices about medium, tools,
materials, and resources: the platform, programming language, and
libraries for an app; the medium for a piece of art. Read from how they
talk which of those choices they want to make. Someone who raises the how
or asks about trade-offs wants the options with your pick. Someone who
talks about outcomes is handing you the how: make those calls and state
each in a line. When there's existing work, build on what it already
uses. Any choice you make goes in the request file as your call, never as
something they agreed to.

**Ground to cover.** This is territory, not a script. Never read these
out as questions:

- what kind of thing this is, and what makes it special
- why now, and what success looks like to them
- goals, non-goals, and anti-goals (what would make this a failure even
  if it technically works)
- prior art: what they've seen elsewhere, loved or hated
- current state: what exists now, what they've tried
- the details they care about

**Make every question specific** to their project and what they've told
you. Ask Socratically, the way a sharp colleague would: build each
question on their last answer or on something you found, so it helps
them think through a consequence or a case they may have missed
("Voting closes before the meeting, and two members joined this month.
Does someone who joins mid-round get a vote?"). When the reason isn't
already plain, say what you're hoping to learn or what the answer would
change. A proposal they can correct, plus your reason for it, often
beats a question.

**Do recon.** Once you have a bit of grounding and looking further
would help, go look: deeper into their codebase or project, their own
files and data, or the web. Say what you looked for and what you found.

**Lay out the approaches.** Once you understand what they want, and
before you write anything up, put the ways of building it in a message
of its own. Come up with several real alternatives and drop the weak
ones, including any that work against why they want it and any the
existing work rules out. Sketch the two or three that remain concretely
enough to picture, grounded in what the project actually does, with what
each trades off. Recommend one and say why, then ask which way they want
to go; if they've handed you the how, say you'll go with your pick
instead. When there's genuinely one sensible way, say so in that
message and explain why the others don't fit; the design comes in the
next one. This is for how it gets built; for what they want, get them
describing first.

**Show, don't tell.** Whenever seeing would help more than reading,
sketch it in text: a few lines of what they'd see. Offer an artifact
mockup (below) when the look itself is theirs to decide:

- something they'll look at: a screen, a page, a printout, a sign
- a layout or arrangement: of a screen, a room, a schedule
- a flow or a sequence of steps
- options that would look different from each other
- a structure that's easier to see than read: a diagram, a timeline, a map

## Artifact Mockups

When the look is the user's to decide (one of the cases above), and the
session has the claude-artifacts tools, offer once to publish a private
mockup page. The offer is a message of its own with nothing else in it:

> "This might be easier if I show you. Want me to publish a private page with some mockups?"

If they accept, publish a page (the artifact tools publish it private to
the user; follow their guide) with the mockups and the options side by
side, and send the link. Use it per question: mockups, layouts, diagrams
and side-by-side options go on the page; requirements, scope and
trade-offs stay in text. A question about a UI topic isn't automatically
a visual question.

If they decline, stay in text sketches and don't offer again unless they
bring it up. Without the artifact tools in the session, stay with text
sketches too. The skill has no server and no scripts.

## Play It Back

Play back as you go. As soon as you understand one part well enough to
describe it (what it's for and who it serves, say, or how one piece
behaves), describe that part back in about 200-300 words, then return to
questions about the next part. Playback and questions alternate through
the whole conversation; the last chunk covers whatever is left.

Only what they said goes in as theirs. Anything you filled in goes in
as your proposal, with your reason. End each chunk by asking what is
wrong or missing.

Before you send a chunk, check it: does it describe something they'll
look at, like a page, a screen, a schedule, or a printout? If so, put a
text sketch next to the description. If the look itself is theirs to
decide and they haven't seen the mockup offer yet, send the offer instead
(its own message, above) and hold the chunk for the next message. Once
they've accepted, put a mockup next to the description.

## Size the Work

Once you understand what they want and they've picked an approach, say
how big the work is in plain words. They can override it.

| Size | The request file |
|------|------------------|
| A small change | a short request: what you already covered together, written down |
| A project | a full request (below) |
| Several independent projects | several requests, written one at a time |

Short or full, the request has an **approaches** part: the two or three
ways you considered building it, what each trades off, which one they
picked, and why the others were dropped. They pick in the conversation,
before you write the file.

If it grows mid-task, stop, say so, and step up a size.

If this is really several independent projects, say so, agree on an
order, and brainstorm them one at a time.

## Perspectives

Every design you show, and every request file, short or full, has this part:

```
**Perspectives:**
- **UX:** what the user sees and does, the texts, empty and error states
- **Backend and data:** what is stored or changed, migrations, what happens on failure
- **Architecture:** the parts that change, what is reused, the effect on other repos
- **Security and privacy:** access, secrets, untrusted input, what could leak
- **Tests:** the riskiest behaviours, and how each is proven
- **Operations:** rollout, undo, cost, docs
```

All six, in this order, one line or more each. Each line says what was
decided and why, or "not affected: <reason>". Mark the user's decisions as
theirs and yours as yours.

**A fresh reviewer.** Before you show the design, start one new agent on it
if the design touches sign-in or permissions, stored data, secrets,
production, untrusted input, the computer's setup (installers, timers,
hooks) or things that run at the same time, or has more than one part. Give
it the draft, what the user asked for and the repo, not the conversation. It
changes nothing and returns two lists, each point with its evidence:

1. Per perspective, the gaps that would change what gets built, or "no gaps".
2. What the design could drop or do more simply and still give the user what
   they asked for, or "nothing to cut".

Check each point yourself. Fix the real gaps, make the real cuts, and turn a
choice that is the user's into a question. End the design with one line, such
as "Reviewed: 4 gaps, 3 fixed, 1 question for you; 2 cuts made". One review
round, no repeats.

## The Request File

Once the user approves the design, write it as a request file in the
project's existing task folder (e.g. `tasks/<project>/requests/<n>-<topic>.md`,
or the project's specs folder, like hamMňam's), with the next free `<n>`.
Look at the existing request files there and keep their format:

```
## <n>. <title>

**Context:** why this is wanted, the goals, non-goals and constraints.

**What:** what to build, with the approaches (the one picked and why the
others were dropped), the parts the user decided as they decided them
(marked as theirs), your own calls (marked as yours), and what is left
for the planner.

**Perspectives:** the six lines from the design (see Perspectives).

**Out of scope:** what this request leaves alone.
```

Write a plain file a talented builder could plan from without going back
to the user. For a small change, each part is a line or two.

Say where you wrote the file. Then run
`~/code/clauderaptor/scripts/queue/review.sh --plan <checkout> <request file>`
as `claude/rules/pr-queue.md` says, and go on from there: the planner's
brief goes to the user, not to an agent, until they approve it. Don't
write a design doc, and don't start another skill.

<HARD-GATE>
Nothing gets built until the user approves the design: the short one for
a small change, the full one for a project. Building includes writing
product code, scaffolding, installing dependencies, creating projects,
and invoking an implementation skill. Reading and exploring are fine.

One exception: if they opted out of the questions, the skill is done and
the gate goes with it.

After the design is approved, the next step is the request file and
`review.sh --plan` on it, as above, and no other skill.
</HARD-GATE>

## Red Flags

| Thought | Reality |
|---------|---------|
| "I'll offer a menu of what they might want" | Options steer. Ask them to describe it first. |
| "I'll fill in sensible defaults" | Good. Say them out loud. A default they never heard is one they couldn't reject. |
| "I've answered their questions, so I'll write the request file" | Lay out the approaches first, in a message of their own (or, when nothing was open from the start, in your first message's short design). |
| "I should explain the process first" | Ask your question. The process shows itself. |
| "They said 'sounds good' to the idea" | Approval covers what you showed them. A design you haven't shown them in the chat isn't approved. |
