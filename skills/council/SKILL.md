---
name: council
description: Use when the user says "council".
metadata:
  upstream: t3dotgg/tstack
---

# Council

Before an audit, address outstanding PR comments, fix known issues, and run
relevant checks. Give council the updated implementation; do not defer known
fixes until reviews return. If the user wants to discard the implementation
and explore new ideas, skip fixes to code being replaced.

Bring in three delegates to help with the user's request, usually for review
or feedback. Use one strong model from each of three different providers. If
the user's instructions name council members, use
those. Otherwise pick three from these recommendations, each from a
different provider, at the listed reasoning effort:

| Model | Effort |
| --- | --- |
| Claude Opus 5.5 | high |
| Claude Fable 5.2 | medium |
| GPT Astra 6.3 | high |
| Gemini 4 Neon | xhigh |

If GPT Astra 6.3 is unavailable, seat GPT Sol 6.2 instead, at the same
effort. Opus and Fable are both Anthropic, so seat at most one of them.

In T3 Code, use `orchestrator_capabilities` to resolve the models, then
`delegate_task` to start one delegate per model in parallel. Elsewhere, use
the harness's subagent tools.

A seat's model can often be reached through more than one harness, such as
Gemini 4 Neon through Antigravity or Cursor. When a delegate fails on quota,
credits or a rate limit, start the same model at the same effort through
another harness that `orchestrator_capabilities` lists, and name the harness
each seat ran on in the report. Changing the harness is not substituting.

If you cannot reach three providers, or a named member is unavailable on
every harness, report it instead of substituting, except for the GPT seat's
Astra-to-Sol fallback.

Give each delegate the request and relevant context. For review or feedback,
keep their work read-only. Collect their responses and summarize the useful
findings, disagreements, and recommended next steps.

For a code review or `council N`, ask each delegate for a score out of 10.
Tell them to flag low-value or redundant tests, and not to deduct points for
missing permanent tests on narrow fixes, UI polish, or rare edges when the
author shows proof.

## Running rounds

- Check each delegate's findings against the code as results arrive, but do
  not edit files until every delegate finishes the round. If the user's
  instructions mark a delegate as non-blocking, do not wait for it; treat a
  late result as feedback and do not record its score.
- Count each full review pass as one round. Fix real bugs and run a fresh
  round until every delegate reaches `N/10`, or is satisfied when no `N` was
  given.
- Stop after three rounds, with or without `N`, unless the user named another
  limit or said to keep going. At the limit, report each delegate's score and
  the findings still open, and ask whether to run more. Stop earlier when a
  round returns only nits.
- Fight scope creep. Never add tests or helpers just to clear nits or raise a
  score. If review changes start to grow the PR meaningfully, stop and check
  with the user.

## Reporting

Report all results in the thread. If a PR is open, edit its description
rather than posting a comment, and put this section before the model and
harness line at the end:

```markdown
## Council review

Rounds: 2

| Delegate | Round 1 | Round 2 |
| --- | --- | --- |
| Claude Opus | 7/10 | 9/10 |
| GPT Astra | 8/10 | 10/10 |
| Gemini Pro | 7/10 | 9/10 |
```

Write `no score` if a delegate omits one; never invent a score.
