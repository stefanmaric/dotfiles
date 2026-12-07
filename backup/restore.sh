#!/bin/sh
# Put a merged history snapshot (from merge.sh) in place on this machine.
# Run with Claude Code and OpenCode closed:  sh history/restore.sh
# Paths in the snapshot are first rewritten for this home, inside the snapshot itself.
# Then anything already at a destination is moved aside as <name>.pre-restore-<timestamp>,
# except that commands run since the reinstall stay in fish and atuin history.
set -eu

src=$(cd "$(dirname "$0")" && pwd)
canon=$(cat "$src/home")
stamp=$(date +%Y%m%d-%H%M%S)

die() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }
# sq TEXT: TEXT escaped for a single-quoted SQL string.
sq() { printf '%s' "$1" | sed "s/'/''/g"; }

command -v sqlite3 >/dev/null || die "sqlite3 is needed"
if pgrep -x 'claude|claude\.exe|opencode|opencode\.exe' >/dev/null; then
  die "close Claude Code and OpenCode first"
fi
for p in "$src"/claude-*; do
  [ -d "$p" ] || continue
  settings="$HOME/.${p##*/}/settings.json"
  [ -f "$settings" ] || die "write $settings with cleanupPeriodDays first (see README.md)"
  days=$(sqlite3 :memory: "select coalesce(json_extract(readfile('$(sq "$settings")'), '\$.cleanupPeriodDays'), 0);")
  [ "$days" -ge 3650 ] 2>/dev/null ||
    die "$settings needs cleanupPeriodDays of at least 3650, or Claude Code deletes old transcripts"
done
case "$(uname)" in
  Darwin) nu="$HOME/Library/Application Support/nushell" ;;
  *) nu="$HOME/.config/nushell" ;;
esac
if [ -d "$HOME/.atuin/data" ]; then atuin="$HOME/.atuin/data"; else atuin="$HOME/.local/share/atuin"; fi

# rewrite FILE SED-EXPR: edits FILE in place with any sed.
rewrite() {
  sed "$2" "$1" > "$1.tmp"
  cat "$1.tmp" > "$1"
  rm "$1.tmp"
}

# home_sql TABLE COLUMN: SQL that rewrites COLUMN paths under the snapshot's home to this one.
home_sql() {
  echo "update or ignore $1 set $2 = '$(sq "$HOME")' || substr($2, length('$(sq "$canon")') + 1)
    where $2 = '$(sq "$canon")' or substr($2, 1, length('$(sq "$canon")') + 1) = '$(sq "$canon")/';"
}

if [ "$HOME" != "$canon" ]; then
  step "Rewriting $canon paths to $HOME in the snapshot"
  from=$(printf '%s' "$canon" | sed 's/[^a-zA-Z0-9]/-/g')
  to=$(printf '%s' "$HOME" | sed 's/[^a-zA-Z0-9]/-/g')
  for dir in "$src"/claude-*; do
    [ -d "$dir" ] || continue
    if [ -d "$dir/projects" ]; then
      for d in "$dir/projects/$from" "$dir/projects/$from"-*; do
        [ -e "$d" ] || continue
        b=${d##*/}
        mv "$d" "$dir/projects/$to${b#"$from"}"
      done
      find "$dir/projects" -name '*.jsonl' > "$src/files"
      while IFS= read -r f; do
        rewrite "$f" "s#\"cwd\":\"$canon\([/\"]\)#\"cwd\":\"$HOME\1#g"
      done < "$src/files"
      if grep -rlq --include="*.jsonl" "\"cwd\":\"${canon}[/\"]" "$dir/projects"; then die "$dir still has $canon paths"; fi
    fi
    if [ -f "$dir/history.jsonl" ]; then
      rewrite "$dir/history.jsonl" "s#\"project\":\"$canon\([/\"]\)#\"project\":\"$HOME\1#g"
    fi
    for sub in jobs tasks; do
      [ -d "$dir/$sub" ] || continue
      find "$dir/$sub" -type f > "$src/files"
      while IFS= read -r f; do
        rewrite "$f" "s#$canon\([/\"]\)#$HOME\1#g"
      done < "$src/files"
    done
  done
  rm -f "$src/files"

  home_sql history cwd | sqlite3 -bail "$src/atuin/history.db"
  {
    for tc in session:directory session_v2:directory project:worktree worktree:directory project_directory:directory; do
      home_sql "${tc%:*}" "${tc#*:}"
    done
    for k in cwd root; do
      echo "update message set data = json_set(data, '\$.path.$k',
          '$(sq "$HOME")' || substr(json_extract(data, '\$.path.$k'), length('$(sq "$canon")') + 1))
        where json_extract(data, '\$.path.$k') = '$(sq "$canon")'
           or substr(json_extract(data, '\$.path.$k'), 1, length('$(sq "$canon")') + 1) = '$(sq "$canon")/';"
    done
  } | sqlite3 -bail "$src/opencode/opencode.db"
  echo "$HOME" > "$src/home"
  canon=$HOME
fi

# Commands run since the reinstall go into the snapshot's atuin history before it's placed.
if [ -f "$atuin/history.db" ]; then
  step "Adding this machine's newer atuin commands"
  cols=$(sqlite3 -bail "$src/atuin/history.db" "attach '$(sq "$atuin/history.db")' as n;
    select group_concat('\"' || name || '\"', ', ') from pragma_table_info('history')
    where name in (select name from pragma_table_info('history', 'n'));")
  sqlite3 -bail "$src/atuin/history.db" "attach '$(sq "$atuin/history.db")' as n;
    insert or ignore into main.history ($cols) select $cols from n.history;
    select '    ' || changes() || ' added';"
fi

for db in "$src/atuin/history.db" "$src/opencode/opencode.db"; do
  [ "$(sqlite3 "$db" 'pragma quick_check;')" = ok ] || die "$db failed its integrity check"
done

# aside PATH: moves PATH out of the way, with a SQLite database's -wal and -shm files
# folded in first, so the moved copy is complete on its own.
aside() {
  if [ -e "$1-wal" ]; then sqlite3 -bail "$1" 'pragma wal_checkpoint(truncate);' > /dev/null; fi
  for f in "$1" "$1-wal" "$1-shm"; do
    if [ -e "$f" ]; then
      mv "$f" "$f.pre-restore-$stamp"
      echo "    moved aside $f"
    fi
  done
}

# place REL DEST: copies the snapshot's REL to DEST, moving DEST aside first.
place() {
  [ -e "$src/$1" ] || return 0
  aside "$2"
  mkdir -p "$(dirname "$2")"
  cp -Rp "$src/$1" "$2"
}

step "Shell histories"
fish="$HOME/.local/share/fish/fish_history"
if [ -e "$fish" ]; then
  # entries not in the snapshot (run since the reinstall) go after it, so they stay the newest
  mkdir -p "$src/tmp"
  cp "$src/shell/fish_history" "$src/tmp/fish_history"
  LC_ALL=C awk '
    function flush() { if (b != "") { if (first) seen[b] = 1; else if (!(b in seen)) printf "%s", b }; b = "" }
    FNR == 1 { flush(); first = NR == 1 }
    /^- cmd: / { flush() }
    { b = b $0 "\n" }
    END { flush() }' "$src/shell/fish_history" "$fish" >> "$src/tmp/fish_history"
  aside "$fish"
  mv "$src/tmp/fish_history" "$fish"
  rmdir "$src/tmp"
else
  place shell/fish_history "$fish"
fi
for f in bash_history zsh_history python_history node_repl_history sqlite_history zsh_sessions; do
  place "shell/$f" "$HOME/.$f"
done
place shell/elvish/db.bolt "$HOME/.local/state/elvish/db.bolt"
place shell/nushell/history.sqlite3 "$nu/history.sqlite3"
place shell/nushell/history.txt "$nu/history.txt"

step "atuin"
place atuin/history.db "$atuin/history.db"

step "OpenCode"
place opencode/opencode.db "$HOME/.local/share/opencode/opencode.db"

for p in "$src"/claude-*; do
  [ -d "$p" ] || continue
  step "Claude Code ${p##*/claude-}"
  for item in projects history.jsonl file-history paste-cache uploads jobs tasks; do
    place "${p##*/}/$item" "$HOME/.${p##*/}/$item"
  done
done

step "Done. Open a new terminal so shells load the restored history."
