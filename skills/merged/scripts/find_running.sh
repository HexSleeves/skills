#!/usr/bin/env bash
# Lists the dev servers and containers running out of a repo's checkouts, after a
# PR merges, so finished work stops holding ports and CPU. Reads only: nothing is
# stopped or killed, so a person or agent decides each row.
#
# Usage: find_running.sh [--all] [dir]...
#   --all   also list processes that hold a checkout without listening on a port
# With no dir, every worktree of the repo in the current directory is scanned.
#
# Prints tab-separated rows:
#   process    <pid>  <ports|->  <cwd>  <command>
#   container  <engine>  <id>  <name>  <project|->  <compose|mount>  <path>  <image>  <status>
# A process is listed when its working directory is inside a scanned path and it
# listens on a TCP port (or, with --all, runs at all). A container is listed when
# its compose project's working directory, or a host path it mounts, is inside
# one; <compose> marks a working-directory match, <mount> a bind or volume mount.
# A listener whose owning pid cannot be read, as another user's is not, has no
# pid to place and gets no row. This process and its ancestors are never listed.
set -euo pipefail

canon() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }

all=0
args=()
for a in "$@"; do
  case $a in
    --all) all=1 ;;
    -*) echo "find_running.sh: unknown option $a" >&2; exit 1 ;;
    *) args+=("$a") ;;
  esac
done

paths=()
if [ ${#args[@]} -gt 0 ]; then
  for a in "${args[@]}"; do paths+=("$(canon "$a")"); done
else
  while IFS= read -r p; do
    [ -n "$p" ] && paths+=("$(canon "$p")")
  done < <(git worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
fi
if [ ${#paths[@]} -eq 0 ]; then echo "find_running.sh: no checkout to scan" >&2; exit 1; fi

inside() {
  local dir=$1 root
  for root in "${paths[@]}"; do
    case $dir in "$root" | "$root"/*) return 0 ;; esac
  done
  return 1
}

ppid_of() {
  local line
  line=$(<"/proc/$1/stat") || return 1
  line=${line##*) }
  line=${line%% *}
  case $line in '' | *[!0-9]*) return 1 ;; esac
  printf '%s\n' "$line"
}

declare -A mine=()
p=$$
while [ -n "$p" ] && [ "$p" != 0 ] && [ -z "${mine[$p]:-}" ]; do
  mine[$p]=1
  p=$(ppid_of "$p") || break
done

declare -A ports=()
if command -v ss >/dev/null 2>&1; then
  while IFS=$'\t' read -r pid port; do
    [ -n "$pid" ] || continue
    ports[$pid]="${ports[$pid]:-}${ports[$pid]:+,}$port"
  done < <(ss -ltnpH 2>/dev/null | awk '{
      port = $4; sub(/.*:/, "", port)
      rest = $0
      while (match(rest, /pid=[0-9]+/)) {
        print substr(rest, RSTART + 4, RLENGTH - 4) "\t" port
        rest = substr(rest, RSTART + RLENGTH)
      }
    }')
fi

emit_process() {
  local pid=$1 cwd cmd
  [ -n "${mine[$pid]:-}" ] && return 0
  [ -r "/proc/$pid/cwd" ] || return 0
  cwd=$(readlink -f "/proc/$pid/cwd" 2>/dev/null) || return 0
  [ -n "$cwd" ] && inside "$cwd" || return 0
  cmd=$(tr '\0\t' '  ' <"/proc/$pid/cmdline" 2>/dev/null | cut -c1-120) || return 0
  printf 'process\t%s\t%s\t%s\t%s\n' "$pid" "${ports[$pid]:--}" "$cwd" "${cmd% }"
}

for pid in "${!ports[@]}"; do emit_process "$pid"; done
if [ "$all" = 1 ]; then
  for d in /proc/[0-9]*; do
    pid=${d#/proc/}
    [ -n "${ports[$pid]:-}" ] && continue
    emit_process "$pid"
  done
fi

# shellcheck disable=SC2016 # Go templates, not shell expansion
fields_fmt='{{.Name}}|{{.Config.Image}}|{{.State.Status}}|{{if .Config.Labels}}{{index .Config.Labels "com.docker.compose.project"}}{{end}}|{{if .Config.Labels}}{{index .Config.Labels "com.docker.compose.project.working_dir"}}{{end}}'
# shellcheck disable=SC2016
mounts_fmt='{{range .Mounts}}{{println .Source}}{{end}}'

for engine in docker podman; do
  command -v "$engine" >/dev/null 2>&1 || continue
  "$engine" ps -q >/dev/null 2>&1 || continue
  for id in $("$engine" ps -q 2>/dev/null); do
    row=$("$engine" inspect --format "$fields_fmt" "$id" 2>/dev/null) || continue
    IFS='|' read -r name image status project workdir <<<"$row"
    name=${name#/}
    hit=
    via=
    if [ -n "$workdir" ] && [ -e "$workdir" ]; then
      root=$(canon "$workdir")
      if inside "$root"; then hit=$root via=compose; fi
    fi
    if [ -z "$hit" ]; then
      while IFS= read -r src; do
        case $src in /*) ;; *) continue ;; esac
        [ -e "$src" ] || continue
        root=$(canon "$src")
        if inside "$root"; then hit=$root via=mount; break; fi
      done < <("$engine" inspect --format "$mounts_fmt" "$id" 2>/dev/null || true)
    fi
    if [ -n "$hit" ]; then
      printf 'container\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$engine" "${id:0:12}" "$name" "${project:--}" "$via" "$hit" "$image" "$status"
    fi
  done
done