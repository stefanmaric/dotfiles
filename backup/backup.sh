#!/bin/sh
# Back up this machine's home to DEST/<timestamp>/: one tar per area, a .files list per tar,
# SHA256SUMS, and these scripts. Run with Claude Code and OpenCode closed:
#   sh backup.sh [--allow-dirty] DEST
# Archives store paths relative to /, so restore with: cd / && tar -xpf <archive>
set -eu

allow_dirty=false
if [ "${1-}" = --allow-dirty ]; then
  allow_dirty=true
  shift
fi
[ $# -eq 1 ] || { echo "usage: sh backup.sh [--allow-dirty] DEST" >&2; exit 2; }

die() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }

here=$(cd "$(dirname "$0")" && pwd)
[ -d "$1" ] || die "$1 is not a folder; is the share mounted?"
dest=$(cd "$1" && pwd)
run="$dest/$(date +%Y%m%d-%H%M%S)"
h=${HOME#/}
case "$(uname)" in
  Darwin) nushell="Library/Application Support/nushell" ;;
  *) nushell=.config/nushell ;;
esac
if tar --version 2>/dev/null | grep -q GNU; then
  gnu_tar=true
else
  gnu_tar=false
fi
if command -v sha256sum >/dev/null; then sha=sha256sum; else sha="shasum -a 256"; fi
command -v sqlite3 >/dev/null || die "sqlite3 is needed"

# --- Preflight -------------------------------------------------------------

step "Checking apps are closed"
if pgrep -x 'claude|claude\.exe|opencode|opencode\.exe' >/dev/null; then
  die "close Claude Code and OpenCode first"
fi

if [ -d "$HOME/Code" ]; then
  step "Checking ~/Code for local-only work"
  unsaved=$(find "$HOME/Code" -maxdepth 3 -name .git | while IFS= read -r git; do
    r=${git%/.git}
    if [ -z "$(git -C "$r" remote)" ] ||
      [ -n "$(git -C "$r" status --porcelain 2>&1)" ] ||
      [ -n "$(git -C "$r" log HEAD --branches --not --remotes --oneline 2>&1)" ] ||
      [ -n "$(git -C "$r" stash list 2>&1)" ]; then
      echo "    ${r#"$HOME"/}"
    fi
  done)
  if [ -n "$unsaved" ]; then
    echo "Repos with local-only work (dirty, unpushed, stashed or no remote):"
    echo "$unsaved"
    [ "$allow_dirty" = true ] || die "push or list them in ~/.config/backup/extra, or pass --allow-dirty"
  fi
fi

extra="$HOME/.config/backup/extra"
if [ -f "$extra" ]; then
  while IFS= read -r p || [ -n "$p" ]; do
    case "$p" in '' | '#'*) continue ;; esac
    [ -e "$HOME/$p" ] || die "$extra lists $p, which does not exist"
  done < "$extra"
fi

# --- Helpers ---------------------------------------------------------------

# paths PATH...: every existing PATH under home, recursively, relative to /.
paths() {
  for p in "$@"; do
    if [ -e "$HOME/$p" ] || [ -L "$HOME/$p" ]; then
      (cd / && find "$h/$p")
    fi
  done
}

# archive NAME ROOT [EXCLUDE]: tars the ROOT-relative paths in $list, minus those matching
# the EXCLUDE regex, then checks the archive holds as many entries as the list.
archive() {
  step "Archiving $1"
  if [ -n "${3-}" ]; then
    grep -Ev "$3" "$list" > "$list.kept" || [ $? -eq 1 ]
    mv "$list.kept" "$list"
  fi
  LC_ALL=C sort "$list" > "$run/$1.files"
  if [ "$gnu_tar" = true ]; then
    (cd "$2" && tar -cf "$run/$1.tar" --no-recursion --verbatim-files-from --no-unquote -T "$run/$1.files")
  else
    # macOS extras (xattrs such as a download's source URL, ACLs) can exceed what tar reads back
    (cd "$2" && tar -cf "$run/$1.tar" --no-recursion --no-mac-metadata --no-xattrs --no-acls -T "$run/$1.files")
  fi
  listed=$(wc -l < "$run/$1.files")
  tar -tf "$run/$1.tar" > "$list"
  stored=$(wc -l < "$list")
  [ "$listed" -eq "$stored" ] || die "$1.tar holds $stored entries, $1.files lists $listed"
  echo "    $((listed)) entries, $(du -h "$run/$1.tar" | cut -f1)"
}

# --- Archives --------------------------------------------------------------

need=$(cd / && du -sk "$h/Downloads" "$h/Pictures" "$h/.local/share/opencode" "$h/.claude-personal" "$h/.claude-work" 2>/dev/null |
  awk '{ s += $1 } END { print s + 0 }')
avail=$(df -Pk "$dest" | awk 'NR == 2 { print $4 }')
[ "$avail" -gt $((need + 1048576)) ] || die "not enough space in $dest"

mkdir "$run"
echo "Backing up to $run"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

# SQLite databases get consistent copies; the other archives leave them out.
step "Copying databases"
for p in .atuin/data/history.db .atuin/data/records.db .atuin/data/meta.db \
  .local/share/atuin/history.db .local/share/atuin/records.db .local/share/atuin/meta.db \
  .local/share/opencode/opencode.db "$nushell/history.sqlite3"; do
  [ -f "$HOME/$p" ] || continue
  mkdir -p "$stage/$h/$(dirname "$p")"
  sqlite3 "$HOME/$p" "vacuum into '$stage/$h/$p'"
  check=$(sqlite3 "$stage/$h/$p" 'pragma integrity_check;')
  echo "    $p: $check"
  [ "$check" = ok ] || die "$p failed its integrity check"
done
list="$stage/list"
(cd "$stage" && find "$h" -type f) > "$list"
archive databases "$stage"

paths .bash_history .zsh_history .zsh_sessions .python_history .node_repl_history .sqlite_history \
  .local/share/fish/fish_history .local/state/elvish .config/fish .ssh \
  .atuin .local/share/atuin .config/atuin "$nushell" > "$list"
archive shell / "^$h/(\\.atuin/data|\\.local/share/atuin)/(history|records|meta)\\.db(-wal|-shm|-journal)?\$|^$h/$nushell/history\\.sqlite3(-wal|-shm|-journal)?\$"

paths .local/share/opencode .config/opencode > "$list"
archive opencode / "^$h/\\.local/share/opencode/opencode\\.db(-wal|-shm|-journal)?\$|^$h/\\.config/opencode/(node_modules(/|\$)|service\\.json\$|daemon\\.env\$)"

{
  paths Pictures .agents/.skill-lock.json
  if [ -f "$extra" ]; then
    while IFS= read -r p || [ -n "$p" ]; do
      case "$p" in '' | '#'*) ;; *) paths "$p" ;; esac
    done < "$extra"
  fi
} > "$list"
archive personal /

paths Downloads > "$list"
archive downloads /

# Last, so the final session before closing Claude Code is in.
for profile in .claude-personal .claude-work; do
  paths "$profile/projects" "$profile/history.jsonl" "$profile/file-history" "$profile/paste-cache" \
    "$profile/uploads" "$profile/jobs" "$profile/tasks"
done > "$list"
archive claude /

cp "$here/README.md" "$here/backup.sh" "$here/merge.sh" "$here/restore.sh" "$run/"

step "Writing SHA256SUMS"
(cd "$run" && $sha ./*.tar > SHA256SUMS && cat SHA256SUMS)

step "Done: $run"
