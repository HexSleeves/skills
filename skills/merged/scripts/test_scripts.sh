#!/usr/bin/env bash
# Tests for classify.sh, delete_head.sh, find_running.sh and wait_merged.sh. Stubs
# gh, sleep, ss, docker and podman on PATH and builds throwaway git repos; makes
# no network calls.
# Usage: scripts/test_scripts.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bin=$work/bin; mkdir -p "$bin" "$work/home/.t3/worktrees/repo"
export GH_COUNT=$work/gh-count GH_LOG=$work/gh-log
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$work/gitconfig
git config --global user.name test
git config --global user.email test@example.com
git config --global init.defaultBranch main
git config --global advice.detachedHead false

printf '#!/usr/bin/env bash\nexit 0\n' >"$bin/sleep"

cat >"$bin/ss" <<'EOS'
#!/usr/bin/env bash
port=${FR_PORT:-5173}
if [ -n "${FR_PID2:-}" ]; then
  printf 'LISTEN 0 128 127.0.0.1:%s 0.0.0.0:* users:(("node",pid=%s,fd=21),("node",pid=%s,fd=21))\n' \
    "$port" "$FR_PID" "$FR_PID2"
elif [ -n "${FR_PID:-}" ]; then
  printf 'LISTEN 0 128 127.0.0.1:%s 0.0.0.0:* users:(("node",pid=%s,fd=21))\n' "$port" "$FR_PID"
fi
exit 0
EOS
cat >"$bin/docker" <<'EOS'
#!/usr/bin/env bash
case $1 in
  ps) echo fr1 ;;
  inspect)
    case $3 in
      *Mounts*) printf '%s\n' ${FR_MOUNT:-} ;;
      *) printf '/fr-app|nginx:alpine|running|%s|%s\n' "${FR_PROJECT:-}" "${FR_WORKDIR:-}" ;;
    esac ;;
  *) exit 1 ;;
esac
EOS
cat >"$bin/podman" <<'EOS'
#!/usr/bin/env bash
case $1 in
  ps) echo pd1 ;;
  inspect)
    case $3 in
      *Mounts*) printf '%s\n' ;;
      *) printf '/pod-app|alpine|running|-|%s\n' "${FR_PODMAN_WORKDIR:-}" ;;
    esac ;;
  *) exit 1 ;;
esac
EOS

cat >"$bin/gh" <<'EOS'
#!/usr/bin/env bash
args="$*"
echo "$args" >>"$GH_LOG"
n=$(( $(cat "$GH_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$GH_COUNT"
case ${GH_STUB:-} in
nogh) echo 'error connecting to api.github.com' >&2; exit 1 ;;
classify)
  case $args in
    "repo view --json name") echo '{"name":"repo"}' ;;
    *"pr list --state open"*) printf '%s\n' ${OPEN_BASES:-} ;;
    *"pr list"*) : ;;
    *) echo "stub gh: unexpected: $args" >&2; exit 1 ;;
  esac ;;
delete)
  case $args in
    "pr view "*) printf '{"state":"%s","headRefName":"%s","headRefOid":"%s","isCrossRepository":%s}\n' \
      "${DH_STATE:-MERGED}" "$DH_HEAD" "${DH_OID:-aaaa1111aaaa1111}" "${DH_FORK:-false}" ;;
    "repo view "*"defaultBranchRef"*) echo "${DH_DEFAULT:-main}" ;;
    "pr list "*"--state open --base"*) echo "${DH_OPEN:-0}" ;;
    "api repos/"*"/git/ref/heads/"*)
      if [ "${DH_TIP:-}" = 404 ]; then echo 'gh: Not Found (HTTP 404)' >&2; exit 1; fi
      echo "${DH_TIP:-aaaa1111aaaa1111}" ;;
    "api -X DELETE "*) : ;;
    *) echo "stub gh: unexpected: $args" >&2; exit 1 ;;
  esac ;;
wait)
  set -- $WM_SEQ
  [ "$n" -le "$#" ] && eval "step=\${$n}" || step=${!#}
  case $step in
    fail) echo 'dial tcp: i/o timeout' >&2; exit 1 ;;
    open) echo '{"state":"OPEN","mergedAt":null,"mergeCommit":null,"headRefName":"feat-x"}' ;;
    closed) echo '{"state":"CLOSED","mergedAt":null,"mergeCommit":null,"headRefName":"feat-x"}' ;;
    merged) echo '{"state":"MERGED","mergedAt":"2026-10-23T10:00:00Z","mergeCommit":{"oid":"cafe1234"},"headRefName":"feat-x"}' ;;
  esac ;;
*) echo "stub gh: no scenario" >&2; exit 1 ;;
esac
EOS
chmod +x "$bin/gh" "$bin/sleep" "$bin/ss" "$bin/docker" "$bin/podman"
export PATH="$bin:$PATH"

fail=0
check() { # check <name> <expected exit> <actual exit> <output> <grep pattern>...
  local name=$1 want=$2 got=$3 out=$4 ok=1; shift 4
  [ "$got" = "$want" ] || ok=0
  for pat in "$@"; do grep -Eq -- "$pat" <<<"$out" || ok=0; done
  if [ "$ok" = 1 ]; then echo "PASS $name"
  else echo "FAIL $name (exit $got, want $want)"; printf '%s\n' "$out" | sed 's/^/    /'; fail=1
  fi
}
refute() { # refute <name> <output> <pattern>
  if grep -Eq -- "$3" <<<"$2"; then echo "FAIL $1: matched $3"; printf '%s\n' "$2" | sed 's/^/    /'; fail=1
  else echo "PASS $1"; fi
}
reset() { rm -f "$GH_COUNT" "$GH_LOG"; }

# ---------- classify.sh ----------
q() { git -C "$@" >/dev/null 2>&1; }
git init -q --bare "$work/origin.git"
git clone -q "$work/origin.git" "$work/main" 2>/dev/null
q "$work/main" commit --allow-empty -m init
q "$work/main" push -u origin main
q "$work/origin.git" symbolic-ref HEAD refs/heads/main
q "$work/main" remote set-head origin main
# A finished branch: pushed, fast-forwarded into origin/main, remote deleted.
finished() {
  q "$work/main" switch -c "$1" main
  q "$work/main" commit --allow-empty -m "$1"
  q "$work/main" push -u origin "$1"
  q "$work/main" push origin "$1:main"
  q "$work/main" push origin --delete "$1"
  q "$work/main" switch main
}
for b in feat-a dev release/1.0 feat-base wt-a wt-b wt-c wt-d wt-e wt-f wt-g; do finished "$b"; done
# Local-only branches with no merge evidence. anc sits at init, which origin/main
# has moved past. sq and sq-part carry a commit whose subject origin/main then
# gets under a new hash, as a squash or rebase merge leaves it; sq-part also has
# a commit of its own. fresh sits at origin/main's tip.
q "$work/main" branch anc main
q "$work/main" switch -c sq origin/main
echo widget >"$work/main/widget.txt"
q "$work/main" add widget.txt
q "$work/main" commit -m "Add widget"
q "$work/main" switch -c sq-part
q "$work/main" commit --allow-empty -m "Unmerged follow-up"
q "$work/main" switch --detach origin/main
q "$work/main" checkout sq -- widget.txt
q "$work/main" -c user.name=merger commit -m "Add widget"
q "$work/main" push origin HEAD:main
q "$work/main" fetch origin
q "$work/main" branch fresh origin/main
q "$work/main" switch main
t3=$work/home/.t3/worktrees/repo
q "$work/main" worktree add "$work/wt-a" wt-a
q "$work/main" worktree add "$work/wt-b" wt-b
q "$work/main" worktree add "$t3/wt-c" wt-c
q "$work/main" worktree add "$work/wt-d" wt-d
q "$work/main" worktree add "$t3/wt-e" wt-e
q "$work/main" worktree add "$t3/wt-f" wt-f
q "$work/main" worktree add "$t3/wt-g" wt-g
# T3's state: wt-c is bound to a live thread, wt-f only to an archived one.
# wt-g's parent thread is archived, but two of its three subagents are not.
mkdir -p "$work/home/.t3/userdata"
sqlite3 "$work/home/.t3/userdata/statev2.sqlite" "
  create table orchestration_v2_projection_threads (thread_id text, title text, archived_at text, deleted_at text, payload_json text);
  insert into orchestration_v2_projection_threads values
    ('t1', 'Fix #230', null, null, '{\"worktreePath\":\"$t3/wt-c\"}'),
    ('t2', 'Old', '2026-10-01', null, '{\"worktreePath\":\"$t3/wt-f\"}'),
    ('t3', 'Root', null, null, '{\"worktreePath\":null}'),
    ('p1', 'Ticket #378', '2026-10-02', null, '{\"worktreePath\":\"$t3/wt-g\"}'),
    ('c1', 'Standards review', null, null, '{\"worktreePath\":\"$t3/wt-g\",\"lineage\":{\"parentThreadId\":\"p1\"}}'),
    ('c2', 'no-ai-slop pass', null, null, '{\"worktreePath\":\"$t3/wt-g\",\"lineage\":{\"parentThreadId\":\"p1\"}}'),
    ('c3', 'Comment Sicko', '2026-10-02', null, '{\"worktreePath\":\"$t3/wt-g\",\"lineage\":{\"parentThreadId\":\"p1\"}}');"

reset
out=$(cd "$work/wt-d" && HOME=$work/home GH_STUB=classify OPEN_BASES=feat-base bash "$here/classify.sh" --keep-worktree "$work/wt-b" "$work/main" 2>&1); rc=$?
check "classify: runs with gh" 0 "$rc" "$out" $'^default\tmain\t.*gh=1'
check "classify: finished branch deleted" 0 "$rc" "$out" $'^branch\tfeat-a\tdelete\t'
check "classify: dev kept as long-lived" 0 "$rc" "$out" $'^branch\tdev\tkeep\tlong-lived'
check "classify: release/* kept as long-lived" 0 "$rc" "$out" $'^branch\trelease/1.0\tkeep\tlong-lived'
check "classify: base of an open PR kept" 0 "$rc" "$out" $'^branch\tfeat-base\tkeep\tbase of an open PR'
check "classify: unbound worktree deleted" 0 "$rc" "$out" $'^worktree\t[^\t]*/wt-a\tdelete\t'
check "classify: --keep-worktree kept" 0 "$rc" "$out" $'^worktree\t[^\t]*/wt-b\tkeep\tbound to a thread' $'^branch\twt-b\tkeep\t'
check "classify: T3-bound worktree kept" 0 "$rc" "$out" $'^worktree\t[^\t]*/wt-c\tkeep\tbound to a thread: T3 "Fix #230"' $'^branch\twt-c\tkeep\t'
check "classify: unbound T3 worktree deleted" 0 "$rc" "$out" $'^worktree\t[^\t]*/wt-e\tdelete\t'
check "classify: archived thread's worktree deleted" 0 "$rc" "$out" $'^worktree\t[^\t]*/wt-f\tdelete\t'
check "classify: caller's worktree kept" 0 "$rc" "$out" $'^worktree\t[^\t]*/wt-d\tkeep\tbound to a thread: this session' $'^branch\twt-d\tkeep\t'
check "classify: every unarchived thread bound to a worktree is named" 0 "$rc" "$out" \
  $'^worktree\t[^\t]*/wt-g\tkeep\tbound to a thread: T3, 2 unarchived threads: "Standards review", "no-ai-slop pass"; subagents of p1; archive all 2' \
  $'^branch\twt-g\tkeep\t'
refute "classify: archived threads on a worktree are not named" "$(grep $'/wt-g\t' <<<"$out")" 'Comment Sicko|Ticket #378'
check "classify: branch behind the default with no commits of its own deleted" 0 "$rc" "$out" $'^branch\tanc\tdelete\tmerged \(ancestor of main'
check "classify: branch at the default's tip kept as new work" 0 "$rc" "$out" $'^branch\tfresh\tkeep\tat the tip of origin/main'
check "classify: branch whose subjects are all on the default flagged for review" 0 "$rc" "$out" \
  $'^branch\tsq\treview\tevery commit\'s subject is on main \(as [0-9a-f]+\)'
check "classify: branch with one unmatched subject kept" 0 "$rc" "$out" $'^branch\tsq-part\tkeep\t2 commits not in origin/main'
refute "classify: subject match never deletes" "$out" $'^branch\tsq(-part)?\tdelete'

out=$(cd "$work/main" && HOME=$work/home GH_STUB=classify bash "$here/classify.sh" "$work/main" 2>&1); rc=$?
check "classify: from the main checkout the other worktree is free" 0 "$rc" "$out" $'^worktree\t[^\t]*/wt-d\tdelete\t'

mv "$work/home/.t3/userdata/statev2.sqlite" "$work/statev2.sqlite"
out=$(cd "$work/main" && HOME=$work/home GH_STUB=classify bash "$here/classify.sh" "$work/main" 2>&1); rc=$?
check "classify: unreadable T3 state keeps every T3 worktree" 0 "$rc" "$out" \
  $'^worktree\t[^\t]*/wt-e\tkeep\tbound to a thread: T3 worktree, and T3' $'^worktree\t[^\t]*/wt-a\tdelete\t'
mv "$work/statev2.sqlite" "$work/home/.t3/userdata/statev2.sqlite"

out=$(cd "$work/main" && GH_STUB=nogh bash "$here/classify.sh" "$work/main" 2>&1); rc=$?
check "classify: non-GitHub origin without gh still classifies" 0 "$rc" "$out" 'gh=0'

git clone -q "$work/origin.git" "$work/ghrepo" 2>/dev/null
q "$work/ghrepo" remote set-url origin git@github.com:HexSleeves/skills.git
q "$work/ghrepo" config "url.$work/origin.git.insteadOf" git@github.com:HexSleeves/skills.git
out=$(cd "$work/ghrepo" && GH_STUB=nogh bash "$here/classify.sh" "$work/ghrepo" 2>&1); rc=$?
check "classify: GitHub origin without gh still classifies" 0 "$rc" "$out" 'gh=0'

# ---------- delete_head.sh ----------
dh() { reset; out=$(GH_STUB=delete "$@" bash "$here/delete_head.sh" 7 --repo o/r 2>&1); rc=$?; }
dh env DH_HEAD=feat-x
check "delete_head: merged feature head deleted" 0 "$rc" "$out" $'^deleted\tfeat-x\t'
check "delete_head: DELETE called" 0 0 "$(cat "$GH_LOG")" 'api -X DELETE repos/o/r/git/refs/heads/feat-x'
for head in dev develop staging main release/2.0; do
  dh env DH_HEAD=$head
  check "delete_head: long-lived $head kept" 0 "$rc" "$out" $'^kept\t'"$head"$'\t'
  refute "delete_head: no DELETE for $head" "$(cat "$GH_LOG")" 'DELETE'
done
dh env DH_HEAD=trunk DH_DEFAULT=trunk
check "delete_head: default branch kept" 0 "$rc" "$out" $'^kept\ttrunk\tthe repo\'s default branch'
dh env DH_HEAD=feat-base DH_OPEN=2
check "delete_head: base of open PRs kept" 0 "$rc" "$out" $'^kept\tfeat-base\tbase of 2 open'
refute "delete_head: no DELETE for an open PR's base" "$(cat "$GH_LOG")" 'DELETE'
dh env DH_HEAD=feat-x DH_TIP=404
check "delete_head: already-deleted head is done" 0 "$rc" "$out" $'^gone\tfeat-x\talready deleted'
dh env DH_HEAD=dev DH_TIP=404 DH_OID=e888bd4e888bd4
check "delete_head: deleted long-lived head gets a restore command" 0 "$rc" "$out" \
  $'^gone\tdev\t.*restore: gh api -X POST repos/o/r/git/refs -f ref=refs/heads/dev -f sha=e888bd4e888bd4'
dh env DH_HEAD=feat-x DH_TIP=bbbb2222bbbb2222
check "delete_head: moved tip asks" 0 "$rc" "$out" $'^ask\tfeat-x\ttip moved'
refute "delete_head: no DELETE on a moved tip" "$(cat "$GH_LOG")" 'DELETE'
dh env DH_HEAD=feat-x DH_STATE=OPEN
check "delete_head: open PR refused" 3 "$rc" "$out" 'not MERGED'
dh env DH_HEAD=feat-x DH_FORK=true
check "delete_head: fork head kept" 0 "$rc" "$out" $'^kept\tfeat-x\thead is in a fork'

# ---------- wait_merged.sh ----------
wm() { reset; out=$(GH_STUB=wait WM_SEQ="$1" bash "$here/wait_merged.sh" 7 --repo o/r --interval 1 2>&1); rc=$?; }
wm "open open merged"
check "wait_merged: merged" 0 "$rc" "$out" '^MERGED #7 head=feat-x mergeCommit=cafe1234 mergedAt=2026-10-23T10:00:00Z$'
check "wait_merged: polled three times" 0 0 "$(cat "$GH_COUNT")" '^3$'
check "wait_merged: reads the PR fields" 0 0 "$(head -1 "$GH_LOG")" '^pr view 7 -R o/r --json state,mergedAt,mergeCommit,headRefName$'
wm "open closed"
check "wait_merged: closed unmerged" 3 "$rc" "$out" '^CLOSED #7 head=feat-x$'
wm "open fail fail fail fail fail fail fail fail fail merged"
check "wait_merged: rides out 9 failed polls" 0 "$rc" "$out" '^MERGED #7'
wm "open fail"
check "wait_merged: 10 failed polls in a row" 2 "$rc" "$out" 'unreachable 10 polls'
check "wait_merged: stopped at the 10th failure" 0 0 "$(cat "$GH_COUNT")" '^11$'
reset; out=$(GH_STUB=wait WM_SEQ=open bash "$here/wait_merged.sh" 7 --interval 1 --timeout 0 2>&1); rc=$?
check "wait_merged: timeout" 4 "$rc" "$out" 'still open'
check "wait_merged: no --repo uses the checkout" 0 0 "$(head -1 "$GH_LOG")" '^pr view 7 --json'

# ---------- find_running.sh ----------
fr=$work/fr; mkdir -p "$fr/wt" "$fr/other" "$fr/wtx"
wt=$(cd "$fr/wt" && pwd -P)
other=$(cd "$fr/other" && pwd -P)
wtx=$(cd "$fr/wtx" && pwd -P)
( cd "$wt" && exec /bin/sleep 60 ) &
srv=$!
( cd "$wt" && exec /bin/sleep 60 ) &
srv2=$!
out=$(FR_PID=$srv FR_PORT=5173 FR_WORKDIR=$wt FR_PROJECT=frproj bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
check "find_running: listening process in the checkout" 0 "$rc" "$out" \
  $'^process\t'"$srv"$'\t5173\t'"$wt"$'\t/bin/sleep 60$'
check "find_running: container by compose working dir" 0 "$rc" "$out" \
  $'^container\tdocker\tfr1\tfr-app\tfrproj\tcompose\t'"$wt"$'\tnginx:alpine\trunning$'
out=$(FR_PID=$srv bash "$here/find_running.sh" "$other" 2>&1); rc=$?
check "find_running: a scan with nothing in it still succeeds" 0 "$rc" "$out"
refute "find_running: process outside the scan is no row" "$out" '^process'
out=$(FR_WORKDIR=$other bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
check "find_running: an unmatched docker container still succeeds" 0 "$rc" "$out"
refute "find_running: container outside the scan is no row" "$out" '^container'
out=$(FR_WORKDIR=$wtx bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
refute "find_running: a sibling path sharing a prefix is no row" "$out" '^container'
out=$(FR_MOUNT=$wt bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
check "find_running: container by bind mount" 0 "$rc" "$out" \
  $'^container\tdocker\tfr1\tfr-app\t-\tmount\t'"$wt"$'\tnginx:alpine\trunning$'
out=$(FR_MOUNT=relative/vol bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
check "find_running: a relative mount source is no row" 0 "$rc" "$out"
refute "find_running: no mount row for a relative source" "$out" '^container'
out=$(FR_MOUNT=$other bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
refute "find_running: a mount outside the scan is no row" "$out" '^container'
out=$(FR_PID=$srv FR_PID2=$srv2 bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
check "find_running: two pids on one socket both listed" 0 "$rc" "$out" \
  $'^process\t'"$srv2"$'\t5173\t'"$wt"$'\t/bin/sleep 60$'
out=$(FR_PODMAN_WORKDIR=$other bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
check "find_running: an unmatched podman container still succeeds" 0 "$rc" "$out"
refute "find_running: no podman row outside the scan" "$out" 'podman'
out=$(bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
check "find_running: an unlisted listener is no row" 0 "$rc" "$out"
refute "find_running: nothing without a stub row" "$out" '^process'
out=$(bash "$here/find_running.sh" --all "$wt" 2>&1); rc=$?
check "find_running: --all lists the non-listening process" 0 "$rc" "$out" \
  $'^process\t'"$srv"$'\t-\t'"$wt"$'\t/bin/sleep 60$'
out=$(bash "$here/find_running.sh" --nope 2>&1); rc=$?
check "find_running: bad option" 1 "$rc" "$out" 'unknown option'
kill "$srv" "$srv2" 2>/dev/null; wait 2>/dev/null
kill "$srv" 2>/dev/null; wait "$srv" 2>/dev/null
[ "$fail" = 0 ] && echo "all passed"
exit "$fail"
