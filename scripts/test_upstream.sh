#!/usr/bin/env bash
# Offline test for scripts/upstream: a local repo stands in for GitHub through a pre-seeded cache.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export HOME="$t/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file
export XDG_CACHE_HOME="$t/cache" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

up="$t/up"
mkdir -p "$up/s/clean" "$up/s/merge" "$up/s/clash"
git -C "$up" init -q -b main
printf 'a\nb\nc\nd\ne\n' | tee "$up/s/clean/SKILL.md" "$up/s/merge/SKILL.md" "$up/s/clash/SKILL.md" >/dev/null
git -C "$up" add . && git -C "$up" commit -qm base
base=$(git -C "$up" rev-parse HEAD)

root="$t/repo"
mkdir -p "$root/scripts"
cp "$here/upstream" "$root/scripts/"
for s in clean merge clash; do mkdir -p "$root/skills/$s" && cp "$up/s/$s/SKILL.md" "$root/skills/$s/"; done
printf '{"clean":{"repo":"o/up","path":"s/clean","ref":"%s"},"merge":{"repo":"o/up","path":"s/merge","ref":"%s"},"clash":{"repo":"o/up","path":"s/clash","ref":"%s"}}\n' "$base" "$base" "$base" >"$root/upstreams.json"

printf 'a\nb\nc\nd\nE\n' | tee "$up/s/clean/SKILL.md" "$up/s/merge/SKILL.md" >/dev/null
printf 'a\nupstream b\nc\nd\ne\n' >"$up/s/clash/SKILL.md"
echo new >"$up/s/clean/extra.md"
git -C "$up" add . && git -C "$up" commit -qm change
new=$(git -C "$up" rev-parse HEAD)
mkdir -p "$XDG_CACHE_HOME/skills-upstream"
git clone -q "$up" "$XDG_CACHE_HOME/skills-upstream/o_up"

printf 'fork a\nb\nc\nd\ne\n' >"$root/skills/merge/SKILL.md"
printf 'a\nfork b\nc\nd\ne\n' >"$root/skills/clash/SKILL.md"

"$root/scripts/upstream" check | grep -q '^clash: 1 upstream commit'
out=$("$root/scripts/upstream" pull clean merge clash)
echo "$out"

fail() { echo "FAIL: $*" >&2; exit 1; }
[ "$(cat "$root/skills/clean/SKILL.md")" = "$(printf 'a\nb\nc\nd\nE')" ] || fail "clean did not take upstream"
[ "$(cat "$root/skills/clean/extra.md")" = new ] || fail "new upstream file not added"
[ "$(cat "$root/skills/merge/SKILL.md")" = "$(printf 'fork a\nb\nc\nd\nE')" ] || fail "merge lost a side"
grep -q '^<<<<<<< fork' "$root/skills/clash/SKILL.md" || fail "clash has no conflict markers"
pins=$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["clean"]["ref"], d["merge"]["ref"], d["clash"]["ref"])' "$root/upstreams.json")
[ "$pins" = "$new $new $base" ] || fail "pins wrong: $pins"
"$root/scripts/upstream" pin clash "$new"
"$root/scripts/upstream" check clash | grep -q 'clash: up to date' || fail "pin did not clear clash"

# Failed reads and membership. Local names differ from upstream directory names.
up2="$t/up2"
mkdir -p "$up2/s/multi" "$up2/s/edit" "$up2/s/first"
git -C "$up2" init -q -b main
for f in multi/a.md multi/gone.md multi/blank.md multi/z.md edit/x.md first/SKILL.md; do echo old >"$up2/s/$f"; done
git -C "$up2" add s && git -C "$up2" commit -qm base
base2=$(git -C "$up2" rev-parse HEAD)
for s in multi edit first; do mkdir -p "$root/skills/local-$s" && cp "$up2/s/$s/"* "$root/skills/local-$s/"; done
printf '{"local-multi":{"repo":"o/up2","path":"s/multi","ref":"%s"},"local-edit":{"repo":"o/up2","path":"s/edit","ref":"%s"},"local-first":{"repo":"o/up2","path":"s/first","ref":"%s"}}\n' "$base2" "$base2" "$base2" >"$root/upstreams.json"
for f in multi/a.md multi/z.md first/SKILL.md; do echo new >"$up2/s/$f"; done
rm "$up2/s/multi/gone.md" "$up2/s/edit/x.md"
: >"$up2/s/multi/blank.md"
: >"$up2/s/multi/empty.md"
git -C "$up2" add s && git -C "$up2" commit -qm change
new2=$(git -C "$up2" rev-parse HEAD)
git clone -q "$up2" "$XDG_CACHE_HOME/skills-upstream/o_up2"
echo mine >"$root/skills/local-edit/x.md"

# A git that fails any call carrying $FAIL_ARG as an argument.
mkdir -p "$t/bin"
cat >"$t/bin/git" <<EOF
#!/usr/bin/env bash
for a; do
  [ "\$a" != "\${FAIL_ARG:-}" ] || { echo "injected read failure" >&2; exit 128; }
done
exec "$(command -v git)" "\$@"
EOF
chmod +x "$t/bin/git"

pin_of() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]]["ref"])' "$root/upstreams.json" "$1"; }

# $1: argument to fail; rest: text the error must contain. local-multi and its pin must not change.
expect_read_failure() {
  local arg=$1 err want
  shift
  rm -rf "$t/snap" && cp -R "$root/skills/local-multi" "$t/snap" && cp "$root/upstreams.json" "$t/snap.json"
  if err=$(FAIL_ARG="$arg" PATH="$t/bin:$PATH" "$root/scripts/upstream" pull local-multi 2>&1); then
    fail "read failure of $arg treated as success: $err"
  fi
  diff -r "$t/snap" "$root/skills/local-multi" || fail "read failure of $arg changed files"
  cmp "$t/snap.json" "$root/upstreams.json" || fail "read failure of $arg changed the pin"
  for want in local-multi injected "$@"; do
    [[ $err == *"$want"* ]] || fail "read failure of $arg: error lacks '$want': $err"
  done
}
expect_read_failure "$base2:s/multi/z.md" "$base2" s/multi/z.md
expect_read_failure "$new2:s/multi/z.md" "$new2" s/multi/z.md
expect_read_failure "$base2" "$base2" s/multi
expect_read_failure "$new2" "$new2" s/multi

# A later skill's failure keeps the earlier skill's completed pull.
if FAIL_ARG="$new2:s/multi/z.md" PATH="$t/bin:$PATH" "$root/scripts/upstream" pull local-first local-multi; then
  fail "multi-skill read failure treated as success"
fi
[ "$(cat "$root/skills/local-first/SKILL.md")" = new ] && [ "$(pin_of local-first)" = "$new2" ] || fail "completed skill not kept"
[ "$(cat "$root/skills/local-multi/a.md")" = old ] && [ "$(pin_of local-multi)" = "$base2" ] || fail "failed skill changed"

# Retry succeeds: change, true deletion, emptied file, added empty file.
"$root/scripts/upstream" pull local-multi
m="$root/skills/local-multi"
[ "$(cat "$m/a.md")" = new ] && [ "$(cat "$m/z.md")" = new ] || fail "retry did not take upstream"
[ ! -e "$m/gone.md" ] || fail "upstream deletion not applied"
[ -f "$m/blank.md" ] && [ ! -s "$m/blank.md" ] || fail "emptied file not kept as empty"
[ -f "$m/empty.md" ] && [ ! -s "$m/empty.md" ] || fail "added empty file missing"
[ "$(pin_of local-multi)" = "$new2" ] || fail "retry did not move pin"

# Upstream deletion of a locally edited file is a conflict.
out=$("$root/scripts/upstream" pull local-edit)
[[ $out == *"x.md: one side deleted"* ]] || fail "deletion vs edit not reported: $out"
[ "$(cat "$root/skills/local-edit/x.md")" = mine ] || fail "local edit lost"
[ "$(pin_of local-edit)" = "$base2" ] || fail "conflicted pin moved"
echo PASS
