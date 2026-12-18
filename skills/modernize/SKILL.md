---
name: modernize
description: Use when asked to rebase an old PR, bring one up to date, or "modernize" it.
metadata:
  upstream: t3dotgg/tstack
---

# Modernize

Modernize the idea, not just the branch. A clean rebase does not prove the PR
still belongs.

## Guardrails

- Use a disposable worktree if the active checkout is dirty or in use.
- Modernizing authorizes rebasing and updating the PR branch with
  `--force-with-lease` against the pre-rebase head SHA only. Never merge,
  close, retarget, or post unasked PR comments (`leaving-pr-comments` if
  asked).

## Check intent and drift

Fetch latest base and PR head, record the pre-rebase head SHA, and read the
PR's goal, reviews, and full diff. Inspect commits and merged/open PRs on the
base branch since divergence for conceptual conflicts:

- Was the problem already solved or replaced?
- Did APIs, types, schemas, or ownership boundaries change?
- Was the touched code deleted, moved, or intentionally simplified?
- Would landing this restore old behavior or create two ways to do the same
  thing?

## Choose a disposition before pushing

Use one of these recommendations:

- **MODERNIZE**: the goal is still useful and the implementation remains the
  right shape. Rebase, resolve conflicts, test, and update the branch.
- **REWORK**: the goal is still useful, but a mechanical rebase would preserve
  the wrong implementation. Explain the smallest credible rewrite and stop
  before pushing unless the user also asked for that rework.
- **CLOSE**: the PR is superseded, obsolete, directionally wrong, or no longer
  worth its cost. Cite concrete evidence and stop. Do not spend time rebasing an
  obsolete branch, and do not close it without explicit permission.

Be willing to recommend `CLOSE`. Age alone is not evidence, and sunk effort is
not a reason to keep a PR alive.

## Rebase without losing intent

For a `MODERNIZE` disposition:

1. Create a safe local branch or disposable worktree at the recorded PR head.
2. Rebase its commits onto the freshly fetched base branch.
3. Resolve each conflict according to the PR's current intent and the base
   branch's newer invariants. If a conflict reveals a product or architecture
   disagreement, stop and reconsider the disposition instead of guessing.
4. Compare the pre-rebase and post-rebase commit series with `git range-diff`
   and inspect the final diff. Confirm that no intentional behavior disappeared
   and no already-landed behavior was reintroduced.
5. Run the repository's focused checks for the touched area. Distinguish real
   failures from pre-existing or infrastructure failures.
6. Push with `--force-with-lease` tied to the previously observed remote head.
   If the lease fails, fetch and reassess rather than overwriting new work.

For a stack, three more checks:

- Before step 1, run `git worktree list` and `git status -sb` in each layer's
  worktree. A layer with commits ahead of its remote, or whose remote head
  moved in the last 4 hours, is live. Leave it out of the rebase and say who
  has to rebase it.
- Rebase from temporary branches. `git rebase --update-refs` also moves every
  local branch in the range that no worktree has checked out, and leaves the
  checked-out ones behind.
- Before step 6, fetch every head again and compare it with the SHA the rebase
  started from. The lease is the backstop for this check.

Do not merge the PR.

## Report

Lead with `MODERNIZE`, `REWORK`, or `CLOSE` and the reason. Include clickable
PR link, meaningful base-branch changes or conceptual conflicts, rebase/push
and check results, and the remaining decision or unverified gaps.
