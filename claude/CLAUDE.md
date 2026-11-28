# Global instructions (applies to every repo)

Rule files in `rules/` are loaded automatically; add global notes that are not rules here.

- Docker is Docker Engine inside WSL (set up by clauderaptor's `scripts/setup/setup-docker.sh`), not Docker Desktop. The daemon is socket-activated: just run `docker` / `docker compose` and the first call starts it, without sudo. If `docker info` still fails, show the user the error instead of skipping work that needs Docker.

## Reviews (code review, test review, judging)

- Write findings to a file (e.g. `review-findings.md`) as soon as each one is confirmed. Do not wait for all test runs to finish. Keep the file out of the checkout under review, e.g. in the session's scratchpad. A queue review (`review.sh`) skips this: its answer is already saved to a file, and any file it writes in its worktree makes the review fail.
- Before re-running any test suite that takes more than a few minutes, print the findings confirmed so far as plain text.
- When the user asks for plain-text output, the final message must contain the full findings list.

## Approach

- When fixing an operational problem, first ask whether the resource is used at all. Prefer the cheapest fix, such as deleting an unused resource, over maintaining it.
- On cost and process questions, put real cost reduction ahead of precise measurement or attribution, unless the user asks for metrics.
