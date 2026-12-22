#!/usr/bin/env bash
# Sorts a repo's local branches and linked worktrees into done and still in use,
# after a PR merge. Fetches with --prune, and the heads of recently merged PRs
# it lacks, and changes nothing else.
#
# Usage: classify.sh [--keep-worktree PATH]... [repo-dir]
#   --keep-worktree  a worktree a thread is bound to; it and its branch stay
# A worktree bound to a thread always stays, with its branch: the one holding the
# caller's working directory, and any that an unarchived T3 thread names as its
# worktreePath in T3's state database. When that database is there but cannot be
# read or queried, every checkout stays, main included. With no database, every
# worktree under ~/.t3/worktrees stays.
#
# Prints tab-separated rows:
#   default   <branch>  <short sha of origin/branch>  gh=<0|1> local=<ahead N, behind M|missing> t3=<ok|absent|unreadable>
#   worktree  <path>    delete|keep         <reason>  <branch or (detached)>
#   branch    <name>    delete|switch|review|keep  <reason>  <worktree path or ->  <full inspected oid>
#   stash     <ref>     keep                <reason>
#
# delete on a branch row means finished. No Git command both requires the
# inspected OID and refuses a checked-out branch, so the caller reports the
# branch and leaves it.
# switch: the branch is done, but the main checkout has it checked out. Switch
# that checkout to the default branch.
# review: the branch stays, but every one of its commits has a subject that
# also appears on the default branch, so it may have been squash- or
# rebase-merged under new hashes. A person decides; nothing deletes it.
#
# gh=1 means the origin's GitHub repo answered and every page of its open PRs was
# read. A local path or a known non-GitHub forge is classified from Git alone.
# Any other origin without that evidence keeps every branch and checkout.
# A main checkout that is bound to a thread gets no switch.
set -euo pipefail

canon() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }
keep_wts=
while [ "$#" -gt 0 ]; do
  case $1 in
    --keep-worktree) keep_wts+="$(canon "$2")"$'\n'; shift 2 ;;
    -*) echo "classify.sh: unknown option $1" >&2; exit 1 ;;
    *) break ;;
  esac
done
caller_wt=$(git rev-parse --show-toplevel 2>/dev/null || true)
[ -n "$caller_wt" ] && caller_wt=$(canon "$caller_wt")
t3_root=$(canon "$HOME/.t3/worktrees")
t3_db=$HOME/.t3/userdata/statev2.sqlite

dir=$(git -C "${1:-.}" rev-parse --show-toplevel)
g() { git -C "$dir" "$@"; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sep=$'\x1f'

# Prints "<host> <path>" for a network remote URL, or fails for a local one.
url_parts() {
  local u=$1 h p
  case $u in
    file://*) return 1 ;;
    *://*)
      u=${u#*://}; h=${u%%/*}; p=${u#*/}; h=${h##*@}; h=${h%%:*}
      case ${1%%://*} in *ssh) h=$(ssh_host "$h") ;; esac ;;
    *:*)
      h=${u%%:*}; case $h in */*) return 1 ;; esac
      p=${u#*:}; h=$(ssh_host "${h##*@}") ;;
    *) return 1 ;;
  esac
  case $h in ssh.github.com | www.github.com) h=github.com ;; esac
  p=${p#/}; p=${p%/}; p=${p%.git}
  printf '%s %s\n' "$h" "$p"
}
# The real host behind an SSH config alias.
ssh_host() {
  local real=''
  case $1 in
    github.com | gitlab.com | bitbucket.org | codeberg.org) ;;
    *) real=$(ssh -G -- "$1" 2>/dev/null | awk '$1 == "hostname" { print $2; exit }') || real='' ;;
  esac
  printf '%s\n' "${real:-$1}"
}

# get-url applies insteadOf, so it can turn a GitHub remote into a mirror path,
# or a short alias into a GitHub URL. Either form naming github.com counts.
fetch_url=$(g remote get-url origin)
raw_url=$(g config --get remote.origin.url)
host='' slug=''
if parts=$(url_parts "$fetch_url") || parts=$(url_parts "$raw_url"); then read -r host slug <<<"$parts"; fi
if [ "$host" != github.com ] && parts=$(url_parts "$raw_url") && [ "${parts%% *}" = github.com ]; then
  read -r host slug <<<"$parts"
fi
case $host in
  gitlab.com | bitbucket.org | codeberg.org | git.sr.ht | dev.azure.com | ssh.dev.azure.com | *.visualstudio.com) host='' ;;
esac

# Every PR's base must be a branch name Git accepts. Control characters are
# refused first, since they would split or truncate a name once it is a line.
# The rest is Git's own ref check, run once: aborting the transaction means no
# ref is locked or written.
read_open_bases() {
  jq -es 'length > 0 and all(.[]; type == "array" and all(.[]; .base.ref |
    type == "string" and length > 0 and all(explode[]; . > 32 and . != 127)))' \
    "$tmp/open_pages" >/dev/null 2>&1 &&
    jq -r '.[].base.ref' "$tmp/open_pages" | sort -u >"$tmp/open_bases" &&
    { echo start; sed 's|^|verify refs/heads/|' "$tmp/open_bases"; echo abort; } |
      g update-ref --stdin >/dev/null 2>&1
}

# Every gh call names the repo, so GH_REPO or a fork's default cannot redirect it.
gh_ok=0 unknown=0
: >"$tmp/open_bases"
if [ -n "$host" ]; then
  gh_repo=$host/$slug
  if [[ $slug =~ ^[^/]+/[^/]+$ ]] &&
     (cd "$dir" && gh repo view "$gh_repo" --json name >/dev/null 2>&1) &&
     (cd "$dir" && gh api --hostname "$host" --paginate "repos/$slug/pulls?state=open&per_page=100" \
        >"$tmp/open_pages" 2>/dev/null) &&
     read_open_bases; then
    gh_ok=1
  else
    : >"$tmp/open_bases"
    unknown=1
  fi
fi

g fetch --prune --quiet origin
def=$(g symbolic-ref --quiet --short refs/remotes/origin/HEAD || true)
def=${def#origin/}
if [ -z "$def" ] && [ "$gh_ok" = 1 ]; then
  def=$(cd "$dir" && gh repo view "$gh_repo" --json defaultBranchRef -q .defaultBranchRef.name)
fi
def=${def:-main}
base=origin/$def
base_tree=$(g rev-parse "$base^{tree}")
base_tip=$(g rev-parse "$base")
local_state=missing
if g rev-parse --verify --quiet "refs/heads/$def" >/dev/null; then
  read -r ahead behind < <(g rev-list --left-right --count "$def...$base")
  local_state="ahead $ahead, behind $behind"
fi
: >"$tmp/merged_prs"
if [ "$gh_ok" = 1 ]; then
  (cd "$dir" && gh pr list -R "$gh_repo" --state merged --limit 50 --json number,headRefOid,mergeCommit \
    -q '.[] | select(.mergeCommit != null) | "\(.number) \(.headRefOid) \(.mergeCommit.oid)"' \
    >"$tmp/merged_prs" 2>/dev/null) || : >"$tmp/merged_prs"
fi

# Prints why a branch is long-lived (a deploy or release line), or fails.
long_lived() {
  case $1 in
    dev | develop | development | stage | staging | main | master | release/*)
      echo "long-lived branch name"; return ;;
  esac
  if grep -qxF -- "$1" "$tmp/open_bases"; then echo "base of an open PR"; return; fi
  return 1
}

have() { g cat-file -e "$1^{commit}" 2>/dev/null; }
patch_ids() {
  g -c color.ui=never log -p --no-ext-diff --format='commit %H' "$@" | g patch-id --stable | cut -d ' ' -f 1
}

# Writes the patch-ids of a merged PR's own commits to $tmp/pr-<n>.ids, or
# fails. The PR counts only when its merge commit is in $base and has the PR
# head's tree, so the squash dropped nothing the head carried.
pr_ids() {
  local n=$1 head=$2 mc=$3 f=$tmp/pr-$1
  [ -e "$f.bad" ] && return 1
  [ -e "$f.ids" ] && return 0
  if { have "$head" ||
       { g fetch --quiet origin "$head" </dev/null 2>/dev/null && have "$head"; } ||
       { g fetch --quiet origin "refs/pull/$n/head" </dev/null 2>/dev/null && have "$head"; }; } &&
     have "$mc" && g merge-base --is-ancestor "$mc" "$base" &&
     [ "$(g rev-parse "$head^{tree}")" = "$(g rev-parse "$mc^{tree}")" ] &&
     g rev-parse --verify --quiet "$mc^1" >/dev/null; then
    patch_ids "$mc^1..$head" >"$f.ids"
  else
    touch "$f.bad"; return 1
  fi
}

# A batch PR is built by cherry-picking local sub-branches and then
# squash-merged, so a sub-branch's commits never reach $base by hash. It is
# absorbed when every one of its commits has the patch-id of a commit on one
# merged PR's head.
absorbed_reason() {
  local tip=$1 n ids num head mc
  [ -s "$tmp/merged_prs" ] || return 1
  n=$(g rev-list --count "$base..$tip")
  [ "$n" -gt 0 ] && [ "$(g rev-list --count --merges "$base..$tip")" = 0 ] || return 1
  ids=$(patch_ids "$base..$tip")
  [ "$(grep -c . <<<"$ids")" = "$n" ] || return 1
  while read -r num head mc; do
    pr_ids "$num" "$head" "$mc" || continue
    if ! grep -qvxFf "$tmp/pr-$num.ids" <<<"$ids"; then
      echo "absorbed into PR #$num"; return
    fi
  done <"$tmp/merged_prs"
  return 1
}

# Prints why a branch is done, or fails. Squash merges leave the branch's own
# commits outside $base, so "done" means GitHub merged this exact tip, or the
# branch's changes are already in $base. Content alone is not enough: a branch
# with commits whose changes merge into $base as a no-op needs a merged PR or
# an upstream the remote deleted. A branch whose tip $base has moved past (an
# ancestor of $base, but not its tip) needs no evidence: nothing on it is new.
# A branch at $base's tip may be just cut for new work, so it stays, unless
# the Agent tool's worktree isolation left it. A sub-branch absorbed into a
# squash-merged batch PR also needs no evidence.
done_reason() {
  local b=$1 tip=$2 track=$3 wt=$4 pr='' evidence='' t
  if [ "$gh_ok" = 1 ]; then
    pr=$(cd "$dir" && gh pr list -R "$gh_repo" --head "$b" --state merged --json number,headRefOid \
      -q "map(select(.headRefOid == \"$tip\"))[0].number // empty" 2>/dev/null) || pr=''
    if [ -n "$pr" ]; then echo "PR #$pr merged this exact tip"; return; fi
    pr=$(cd "$dir" && gh pr list -R "$gh_repo" --head "$b" --state merged --json number \
      -q '.[0].number // empty' 2>/dev/null) || pr=''
  fi
  if [ -n "$pr" ]; then evidence="PR #$pr merged"
  elif [ "$track" = "[gone]" ]; then evidence="upstream deleted"
  fi
  if [ -n "$evidence" ]; then
    if g merge-base --is-ancestor "$tip" "$base"; then
      echo "$evidence, commits in $base"; return
    fi
    if t=$(g merge-tree --write-tree "$base" "$tip" 2>/dev/null) && [ "$t" = "$base_tree" ]; then
      echo "$evidence, changes already in $base"; return
    fi
  fi
  case $b in
    worktree-agent-*)
      if [ -z "$wt" ] && g merge-base --is-ancestor "$tip" "$base"; then
        echo "harness branch at an ancestor of $def, no worktree"; return
      fi ;;
  esac
  if [ "$tip" != "$base_tip" ] && g merge-base --is-ancestor "$tip" "$base"; then
    echo "merged (ancestor of $def, which has moved past it)"; return
  fi
  absorbed_reason "$tip"
}

# Prints the matching commits when every commit on the branch has a subject
# identical to one on $base in the last 90 days, or fails. A match by subject
# is not proof of a merge, so the caller flags the branch for review.
subject_reason() {
  local tip=$1 s sha shas=''
  [ "$(g rev-list --count "$base..$tip")" -gt 0 ] || return 1
  [ -e "$tmp/base_subjects" ] ||
    g log --since='90 days ago' --no-merges --format="%h$sep%s" "$base" >"$tmp/base_subjects"
  while IFS= read -r s; do
    sha=$(awk -F "$sep" -v s="$s" '$2 == s { print $1; exit }' "$tmp/base_subjects")
    [ -n "$sha" ] || return 1
    case " $shas " in *" $sha "*) ;; *) shas="${shas:+$shas }$sha" ;; esac
  done < <(g log --format=%s "$base..$tip")
  echo "every commit's subject is on $def (as $shas); may be squash- or rebase-merged, check before deleting"
}

keep_reason() {
  local tip=$1 track=$2 n
  n=$(g rev-list --count "$base..$tip")
  if [ "$n" = 0 ]; then
    echo "at the tip of $base with no commits of its own; may be new work"
  elif [ "$track" = "[gone]" ]; then
    echo "upstream deleted, but $n commits are not in $base"
  else
    echo "$n commits not in $base${track:+ $track}"
  fi
}

# Pass 1: verdict per branch from its commits alone.
fmt="%(refname:short)%1f%(objectname)%1f%(worktreepath)%1f%(upstream:track)"
g for-each-ref --format="$fmt" refs/heads | while IFS=$sep read -r b tip wt track; do
  [ "$b" = "$def" ] && continue
  if reason=$(long_lived "$b"); then v=keep
  elif reason=$(done_reason "$b" "$tip" "$track" "$wt"); then
    v=delete
    if [ "$unknown" = 1 ]; then
      v=keep; reason="done ($reason), but open PR bases could not be read from GitHub"
    fi
  elif reason=$(subject_reason "$tip"); then v=review
  else v=keep; reason=$(keep_reason "$tip" "$track")
  fi
  printf '%s\n' "$b$sep$tip$sep$v$sep$reason$sep${wt:--}" >>"$tmp/branches"
done
touch "$tmp/branches" "$tmp/held"

# Pass 2: worktrees. A done branch stays when its checkout still holds work, or
# when it is locked, since another session may be using it.
g worktree list --porcelain | awk -v OFS="$sep" '
  /^worktree /  { if (p != "") print p, b, l, x; p = substr($0, 10); b = "(detached)"; l = ""; x = "" }
  /^branch /    { b = substr($0, 8); sub("^refs/heads/", "", b) }
  /^locked/     { l = "locked" }
  /^prunable/   { x = "prunable" }
  END           { if (p != "") print p, b, l, x }' >"$tmp/worktrees"

main_wt=$(head -n 1 "$tmp/worktrees" | cut -d "$sep" -f 1)
main_br=$(head -n 1 "$tmp/worktrees" | cut -d "$sep" -f 2)
# Prints a checkout's changes; fails when its status cannot be read.
changes() { git -C "$1" status --porcelain --untracked-files=normal 2>/dev/null; }
verdict_of() { awk -F "$sep" -v b="$1" '$1 == b { print $3 }' "$tmp/branches"; }

# A thread whose worktree is removed cannot run again, so bound ones stay.
t3_state=absent
if [ -r "$t3_db" ] && command -v sqlite3 >/dev/null &&
   sqlite3 -cmd '.timeout 5000' -separator "$sep" "file:$t3_db?mode=ro" \
     "select json_extract(payload_json, '\$.worktreePath'),
             replace(replace(title, char(9), ' '), char(10), ' '),
             json_extract(payload_json, '\$.lineage.parentThreadId')
      from orchestration_v2_projection_threads
      where archived_at is null and deleted_at is null
        and json_extract(payload_json, '\$.worktreePath') is not null" >"$tmp/t3_bound" 2>/dev/null; then
  t3_state=ok
  # T3 may store a symlinked path; Git reports the physical one. Keep the stored
  # form too, which is all a missing directory can match.
  while IFS=$sep read -r path title parent; do
    printf '%s\n' "$path$sep$title$sep$parent$sep$(canon "$path")"
  done <"$tmp/t3_bound" >"$tmp/t3_paths"
elif [ -e "$t3_db" ] || [ -L "$t3_db" ]; then
  t3_state=unreadable
else
  # An unsearchable parent hides the database, which is not the same as none.
  for d in "$HOME/.t3" "$HOME/.t3/userdata"; do
    if [ -d "$d" ] && [ ! -x "$d" ]; then t3_state=unreadable; fi
  done
fi
printf 'default\t%s\t%s\tgh=%s local=%s t3=%s\n' "$def" "$(g rev-parse --short "$base")" "$gh_ok" "$local_state" "$t3_state"
# Names every unarchived T3 thread bound to a worktree, since archiving a
# parent thread leaves its subagent threads bound to the same worktree.
t3_threads() {
  awk -F "$sep" -v p="$1" -v q="$2" '
    $4 == p || $1 == q {
      n++; t = substr($2, 1, 40); if (t == "") t = "untitled"
      if (n <= 3) ts = ts (n > 1 ? ", " : "") "\"" t "\""
      if ($3 != "" && !seen[$3]++) ps = ps (ps == "" ? "" : ", ") $3
    }
    END {
      if (!n) exit
      pre = ps == "" ? "" : "subagents of " ps "; "
      if (n == 1) { print "T3 " ts " (" pre "archive it to free this worktree)"; exit }
      print "T3, " n " unarchived threads: " ts (n > 3 ? " (+" n - 3 " more)" : "") \
        "; " pre "archive all " n " to free this worktree"
    }' "$tmp/t3_paths"
}
bound_reason() {
  local c title
  c=$(canon "$1")
  if [ "$c" = "$caller_wt" ]; then echo "bound to a thread: this session runs in it"; return; fi
  if grep -qxF -- "$c" <<<"$keep_wts"; then echo "bound to a thread: --keep-worktree"; return; fi
  if [ "$t3_state" = unreadable ]; then
    echo "possibly bound to a thread: T3's state is there but its bindings could not be read"; return
  fi
  if [ "$t3_state" = ok ]; then
    title=$(t3_threads "$c" "$1")
    if [ -n "$title" ]; then echo "bound to a thread: $title"; return; fi
  else
    case $c/ in "$t3_root"/*) echo "bound to a thread: T3 worktree, and T3's bindings could not be read"; return ;; esac
  fi
  return 1
}

tail -n +2 "$tmp/worktrees" | while IFS=$sep read -r p b l x; do
  if r=$(bound_reason "$p"); then v=keep
  elif [ -n "$x" ]; then v=keep; r="directory is gone; left for review, since git worktree prune is repo-wide"
  elif [ -n "$l" ]; then v=keep; r="locked; another session may own it"
  elif [ "$b" = "(detached)" ]; then v=keep; r="detached HEAD"
  elif [ "$(verdict_of "$b")" != delete ]; then v=keep; r="branch $b is not done"
  elif ! s=$(changes "$p"); then v=keep; r="checkout status could not be read"
  elif [ -n "$s" ]; then v=keep; r="uncommitted changes"
  else v=delete; r="branch $b is done and the checkout is clean"
  fi
  [ "$v" = keep ] && [ "$b" != "(detached)" ] && printf '%s\n' "$b" >>"$tmp/held"
  printf 'worktree\t%s\t%s\t%s\t%s\n' "$p" "$v" "$r" "$b"
done

# Final branch rows, plus a rebase hint for branches stacked on a done one.
held() { grep -qxF -- "$1" "$tmp/held"; }
while IFS=$sep read -r b tip v reason wt; do
  if [ "$v" = delete ]; then
    if [ "$b" = "$main_br" ]; then
      if r=$(bound_reason "$main_wt"); then
        v=keep; reason="done, but the main checkout is $r"
      elif ! s=$(changes "$main_wt"); then
        v=keep; reason="checked out in the main checkout, whose status could not be read"
      elif [ -n "$s" ]; then v=keep; reason="checked out in the main checkout, which has uncommitted changes"
      else v=switch
      fi
    elif held "$b"; then
      v=keep; reason="done, but its worktree is kept"
    fi
  fi
  printf '%s\n' "$b$sep$tip$sep$v$sep$reason$sep$wt" >>"$tmp/final"
done <"$tmp/branches"
touch "$tmp/final"

while IFS=$sep read -r b tip v reason wt; do
  if [ "$v" = keep ]; then
    while IFS=$sep read -r d dtip dv _ _; do
      case $dv in keep | review) continue ;; esac
      if g merge-base --is-ancestor "$dtip" "$tip" && ! g merge-base --is-ancestor "$dtip" "$base"; then
        reason="$reason; built on done branch $d: git rebase --onto $base ${dtip:0:12} $b"
      fi
    done <"$tmp/final"
  fi
  printf 'branch\t%s\t%s\t%s\t%s\t%s\n' "$b" "$v" "$reason" "$wt" "$tip"
done <"$tmp/final"

# Stashes are shared by every worktree; report the ones from done branches.
g stash list --format="%gd$sep%gs" | while IFS=$sep read -r ref subject; do
  while IFS=$sep read -r b _ v _ _; do
    case $v in keep | review) continue ;; esac
    case $subject in
      "WIP on $b:"* | "On $b:"*) printf 'stash\t%s\tkeep\tmade on done branch %s; check before dropping\n' "$ref" "$b" ;;
    esac
  done <"$tmp/final"
done
