---
name: implement
description: "Use when the user wants a piece of work implemented from a spec or set of tickets."
disable-model-invocation: true
---

Implement the work described by the user in the spec or tickets.

If the user passes a ticket reference, fetch it (and its spec, if any) from the issue tracker and state its title before starting. If the reference is ambiguous, ask.

Write tests per the `test-hygiene` skill.

Run typechecking and single test files regularly. At the end, run the tests for the packages you touched once. Leave broader suites to CI, unless the repo requires them locally or has no CI.

Once done, commit your work to the current branch.

Then call the Skill tool with "code-review" to review all commits made in this session. Commit any fixes on top.
