---
name: merged
description: Use when a pull request has merged and the local repo should be cleaned up for the next piece of work, whether the user says so, runs /merged, or wait_merged.sh exits 0.
argument-hint: "PR number or URL (optional; defaults to the current branch's PR)"
---

The PR has merged. Bring the default branch up to date, clean up what the request covers, and list each finished branch with the commit it was judged at. This skill never merges anything: if the PR is still open, merging is the user's call, and this skill is not that call.

**The request sets the candidates.** By default they are the merged PR's head branch, its worktrees and what this task started in them. Other finished rows are reported and left alone unless the user asked for wider cleanup. A wider request still covers only what is provably finished, and grants nothing over services, tickets or dependencies it does not name.

Other agents may share this repo. A branch or worktree that might still hold someone's work stays, and the report says why. A worktree a thread is bound to is still in use: removing it kills that thread.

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

Find the PR from the argument, the conversation, the watcher's output, or the current branch, and the repo it belongs to from the PR URL and `git remote get-url origin`.

Read its state with the host's PR read and status tools (in T3, `pull_request_read`). Without them, name the repo in the call:

```bash
gh pr view <pr> -R <host/owner/repo> --json number,title,state,headRefName,headRefOid,baseRefName,isCrossRepository,mergedAt
```

Continue only when that read succeeds for the origin's repo and `state` is `MERGED`, whatever a watcher or wake-up reported. A failed lookup, a PR from another repo, or an origin you cannot tie to one repo (an unfamiliar host or alias, several candidate remotes) proves nothing: report it and clean up nothing.

Only an origin that is a local path or a known non-GitHub forge (those listed in step 2) is Git-only. Confirm the merge with that forge's tools or the user's word, let the script's Git evidence decide what is finished, and skip the GitHub remote check in step 3.

## 2. Classify, from where this session runs

In a T3 thread, call `t3_worktree_status` first and note this thread's `worktreePath`. Then run the script from the session's own working directory, naming the main checkout (the first entry in `git worktree list`) as its argument:

```bash
bash <this skill's dir>/scripts/classify.sh [--keep-worktree <this thread's worktreePath>] <main checkout>
```

Running it from the session's directory is what lets it keep the worktree this session runs in. It also keeps every worktree an unarchived T3 thread is bound to, read from T3's state; `--keep-worktree` adds bindings from any other harness. The `default` row ends with `t3=ok`, `t3=absent` or `t3=unreadable`. `unreadable` (the database is there but cannot be read or queried, or `sqlite3` is missing) keeps every checkout, main included. `absent` is normal on a standalone host, where only worktrees under `~/.t3/worktrees` are kept on that account. `gh=1` on the `default` row means GitHub answered for the origin's repo and every page of its open PRs was read. Without that evidence a GitHub origin keeps every branch and checkout and says why. A local path or a known non-GitHub forge (GitLab, Bitbucket, Codeberg, SourceHut, Azure DevOps) is classified from Git alone and shows `gh=0`. Any other host might be GitHub Enterprise, so it needs the same evidence as GitHub.

It fetches with `--prune` and prints one row per branch, worktree and relevant stash, each with a verdict and a reason. A branch row ends with the full OID that was judged. Read every row before acting on any of them.

The script's verdicts limit what may be removed: take the in-scope candidates from them and add nothing on judgment. Squash merges, which most of these repos use, leave branches that `git branch --merged` reports as unmerged, and a freshly cut branch looks merged to it. The script marks a branch `delete` only when GitHub merged that exact tip, when its tip is an ancestor of the default branch that the default has moved past, or when the branch's changes are already in the default branch and the merge left evidence (a merged PR, or an upstream the remote deleted). A branch at the default branch's exact tip stays, since it may be freshly cut for new work. A branch whose every commit only shares its subject with a commit on the default branch is marked `review`: it may have been squash- or rebase-merged under new hashes, but a matching subject is not proof, so it is never deleted. Report it under `Kept` and let the user decide. Two more cases count as finished. A sub-branch cherry-picked into a batch PR is absorbed when every one of its commits has the patch-id of a commit on a merged PR's head, and that PR's squash commit has the head's tree; one unmatched commit keeps it. A `worktree-agent-*` branch left by the Agent tool's worktree isolation is finished when it points at an ancestor of the default branch and no worktree uses it. Long-lived branches (`dev`, `develop`, `stage`, `staging`, `main`, `master`, `release/*`, and the base of any open PR) always stay. A worktree is marked `delete` only when it is clean, unlocked, and bound to no thread. A branch checked out in the main checkout is marked `switch` only when that checkout is also clean and bound to no thread, including this session's own.

## 3. Clean up from the main checkout, in this order

The scan is a snapshot, and other sessions keep working. **Recheck immediately before every stop, removal and switch,** including a stop in the main checkout. From the session's original working directory (not the checkout being changed), call `t3_worktree_status` again in T3 and rerun `classify.sh` with the same `--keep-worktree` arguments and main checkout. Compare the original rows with the current ones:

- for a worktree: still `delete`, with the same path and branch, that branch's OID unchanged, and `git -C <path> status --porcelain` succeeding with no output;
- for the main checkout: its branch row still `switch`, with the same branch, path and OID, and its status readable and empty.

In a T3 session, or once any scan or call has read bindings, a source that is absent or fails means bindings are unknown, not that nothing is bound: unless the current `default` row shows `t3=ok` and `t3_worktree_status` succeeds, stop, remove and switch nothing.

The rerun reads thread bindings, locks and open PR bases afresh. A changed fact, or one that cannot be read, means keep it and say why. Do not switch away from a bound main checkout.

Run the cleanup commands against the main checkout (`git -C <main checkout>`). Any step that writes to whatever it has checked out (the pull, the install) first checks `git branch --show-current` against the branch it means to update. When they differ, the checkout holds a branch that was kept, so use a form that names the target instead (`git fetch . origin/<default>:<default>` fast-forwards the default without touching the checkout and refuses anything else), or skip the step, and say in the report which step changed and why.

1. **Servers and containers:** a worktree that goes away strands whatever still runs out of it, and a finished task's database holds a port the next one needs. List them first, naming each in-scope worktree marked `delete`, and the main checkout only when it has an in-scope `switch` row. With no such row (its branch is kept, its evidence is unknown, or nothing there is actionable), leave its services alone:

   ```bash
   bash <this skill's dir>/scripts/find_running.sh <the checkouts named above>
   ```

   It reads only and nothing in it is a verdict to kill. A `process` row is a TCP listener whose working directory is inside one of those checkouts: pid, ports, path, command. A `container` row is a running docker or podman container mounted in one, or started by a compose project rooted in one: engine, id, name, project, `compose` or `mount`, path, image, status. `--all` adds the processes that hold a checkout without listening. A listener whose pid belongs to another user shows no row at all, and a row proves where something runs, not who started it: a worktree marked `delete` is finished git work, not a licence to signal everything inside it.

   Re-read each row before acting on it (`ps -o pid=,etime=,args= -p <pid>` and `readlink /proc/<pid>/cwd`) and stop only what the command shows is the dev server, database or stack this work started. Anything that could belong to another session is the user's call: ask instead.

   - A process: `kill <pid>`, then check the port is free. `kill -9` only while the same pid still runs the same command, because a reused pid is someone else's process.
   - A container: `docker stop <id>` (or `podman stop <id>`), which leaves it to inspect or remove later. `docker compose -p <project> down` is for a `compose` row whose path is a worktree marked `delete` and holds that project's compose file, since `down` stops every service in the project; `rm -f` deletes the container rather than stopping it.
   - In the main checkout, after the recheck, stop only a server, database or stack this task started. One that was already up predates the work and stays.

   Everything else runs on and is reported: another agent's work, a daemon that merely has a checkout as its working directory, a service someone else owns. Stopping a shared service is the user's call, never a guess.
2. **In-scope worktrees marked `delete`:** run `git worktree remove <path>` without `--force`. If git refuses, something changed after the scan: keep that worktree and report it. A worktree whose directory is gone stays in the report, because `git worktree prune` is repo-wide and would drop other records too. Rows saying "bound to a thread" stay, including this session's own worktree.
3. **A branch marked `switch`:** in the main checkout, run `git switch <default>`. If no local default branch exists, this creates it from `origin`.
4. **Pull:** in the main checkout, run `git pull --ff-only`, after noting the old tip with `git rev-parse <default>`. First check `git branch --show-current`: if the main checkout is on a branch other than `<default>` (a kept branch, with no `switch` row), a pull would merge into that branch. Run `git fetch . origin/<default>:<default>` instead; it moves only `<default>` and refuses anything but a fast-forward. If the fast-forward fails, or the script's `default` row says `local=` with commits ahead, the local default branch has commits of its own. Leave them where they are, skip the pull and section 4's dependency check (both need the new tip), and carry on with step 5. The report shows `git log --oneline origin/<default>..<default>` and asks whether to rebase those commits or move them to a branch; never reset or move the branch without that answer.
5. **Finished branches stay.** `delete` or `switch` on a branch row means finished. Delete none of them: no Git command both requires the judged OID and refuses a branch that is checked out, so a late commit or checkout could be lost. Report each name with its OID and reason, and leave the choice to the user.
6. **The merged PR's remote branch:** check what is left of it, changing nothing. GitHub's ref deletion cannot require an expected OID, so the branch is never deleted here.
   - **With host PR tools:** take the head name, merged head OID and fork flag from the PR read in step 1. Read the tip with `git ls-remote origin refs/heads/<head>`; a failed command is unknown, and only a successful empty result means gone. List the repo's open PRs based on that branch; if the tool cannot show the list is complete, treat that as unknown.
   - **Without them:** run `GH_HOST=<host> bash <this skill's dir>/scripts/delete_head.sh <pr> --repo <owner/repo>`. Despite its name it only reads.

   Either way, report one of:
   - `gone`: GitHub's auto-delete or someone else already removed it. If it was a long-lived branch (a release PR from `dev`, say), a deploy may build from it: report it, give the restore command when the script printed one, and ask before running it.
   - `kept`: long-lived, the base of an open PR, in a fork, or still at the merged head. Give the OID when known. An open PR can start using a branch without moving it, so a matching OID does not show the branch is unused.
   - `ask`: the tip moved after the merge. Ask the user before touching it.
   - `unknown`: a read failed. Say which.

Never drop a stash. The script lists stashes made on finished branches, and the report passes them on.

## 4. Get ready for the next piece of work

- **Dependencies:** if `git diff --name-only <old tip>..<default>` touches a lockfile (`pnpm-lock.yaml`, `package-lock.json`, `yarn.lock`, `bun.lock`, `bun.lockb`, `Cargo.lock`, `go.sum`, `uv.lock`, `poetry.lock`, `Gemfile.lock`, `flake.lock`), name it on the report's `Next:` line. Run the repo's install command (from its AGENTS.md, README or task runner, or failing that the lockfile's tool) only when the request includes it or the next requested work needs it, and only with the main checkout on `<default>` and bound to no other thread.
- **This session's leftovers for the PR:** delete the babysit ledger `$(git rev-parse --git-dir)/babysit-<pr>.json` if this session wrote it, and mark the PR merged in the session's todo list.
- **Deploy path:** when the merged change has to reach a running service before the task is done, find how it gets there before you report: the workflows that run on the default branch, a `workflow_call` caller in another repository, a pinned ref. Put the next concrete step, such as a pin-bump PR, on the report's `Next:` line. Ask the user only when the repo and its callers show no deploy path.
- **Ticket:** move a ticket only when the request or the repo's instructions ask for that; otherwise report its status. Use whichever tracker holds it (beads, Jira, GitHub Issues or Projects, or another), through that tracker's own CLI or connector. In a tracker with no board, its statuses are the columns.
  - **Find it:** read the PR the way step 1 does (host PR tools first, otherwise `gh pr view <pr> -R <host/owner/repo> --json title,body,headRefName,commits,closingIssuesReferences`), and look for a ticket key or link there and in the conversation. Then search every tracker the repo uses (its AGENTS.md or tracker doc names them) for the PR and for each key found. One piece of work may have a ticket in several trackers, so check and move each one. If that read fails, work from the conversation and the trackers. A ticket the PR only mentions ("related to", "follow-up") stays put.
  - **Check it is finished:** read the ticket, its current status and its other PRs. If another PR or part of its scope is still open, leave its status and report what remains.
  - **Move it (when asked):** pick from the statuses the tracker offers, and only forward. When QA is still ahead, or the Deploy path step found a deploy to come, use the tracker's column for that; if it has none, leave the ticket and report what is still ahead. Otherwise use its done status. Read the status back to confirm. If two statuses fit, or the tracker is out of reach, leave the ticket and ask on its `Tickets` line.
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
