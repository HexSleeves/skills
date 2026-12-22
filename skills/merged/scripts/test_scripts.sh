#!/usr/bin/env bash
# Tests for classify.sh, delete_head.sh, find_running.sh and wait_merged.sh. Stubs
# gh, ssh, sleep, ss, docker and podman on PATH and builds throwaway git repos; makes
# no network calls.
# Usage: scripts/test_scripts.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# Physical path: macOS puts mktemp under a /var symlink, and T3 bindings are
# compared with the paths Git reports.
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
bin=$work/bin; mkdir -p "$bin" "$work/home/.t3/worktrees/repo"
export GH_COUNT=$work/gh-count GH_LOG=$work/gh-log
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$work/gitconfig GIT_ALLOW_PROTOCOL=file
export HOME=$work/home
unset GH_REPO GH_HOST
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

cat >"$bin/ssh" <<'EOS'
#!/usr/bin/env bash
# Only `ssh -G -- <host>` is expected: it resolves an SSH host alias.
[ "$1 $2" = "-G --" ] || exit 1
case $3 in gh-alias) echo 'hostname github.com' ;; *) echo "hostname $3" ;; esac
EOS
cat >"$bin/gh" <<'EOS'
#!/usr/bin/env bash
args="$*"
echo "$args" >>"$GH_LOG"
n=$(( $(cat "$GH_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$GH_COUNT"
case ${GH_STUB:-} in
nogh) echo 'error connecting to api.github.com' >&2; exit 1 ;;
classify)
  page() { # one API page whose PRs have these base branches
    local sep= b
    printf '['
    for b in "$@"; do printf '%s{"base":{"ref":"%s"}}' "$sep" "$b"; sep=,; done
    printf ']\n'
  }
  pages() {
    local others
    others=$(printf 'other%.0s ' {1..100})
    case ${PAGES:-ok} in
      ok) page ${OPEN_BASES:-} ;;
      fail) echo 'HTTP 502' >&2; exit 1 ;;
      partial) page other; echo 'HTTP 502 on page 2' >&2; exit 1 ;;
      deep) page $others; page $others; page anc wt-a ;;
      nothing) : ;;
      badref) page other; page other; printf '[{"base":{"ref":"%s"}}]\n' "$BAD_REF" ;;
      object) echo '{"message":"rate limited"}' ;;
      nullbase) echo '[{"base":null}]' ;;
      truncated) page other; printf '[{"base":' ;;
    esac
  }
  case $args in
    "repo view github.com/o/repo --json name") echo '{"name":"repo"}' ;;
    "api --hostname github.com --paginate repos/o/repo/pulls?state=open&per_page=100") pages ;;
    "pr list -R github.com/o/repo --state merged "* | "pr list -R github.com/o/repo --head "*) : ;;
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
      # DH_REF is a remote ref another writer advances right after the first read.
      if [ -n "${DH_REF:-}" ]; then
        cat "$DH_REF"; echo bbbb2222bbbb2222 >"$DH_REF"
      else
        echo "${DH_TIP:-aaaa1111aaaa1111}"
      fi ;;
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
chmod +x "$bin/ssh" "$bin/gh" "$bin/sleep" "$bin/ss" "$bin/docker" "$bin/podman"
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
# The origin reads as GitHub and fetches from the local bare repo.
github_origin() {
  q "$1" remote set-url origin git@github.com:o/repo.git
  q "$1" config "url.$work/origin.git.insteadOf" git@github.com:o/repo.git
}
github_origin "$work/main"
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

# ---------- classify.sh: missing PR evidence ----------
# A second clone with one deletable ancestor and one deletable clean checkout.
clone() { # clone <dir>
  git clone -q "$work/origin.git" "$1" 2>/dev/null
  q "$1" branch anc "$(git -C "$work/main" rev-parse anc)"
  q "$1" branch wt-a "$(git -C "$work/main" rev-parse anc)"
  q "$1" worktree add "$1-wt" wt-a
}
gr=$work/ghrepo; clone "$gr"; github_origin "$gr"
cl() { out=$(cd "$gr" && GH_STUB=${STUB:-classify} bash "$here/classify.sh" "$gr" 2>&1); rc=$?; }
kept_all() { # kept_all <label>
  check "classify: $1: ancestor kept" 0 "$rc" "$out" $'^branch\tanc\tkeep\t'
  check "classify: $1: branch and checkout kept" 0 "$rc" "$out" \
    $'^branch\twt-a\tkeep\t' $'^worktree\t[^\t]*/ghrepo-wt\tkeep\t'
  refute "classify: $1: nothing destructive" "$out" $'\t(delete|switch)\t'
}
cl
check "classify: confirmed empty open-base list allows cleanup" 0 "$rc" "$out" \
  'gh=1' $'^branch\tanc\tdelete\t' $'^worktree\t[^\t]*/ghrepo-wt\tdelete\t'
for mode in fail partial nothing object nullbase truncated; do
  PAGES=$mode cl
  kept_all "open-base read $mode"
  check "classify: open-base read $mode reports gh=0" 0 "$rc" "$out" 'gh=0' 'open PR bases'
done
PAGES=deep cl
kept_all "base on the third page"
# BAD_REF is JSON string content. Git would accept none of these as a branch.
for ref in ' ' 'feat old' 'feat\nold' 'trailing\n' 'feat\told' 'feat\u0000old' 'feat\u007fold' \
  'feat..old' '.' '..' 'a/./b' 'a/../b' '.hidden' 'x.lock' 'x.' '/x' 'x/' 'a//b' 'a@{1' \
  'a~1' 'a^' 'a:b' 'a?' 'a*' 'a[' 'a\\b'; do
  PAGES=badref BAD_REF=$ref cl
  kept_all "base ref '$ref' on a later page"
  check "classify: base ref '$ref' reports gh=0" 0 "$rc" "$out" 'gh=0'
done
for ref in 'other' 'feature/caf\u00e9-@x' 'q\"uote'; do
  PAGES=badref BAD_REF=$ref cl
  check "classify: usable base ref '$ref' is accepted" 0 "$rc" "$out" 'gh=1' $'^branch\tanc\tdelete\t'
done
STUB=nogh cl
kept_all "GitHub origin without gh"
GH_REPO=someone/else cl
check "classify: GH_REPO does not redirect the evidence" 0 "$rc" "$out" 'gh=1' $'^branch\tanc\tdelete\t'

# Known non-GitHub origins stay usable without gh.
for url in local https://gitlab.com/o/repo.git; do
  d=$work/plain-${url%%:*}; clone "$d"
  if [ "$url" != local ]; then
    q "$d" remote set-url origin "$url"; q "$d" config "url.$work/origin.git.insteadOf" "$url"
  fi
  reset; out=$(cd "$d" && GH_STUB=nogh bash "$here/classify.sh" "$d" 2>&1); rc=$?
  check "classify: $url origin classifies from Git alone" 0 "$rc" "$out" \
    'gh=0' $'^branch\tanc\tdelete\t' $'^worktree\t[^\t]*-wt\tdelete\t'
  check "classify: $url origin never calls gh" 0 0 "calls=$(cat "$GH_LOG" 2>/dev/null)" '^calls=$'
done
# An unrecognised host may be GitHub Enterprise, so it needs evidence too.
q "$gr" remote set-url origin git@git.example.test:o/repo.git
q "$gr" config "url.$work/origin.git.insteadOf" git@git.example.test:o/repo.git
STUB=nogh cl
kept_all "unrecognised host without gh"
q "$gr" remote set-url origin git@gh-alias:o/repo.git
q "$gr" config "url.$work/origin.git.insteadOf" git@gh-alias:o/repo.git
cl
check "classify: SSH host alias of github.com reads GitHub" 0 "$rc" "$out" 'gh=1' $'^branch\tanc\tdelete\t'

# ---------- classify.sh: facts that change after a scan ----------
lr=$work/late; clone "$lr"; github_origin "$lr"
for b in wt-b wt-c wt-e wt-f wt-g; do
  q "$lr" branch "$b" "$(git -C "$work/main" rev-parse anc)"
  q "$lr" worktree add "$t3/late-$b" "$b"
done
lc() { out=$(cd "${LC_CWD:-$lr}" && GH_STUB=classify bash "$here/classify.sh" "$lr" 2>&1); rc=$?; }
lc
oid=$(git -C "$lr" rev-parse anc)
check "classify: branch row ends in the inspected OID after the five columns" 0 "$rc" "$out" \
  $'^branch\tanc\tdelete\t[^\t]+\t-\t'"$oid"'$'
for b in wt-b wt-c wt-e wt-f wt-g; do
  check "classify: late-$b starts as removable" 0 "$rc" "$out" $'^worktree\t[^\t]*/late-'"$b"$'\tdelete\t'
done

# A late checkout of anc, unchanged, by a thread.
q "$lr" worktree add "$t3/late-anc" anc
# A child thread binds to wt-b, and another to a checkout whose directory goes.
sqlite3 "$work/home/.t3/userdata/statev2.sqlite" "
  insert into orchestration_v2_projection_threads values
    ('l1', 'late reader', null, null, '{\"worktreePath\":\"$t3/late-anc\"}'),
    ('l2', 'late child', null, null, '{\"worktreePath\":\"$t3/late-wt-b\",\"lineage\":{\"parentThreadId\":\"p1\"}}'),
    ('l3', 'gone child', null, null, '{\"worktreePath\":\"$t3/late-wt-c\"}');"
mv "$t3/late-wt-c" "$work/moved-wt-c"
mv "$t3/late-wt-g" "$work/moved-wt-g"
printf 'garbage' >"$lr/.git/worktrees/late-wt-e/index"
echo scratch >"$t3/late-wt-f/scratch.txt"
lc
check "classify: late checkout keeps the branch" 0 "$rc" "$out" \
  $'^branch\tanc\tkeep\tdone, but its worktree is kept\t[^\t]*/late-anc\t'"$oid"'$'
check "classify: newly bound child keeps its checkout" 0 "$rc" "$out" \
  $'^worktree\t[^\t]*/late-wt-b\tkeep\tbound to a thread: T3 "late child"'
check "classify: missing bound path reports the binding" 0 "$rc" "$out" \
  $'^worktree\t[^\t]*/late-wt-c\tkeep\tbound to a thread: T3 "gone child"'
check "classify: missing unbound path is left for review" 0 "$rc" "$out" \
  $'^worktree\t[^\t]*/late-wt-g\tkeep\tdirectory is gone'
check "classify: failed status read keeps the checkout" 0 "$rc" "$out" \
  $'^worktree\t[^\t]*/late-wt-e\tkeep\tcheckout status could not be read'
check "classify: dirty checkout kept" 0 "$rc" "$out" $'^worktree\t[^\t]*/late-wt-f\tkeep\tuncommitted changes'

# The main checkout, scanned from outside it: clean switches; dirty or
# unreadable keeps.
LC_CWD=$work
q "$lr" worktree remove "$lr-wt"
q "$lr" switch wt-a
lc
check "classify: done branch in a clean main checkout switches" 0 "$rc" "$out" $'^branch\twt-a\tswitch\t'
echo scratch >"$lr/scratch.txt"
lc
check "classify: dirty main checkout keeps its branch" 0 "$rc" "$out" \
  $'^branch\twt-a\tkeep\tchecked out in the main checkout, which has uncommitted changes'
rm "$lr/scratch.txt"
# A corrupt main index would abort the fetch first, so fail only `git status`.
mkdir -p "$work/nostatus"
cat >"$work/nostatus/git" <<EOS
#!/usr/bin/env bash
[ "\$1 \$2 \$3" != "-C $lr status" ] || exit 128
exec "$(command -v git)" "\$@"
EOS
chmod +x "$work/nostatus/git"
PATH="$work/nostatus:$PATH" lc
check "classify: unreadable main status keeps its branch" 0 "$rc" "$out" \
  $'^branch\twt-a\tkeep\tchecked out in the main checkout, whose status could not be read'

LC_CWD=
# Another session commits after the scan read A: cleanup of the checkout leaves
# B on the branch, and the next scan reports B.
q "$lr" switch main
q "$lr" worktree add "$work/late-writer" wt-a
lc; a=$(git -C "$lr" rev-parse wt-a)
check "classify: writer's checkout starts as removable" 0 "$rc" "$out" $'^branch\twt-a\t[^\t]+\t[^\t]+\t[^\t]+\t'"$a"'$'
q "$work/late-writer" commit --allow-empty -m "late work"
late=$(git -C "$lr" rev-parse wt-a)
lc
check "classify: late commit keeps the branch at its new OID" 0 "$rc" "$out" \
  $'^branch\twt-a\tkeep\t[^\t]+\t[^\t]*/late-writer\t'"$late"'$'
q "$lr" worktree remove "$work/late-writer"
check "classify: the late commit survives checkout removal" 0 0 "$(git -C "$lr" rev-parse wt-a)" "^$late\$"

# ---------- classify.sh: thread bindings ----------
bd=$work/bound; clone "$bd"; github_origin "$bd"
ln -s "$bd-wt" "$work/alias-wt"; ln -s "$bd" "$work/alias-main"
bind() { # bind <thread> <title> <stored worktreePath> [parent]
  sqlite3 "$work/home/.t3/userdata/statev2.sqlite" "insert into orchestration_v2_projection_threads values
    ('$1', '$2', null, null, '{\"worktreePath\":\"$3\",\"lineage\":{\"parentThreadId\":\"${4:-}\"}}');"
}
unbind() { sqlite3 "$work/home/.t3/userdata/statev2.sqlite" "delete from orchestration_v2_projection_threads where thread_id = '$1';"; }
mc() { # mc <cwd> [classify args]...
  local cwd=$1; shift
  out=$(cd "$cwd" && GH_STUB=classify bash "$here/classify.sh" "$@" "$bd" 2>&1); rc=$?
}
mc "$work"
check "classify: linked checkout starts unbound" 0 "$rc" "$out" $'^worktree\t[^\t]*/bound-wt\tdelete\t'
bind b1 'aliased child' "$work/alias-wt" p9
mc "$work"
check "classify: child bound through a symlink keeps the linked checkout" 0 "$rc" "$out" \
  $'^worktree\t[^\t]*/bound-wt\tkeep\tbound to a thread: T3 "aliased child" \\(subagents of p9' $'^branch\twt-a\tkeep\t'
unbind b1

q "$bd" worktree remove "$bd-wt"
q "$bd" switch wt-a
mkdir "$bd/sub"
mc "$work"
check "classify: unbound main checkout switches when scanned from elsewhere" 0 "$rc" "$out" $'^branch\twt-a\tswitch\t'
main_kept() { # main_kept <label> <binding pattern>
  check "classify: $1 keeps the main checkout's branch" 0 "$rc" "$out" \
    $'^branch\twt-a\tkeep\tdone, but the main checkout is bound to a thread: '"$2"
  refute "classify: $1 issues no switch" "$out" $'\tswitch\t'
}
mc "$bd"; main_kept "a caller in the main checkout" 'this session'
mc "$bd/sub"; main_kept "a caller in a subdirectory" 'this session'
mc "$work" --keep-worktree "$bd"; main_kept "--keep-worktree" '--keep-worktree'
mc "$work" --keep-worktree "$work/alias-main"; main_kept "--keep-worktree through a symlink" '--keep-worktree'
bind b2 'main parent' "$bd"
mc "$work"; main_kept "a parent thread on the main checkout" 'T3 "main parent"'
unbind b2
bind b3 'main child' "$work/alias-main" p9
mc "$work"; main_kept "a child thread stored through a symlink" 'T3 "main child"'
unbind b3
mc "$work"
check "classify: main checkout switches again once unbound" 0 "$rc" "$out" $'^branch\twt-a\tswitch\t'

# ---------- classify.sh: T3 state present but unreadable ----------
# A linked checkout outside ~/.t3/worktrees, and a done branch in the main one.
tf=$work/t3fail; clone "$tf"; github_origin "$tf"; q "$tf" switch anc
th() { # th <name>: a disposable HOME holding its own T3 state directory
  home=$work/t3home-$1; mkdir -p "$home/.t3/userdata"; db=$home/.t3/userdata/statev2.sqlite
}
table='create table orchestration_v2_projection_threads (thread_id text, title text, archived_at text, deleted_at text, payload_json text);'
tc() { # tc [PATH]
  out=$(cd "$work" && HOME=$home PATH=${1:-$PATH} GH_STUB=classify bash "$here/classify.sh" "$tf" 2>&1); rc=$?
}
removable() { # removable <label> <t3 state>
  check "classify: $1 allows cleanup" 0 "$rc" "$out" "t3=$2\$" \
    $'^worktree\t[^\t]*/t3fail-wt\tdelete\t' $'^branch\tanc\tswitch\t'
}
closed() { # closed <label>
  check "classify: $1 keeps the linked checkout" 0 "$rc" "$out" 't3=unreadable$' \
    $'^worktree\t[^\t]*/t3fail-wt\tkeep\t.*bindings could not be read'
  check "classify: $1 keeps the main checkout" 0 "$rc" "$out" \
    $'^branch\tanc\tkeep\t.*main checkout.*bindings could not be read'
  refute "classify: $1 permits no removal or switch" "$out" $'^worktree\t[^\t]*\tdelete\t|\tswitch\t'
}
th healthy; sqlite3 "$db" "$table"; tc; removable "healthy unbound T3 state" ok
mkdir -p "$work/busy"; printf '#!/usr/bin/env bash\necho "database is locked" >&2\nexit 5\n' >"$work/busy/sqlite3"
chmod +x "$work/busy/sqlite3"
tc "$work/busy:$PATH"; closed "a busy database"
# A PATH with the tools classify.sh uses and no sqlite3.
mkdir -p "$work/nosqlite"
for t in bash env git jq awk sed grep sort cut head tail tr cat mktemp rm touch; do
  ln -s "$(command -v "$t")" "$work/nosqlite/$t"
done
cp "$bin/gh" "$bin/ssh" "$work/nosqlite/"
tc "$work/nosqlite"; closed "a missing sqlite3"
th schema; sqlite3 "$db" 'create table renamed (id text);'; tc; closed "a changed schema"
th garbage; echo 'not a database' >"$db"; tc; closed "an invalid database file"
th empty; : >"$db"; tc; closed "an empty database file"
th badjson; sqlite3 "$db" "$table insert into orchestration_v2_projection_threads values ('t', 'x', null, null, 'nope');"
tc; closed "an invalid thread payload"
th dangling; ln -s "$work/no-such-file" "$db"; tc; closed "a dangling database link"
if [ "$(id -u)" != 0 ]; then
  th mode; sqlite3 "$db" "$table"; chmod 000 "$db"; tc; closed "a database without read permission"
  th dir; sqlite3 "$db" "$table"; chmod 000 "$home/.t3/userdata"; tc; closed "an unsearchable state directory"
  chmod 700 "$home/.t3/userdata"
fi
home=$work/t3home-absent; mkdir -p "$home"; tc; removable "a standalone host with no database" absent

# ---------- delete_head.sh ----------
dh() { reset; out=$(GH_STUB=delete "$@" bash "$here/delete_head.sh" 7 --repo o/r 2>&1); rc=$?; }
no_mutation() { # no_mutation <label>
  refute "delete_head: no mutating call for $1" "$(cat "$GH_LOG")" '(-X|--method|-f|-F) |DELETE'
}
dh env DH_HEAD=feat-x
check "delete_head: merged feature head is left at its reviewed OID" 0 "$rc" "$out" \
  $'^kept\tfeat-x\tstill at the merged head aaaa1111aaaa1111'
no_mutation "a merged feature head"
echo aaaa1111aaaa1111 >"$work/remote-ref"
dh env DH_HEAD=feat-x DH_REF="$work/remote-ref"
check "delete_head: push after the tip read is not deleted" 0 "$rc" "$out" $'^kept\tfeat-x\t.*aaaa1111aaaa1111'
check "delete_head: the racing writer's commit is still the ref" 0 0 "$(cat "$work/remote-ref")" '^bbbb2222bbbb2222$'
no_mutation "a racing push"
dh env DH_HEAD=feat-x DH_REF="$work/remote-ref"
check "delete_head: the next read reports the moved tip" 0 "$rc" "$out" $'^ask\tfeat-x\ttip moved'
dh env DH_HEAD=feat-x DH_OPEN=oops
check "delete_head: unparseable open-PR count fails" 2 "$rc" "$out" 'cannot list open PRs'
dh env DH_HEAD=feat-x DH_TIP=null
check "delete_head: unparseable tip fails" 2 "$rc" "$out" 'cannot read refs/heads/feat-x'
for head in dev develop staging main release/2.0; do
  dh env DH_HEAD=$head
  check "delete_head: long-lived $head kept" 0 "$rc" "$out" $'^kept\t'"$head"$'\t'
  no_mutation "$head"
done
dh env DH_HEAD=trunk DH_DEFAULT=trunk
check "delete_head: default branch kept" 0 "$rc" "$out" $'^kept\ttrunk\tthe repo\'s default branch'
dh env DH_HEAD=feat-base DH_OPEN=2
check "delete_head: base of open PRs kept" 0 "$rc" "$out" $'^kept\tfeat-base\tbase of 2 open'
no_mutation "an open PR's base"
dh env DH_HEAD=feat-x DH_TIP=404
check "delete_head: already-deleted head is done" 0 "$rc" "$out" $'^gone\tfeat-x\talready deleted'
dh env DH_HEAD=dev DH_TIP=404 DH_OID=e888bd4e888bd4
check "delete_head: deleted long-lived head gets a restore command" 0 "$rc" "$out" \
  $'^gone\tdev\t.*restore: gh api -X POST repos/o/r/git/refs -f ref=refs/heads/dev -f sha=e888bd4e888bd4'
dh env DH_HEAD=feat-x DH_TIP=bbbb2222bbbb2222
check "delete_head: moved tip asks" 0 "$rc" "$out" $'^ask\tfeat-x\ttip moved'
no_mutation "a moved tip"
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
# find_running.sh places processes through /proc, so native Darwin gives it no
# process evidence: it lists no process rows yet still exits 0. That output never
# verifies a process is absent; the Darwin checks only record the unsupported case.
# Selected by OS name so a Linux host with an unreadable /proc still fails.
check_process() { # check_process <label> <exit> <output> <linux row regex>
  if [ "$(uname -s)" = Darwin ]; then
    kill -0 "$srv" "$srv2"
    check "$1: Darwin fixtures are running" 0 $? ""
    check "$1: Darwin scan exits 0" 0 "$2" "$3"
    refute "$1: unsupported on Darwin, running process not listed" "$3" '^process'
  else
    check "$1" 0 "$2" "$3" "$4"
  fi
}
out=$(FR_PID=$srv FR_PORT=5173 FR_WORKDIR=$wt FR_PROJECT=frproj bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
check_process "find_running: listening process in the checkout" "$rc" "$out" \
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
check_process "find_running: two pids on one socket both listed" "$rc" "$out" \
  $'^process\t'"$srv2"$'\t5173\t'"$wt"$'\t/bin/sleep 60$'
out=$(FR_PODMAN_WORKDIR=$other bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
check "find_running: an unmatched podman container still succeeds" 0 "$rc" "$out"
refute "find_running: no podman row outside the scan" "$out" 'podman'
out=$(bash "$here/find_running.sh" "$wt" 2>&1); rc=$?
check "find_running: an unlisted listener is no row" 0 "$rc" "$out"
refute "find_running: nothing without a stub row" "$out" '^process'
out=$(bash "$here/find_running.sh" --all "$wt" 2>&1); rc=$?
check_process "find_running: --all lists the non-listening process" "$rc" "$out" \
  $'^process\t'"$srv"$'\t-\t'"$wt"$'\t/bin/sleep 60$'
out=$(bash "$here/find_running.sh" --nope 2>&1); rc=$?
check "find_running: bad option" 1 "$rc" "$out" 'unknown option'
kill "$srv" "$srv2" 2>/dev/null; wait 2>/dev/null
kill "$srv" 2>/dev/null; wait "$srv" 2>/dev/null
[ "$fail" = 0 ] && echo "all passed"
exit "$fail"
