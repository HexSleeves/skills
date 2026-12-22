---
name: merged
description: Use when a pull request has merged and the local repo should be cleaned up for the next piece of work, whether the user says so, runs /merged, or wait_merged.sh exits 0.
argument-hint: "PR number or URL (optional; defaults to the current branch's PR)"
---

The PR has merged. Leave the repo on an up-to-date default branch, with every finished worktree gone, every finished branch listed with the commit it was judged at, and nothing that anyone still needs touched. This skill never merges anything: if the PR is still open, merging is the user's call, and this skill is not that call.

Other agents may share this repo, so "clean up everything" means everything that is provably finished. A branch or worktree that might still hold someone's work stays, and the report says why. A worktree a thread is bound to is still in use: removing it kills that thread.

## Waiting for the merge

Filing a PR starts no watcher. Wait only when the user asked you to monitor it, or work you were asked to do needs the merge. One owner does the waiting:

- **Delegated child** (a review or other subtask): return your result to the parent and leave the wait to it.
- **A host with PR tools** (in T3, `watch_pull_request`): register once, end your turn, and let the host wake you. Run no polling loop, `gh --watch` or script beside it.
- **No host watcher** (standalone fallback): run this with `run_in_background`, from the PR's checkout:

  ```bash
  bash <this skill's dir>/scripts/wait_merged.sh <pr> --repo <owner/repo>
  ```

  It only reads. It polls once a minute and exits:

  - **0**, printing `MERGED #<pr> head=<branch> mergeCommit=<sha>`: continue at step 1.
  - **3**: the PR closed unmerged. Report it and clean nothing.
  - **2** (GitHub unreachable 10 polls in a row) or **4** (still open after its timeout): the wait is over. Report the reason, and start another only if the user asks.

A wake-up or watcher result is a reason to check, so still confirm in step 1. Clean up only when cleanup is part of what you were asked to do.

## 1. Confirm the merge

Find the PR from the argument, the conversation, the watcher's output, or the current branch:

```bash
gh pr view [<pr>] --json number,title,state,headRefName,baseRefName,mergedAt
```

If `state` is not `MERGED`, stop and say so, even when a watcher or wake-up reported a merge. If the repo has no GitHub remote (`gh` fails), take the user's word for it; the script below still demands proof of the merge before anything is removed.

## 2. Classify, from where this session runs

In a T3 thread, call `t3_worktree_status` first and note this thread's `worktreePath`. Then run the script from the session's own working directory, naming the main checkout (the first entry in `git worktree list`) as its argument:

```bash
bash <this skill's dir>/scripts/classify.sh [--keep-worktree <this thread's worktreePath>] <main checkout>
```

Running it from the session's directory is what lets it keep the worktree this session runs in. It also keeps every worktree an unarchived T3 thread is bound to, read from T3's state; `--keep-worktree` adds bindings from any other harness. `gh=1` on the `default` row means GitHub answered for the origin's repo and every page of its open PRs was read. Without that evidence a GitHub origin keeps every branch and checkout and says why. A local path or a known non-GitHub forge (GitLab, Bitbucket, Codeberg, SourceHut, Azure DevOps) is classified from Git alone and shows `gh=0`. Any other host might be GitHub Enterprise, so it needs the same evidence as GitHub.

It fetches with `--prune` and prints one row per branch, worktree and relevant stash, each with a verdict and a reason. A branch row ends with the full OID that was judged. Read every row before acting on any of them.

Use the script's verdicts as the whole cleanup list, and add nothing to it on judgment. Squash merges, which most of these repos use, leave branches that `git branch --merged` reports as unmerged, and a freshly cut branch looks merged to it. The script marks a branch `delete` only when GitHub merged that exact tip, when its tip is an ancestor of the default branch that the default has moved past, or when the branch's changes are already in the default branch and the merge left evidence (a merged PR, or an upstream the remote deleted). A branch at the default branch's exact tip stays, since it may be freshly cut for new work. A branch whose every commit only shares its subject with a commit on the default branch is marked `review`: it may have been squash- or rebase-merged under new hashes, but a matching subject is not proof, so it is never deleted. Report it under `Kept` and let the user decide. Two more cases count as finished. A sub-branch cherry-picked into a batch PR is absorbed when every one of its commits has the patch-id of a commit on a merged PR's head, and that PR's squash commit has the head's tree; one unmatched commit keeps it. A `worktree-agent-*` branch left by the Agent tool's worktree isolation is finished when it points at an ancestor of the default branch and no worktree uses it. Long-lived branches (`dev`, `develop`, `stage`, `staging`, `main`, `master`, `release/*`, and the base of any open PR) always stay. A worktree is marked `delete` only when it is clean, unlocked, and bound to no thread.

## 3. Clean up from the main checkout, in this order

The scan is a snapshot, and other sessions keep working. **Recheck immediately before every removal and switch, and before stopping anything in a worktree:** in T3 call `t3_worktree_status` again, then rerun `classify.sh` with the same arguments. Act only on a row from the first scan that still holds:

- the worktree row is still `delete` with the same branch, and `git -C <path> status --porcelain` succeeds and prints nothing;
- that branch's row has the same OID and worktree path;
- for a switch, the row is still `switch` with the same OID, and the main checkout's status is readable and empty.

The rerun reads thread bindings, locks and open PR bases afresh. A changed fact, or one that cannot be read, means keep it and say why.

Run every command from here on in the main checkout. Any step that writes to whatever the main checkout has checked out (the pull, the install) first checks `git branch --show-current` against the branch it means to update. When they differ, the checkout holds a branch the script kept, so use a form that names the target instead (`git fetch . origin/<default>:<default>` fast-forwards the default without touching the checkout and refuses anything else), or skip the step, and say in the report which step changed and why.

1. **Servers and containers:** a worktree that goes away strands whatever still runs out of it, and a finished task's database holds a port the next one needs. List them first, naming the main checkout and each worktree marked `delete`:

   ```bash
   bash <this skill's dir>/scripts/find_running.sh <main checkout> <worktree paths marked delete>
   ```

   It reads only and nothing in it is a verdict to kill. A `process` row is a TCP listener whose working directory is inside one of those checkouts: pid, ports, path, command. A `container` row is a running docker or podman container mounted in one, or started by a compose project rooted in one: engine, id, name, project, `compose` or `mount`, path, image, status. `--all` adds the processes that hold a checkout without listening. A listener whose pid belongs to another user shows no row at all, and a row proves where something runs, not who started it: a worktree marked `delete` is finished git work, not a licence to signal everything inside it.

   Re-read each row before acting on it (`ps -o pid=,etime=,args= -p <pid>` and `readlink /proc/<pid>/cwd`) and stop only what the command shows is the dev server, database or stack this work started. Anything that could belong to another session is the user's call: ask instead.

   - A process: `kill <pid>`, then check the port is free. `kill -9` only while the same pid still runs the same command, because a reused pid is someone else's process.
   - A container: `docker stop <id>` (or `podman stop <id>`), which leaves it to inspect or remove later. `docker compose -p <project> down` is for a `compose` row whose path is a worktree marked `delete` and holds that project's compose file, since `down` stops every service in the project; `rm -f` deletes the container rather than stopping it.
   - In the main checkout, the same test applies to a server, database or stack this task started. One that was already up predates the work and stays.

   Everything else runs on and is reported: another agent's work, a daemon that merely has a checkout as its working directory, a service someone else owns. Stopping a shared service is the user's call, never a guess.
2. **Worktrees marked `delete`:** run `git worktree remove <path>` without `--force`. If git refuses, something changed after the scan: keep that worktree and report it. A worktree whose directory is gone stays in the report, because `git worktree prune` is repo-wide and would drop other records too. Rows saying "bound to a thread" stay, including this session's own worktree.
3. **A branch marked `switch`:** in the main checkout, run `git switch <default>`. If no local default branch exists, this creates it from `origin`.
4. **Pull:** in the main checkout, run `git pull --ff-only`, after noting the old tip with `git rev-parse <default>`. First check `git branch --show-current`: if the main checkout is on a branch other than `<default>` (a kept branch, with no `switch` row), a pull would merge into that branch. Run `git fetch . origin/<default>:<default>` instead; it moves only `<default>` and refuses anything but a fast-forward. If the fast-forward fails, or the script's `default` row says `local=` with commits ahead, the local default branch has commits of its own. Leave them where they are, skip the pull and section 4's dependency check (both need the new tip), and carry on with step 5. The report shows `git log --oneline origin/<default>..<default>` and asks whether to rebase those commits or move them to a branch; never reset or move the branch without that answer.
5. **Finished branches stay.** `delete` or `switch` on a branch row means finished. Delete none of them: no Git command both requires the judged OID and refuses a branch that is checked out, so a late commit or checkout could be lost. Report each name with its OID and reason, and leave the choice to the user.
6. **The merged PR's remote branch:** run `bash <this skill's dir>/scripts/delete_head.sh <pr> --repo <owner/repo>`. Despite its name it only reads, because GitHub's ref deletion cannot require an expected OID. It prints one row:
   - `gone`: GitHub's auto-delete or someone else already removed it. When the row carries a `restore:` command, the head was a long-lived branch (a release PR from `dev`, say) that a deploy may build from: report it and ask the user before running that command.
   - `kept`: long-lived, in a fork, or still at the merged head. Report it, with the OID when the row gives one. An open PR can start using a branch without moving it, so a matching OID does not show the branch is unused.
   - `ask`: the tip moved after the merge. Ask the user before touching it.

Never drop a stash. The script lists stashes made on finished branches, and the report passes them on.

## 4. Get ready for the next piece of work

- **Dependencies:** if `git diff --name-only <old tip>..<default>` touches a lockfile (`pnpm-lock.yaml`, `package-lock.json`, `yarn.lock`, `bun.lock`, `bun.lockb`, `Cargo.lock`, `go.sum`, `uv.lock`, `poetry.lock`, `Gemfile.lock`, `flake.lock`), run the repo's install command. Take the command from its AGENTS.md, README or task runner, or failing that from the lockfile's tool. If the main checkout is not on `<default>`, skip the install, because it would run against the branch that is checked out, and say in the report that it was skipped and why.
- **This session's leftovers for the PR:** delete the babysit ledger `$(git rev-parse --git-dir)/babysit-<pr>.json` if it exists, and mark the PR merged in the repo's `STATUS.md` or the session's todo list.
- **Deploy path:** when the merged change has to reach a running service before the task is done, find how it gets there before you report: the workflows that run on the default branch, a `workflow_call` caller in another repository, a pinned ref. Put the next concrete step, such as a pin-bump PR, on the report's `Next:` line. Ask the user only when the repo and its callers show no deploy path.
- **Ticket:** move each ticket this PR completes along its board; the merge is the go. Use whichever tracker holds it (beads, Jira, GitHub Issues or Projects, or another), through that tracker's own CLI or connector. In a tracker with no board, its statuses are the columns.
  - **Find it:** look for a ticket key or link in `gh pr view <pr> --json title,body,headRefName,commits,closingIssuesReferences` and in the conversation. Then search every tracker the repo uses (its AGENTS.md or tracker doc names them) for the PR and for each key found. One piece of work may have a ticket in several trackers, so check and move each one. If `gh` fails, work from the conversation and the trackers. A ticket the PR only mentions ("related to", "follow-up") stays put.
  - **Check it is finished:** read the ticket, its current status and its other PRs. If another PR or part of its scope is still open, leave its status and report what remains.
  - **Move it:** pick from the statuses the tracker offers, and only forward. When QA is still ahead, or the Deploy path step found a deploy to come, use the tracker's column for that; if it has none, leave the ticket and report what is still ahead. Otherwise use its done status. Read the status back to confirm. If two statuses fit, or the tracker is out of reach, leave the ticket and ask on its `Tickets` line.
- **Next work:** if `STATUS.md`, a handoff doc or the tracker names what comes next, name it. If nothing does, ask the user.

## 5. Report

```
Merged: #<n> <title>. <default> is at <short sha> (<k> new commits).
Removed: <worktree paths>; or none
Finished, left for you: <branch> @ <full oid> (<reason>); remote <headRefName>; or none
Stopped: <pid> on :<port> in <path>; <container> (<project>) in <path>; or none
Kept:
- <name>: <reason from the script, or what git refused>
Tickets, one line each: <tracker> <key> <old status> -> <new status>; or why it stayed, with any question; or none found
Stashes: <refs, or none>
Next: <named next item, or the question>
```

A server or container left running because it predates the task or belongs to someone else gets its own line under `Kept`, with its port and path, so the user knows what still holds a port.

A kept branch that the script says was built on a finished one needs the `git rebase --onto` command it printed. Give the user that command, and run it only if they ask, because another session may have that branch checked out. A worktree kept because T3 threads are bound to it goes once the user archives every thread the row names; say so in its `Kept` line. Archiving a parent thread leaves its subagent threads (reviews, no-ai-slop and comment passes) bound to the same worktree, so the row gives the count of unarchived threads bound to it, up to three titles, and their parent ids; find them with `t3_thread_list includeSubagents:true`, filtered to `parentThreadId == <parent>`.
