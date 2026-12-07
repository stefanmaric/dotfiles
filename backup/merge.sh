#!/bin/sh
# Merge the shell, atuin, Claude Code and OpenCode history of several backups into one
# snapshot that restore.sh puts in place on any machine:
#   sh merge.sh OUT INPUT...
# Each INPUT is a folder with backup archives extracted into it (cd INPUT && tar -xf ...),
# so it holds Users/<name> or home/<name>. Later inputs win ties, so list the newest last.
# Home paths are stored as /home/<name> and restore.sh rewrites them for its machine.
# Known typos and the --dangerously-skip-permissions flag are cleaned out of fish and atuin.
set -eu

[ $# -ge 2 ] || { echo "usage: sh merge.sh OUT INPUT..." >&2; exit 2; }

die() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }
# summary FILE: prints FILE's lines as one indented line.
summary() { printf '    %s\n' "$(tr '\n' ' ' < "$1")"; }
# sq TEXT: TEXT escaped for a single-quoted SQL string.
sq() { printf '%s' "$1" | sed "s/'/''/g"; }

command -v sqlite3 >/dev/null || die "sqlite3 is needed"
here=$(cd "$(dirname "$0")" && pwd)
[ ! -e "$1" ] || die "$1 already exists"
mkdir -p "$1"
out=$(cd "$1" && pwd)/history
shift
mkdir "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
conflicts="$tmp/conflicts"
: > "$conflicts"

# Inputs: "<home folder>|<original home path>" per line, in argument order.
homes="$tmp/homes"
: > "$homes"
user=
for in in "$@"; do
  [ -d "$in" ] || die "$in is not a folder"
  in=$(cd "$in" && pwd)
  found=
  for d in "$in"/Users/* "$in"/home/*; do
    [ -d "$d" ] || continue
    [ -z "$found" ] || die "$in holds more than one home"
    found=$d
  done
  [ -n "$found" ] || die "$in holds no Users/<name> or home/<name> folder"
  name=$(basename "$found")
  [ -z "$user" ] || [ "$user" = "$name" ] || die "inputs belong to different users ($user, $name)"
  user=$name
  echo "$found|${found#"$in"}" >> "$homes"
done
canon=/home/$user
echo "$canon" > "$out/home"

# encode PATH: Claude Code's project folder name for PATH.
encode() {
  printf '%s' "$1" | sed 's/[^a-zA-Z0-9]/-/g'
}

# put SRC DST: copies SRC to DST. When DST exists, a transcript that extends the other copy
# wins, and a transcript continued differently on two machines keeps both branches: Claude
# Code links entries by parent ID, so the older copy's lines followed by the newer copy's
# other lines form one tree. MEMORY.md indexes are unioned. Any other clash keeps the newer
# file (SRC on a tie) and saves the other one next to it as <name>.conflict-<n>.
put() {
  if [ ! -e "$2" ]; then
    mkdir -p "$(dirname "$2")"
    cp -p "$1" "$2"
    return
  fi
  cmp -s "$1" "$2" && return
  case "$2" in
    *.jsonl)
      s=$(wc -c < "$1")
      d=$(wc -c < "$2")
      if [ "$s" -gt "$d" ] && head -c "$d" "$1" | cmp -s - "$2"; then
        cp -p "$1" "$2"
        return
      fi
      if [ "$d" -gt "$s" ] && head -c "$s" "$2" | cmp -s - "$1"; then
        return
      fi
      if [ -n "$(find "$2" -newer "$1")" ]; then
        older=$1
        newer=$2
      else
        older=$2
        newer=$1
      fi
      awk 'NR == FNR { n[$0]++; print; next } { if (n[$0] > 0) n[$0]--; else print }' \
        "$older" "$newer" > "$tmp/branches"
      touch -r "$newer" "$tmp/branches"
      cp -p "$tmp/branches" "$2"
      echo "${2#"$out"/}: both branches kept" >> "$conflicts"
      return
      ;;
    */MEMORY.md)
      awk 'NR == FNR { seen[$0] = 1; print; next } NF && !seen[$0]++' "$2" "$1" > "$tmp/memory"
      cat "$tmp/memory" > "$2"
      return
      ;;
  esac
  n=$(($(wc -l < "$conflicts") + 1))
  if [ -n "$(find "$2" -newer "$1")" ]; then
    cp -p "$1" "$2.conflict-$n"
  else
    cp -p "$2" "$2.conflict-$n"
    cp -p "$1" "$2"
  fi
  echo "${2#"$out"/}: newer copy kept, the other saved as ${2##*/}.conflict-$n" >> "$conflicts"
}

# records DST SRC...: the history records of every SRC, each once, in order. A record is a
# line plus a preceding bash `#<time>` line and any backslash-continued lines.
records() {
  dst=$1
  shift
  [ $# -gt 0 ] || return 0
  mkdir -p "$(dirname "$dst")"
  LC_ALL=C awk '
    { rec = (rec == "") ? $0 : (rec "\n" $0) }
    /^#[0-9]+$/ || /\\$/ { next }
    { if (!seen[rec]++) print rec; rec = "" }
    END { if (rec != "" && !seen[rec]++) print rec }' "$@" > "$dst"
}

# newest DST SRC...: copies the most recently modified SRC, the later one on a tie.
newest() {
  dst=$1
  shift
  best=
  for f in "$@"; do
    if [ -z "$best" ] || [ -z "$(find "$best" -newer "$f")" ]; then best=$f; fi
  done
  [ -z "$best" ] || put "$best" "$dst"
}

# existing PATH...: every input's copy of each home-relative PATH, one per line, inputs in order.
existing() {
  while IFS='|' read -r home _; do
    for p in "$@"; do
      if [ -e "$home/$p" ]; then echo "$home/$p"; fi
    done
  done < "$homes"
}

# with_existing FN DST PATH...: runs FN DST with every input's copies of PATH as arguments.
with_existing() {
  fn=$1
  dst=$2
  shift 2
  existing "$@" > "$tmp/existing"
  set --
  while IFS= read -r f; do set -- "$@" "$f"; done < "$tmp/existing"
  "$fn" "$dst" "$@"
}

# migrations DB TABLE: rows in DB's migration TABLE, 0 without one.
migrations() {
  if [ -n "$(sqlite3 "$1" "select 1 from sqlite_master where name = '$2'")" ]; then
    sqlite3 "$1" "select count(*) from \"$2\""
  else
    echo 0
  fi
}

# newest_schema TABLE PATH...: the input database at PATH with the most migrations,
# the later input on a tie.
newest_schema() {
  table=$1
  shift
  existing "$@" > "$tmp/candidates"
  best=
  best_n=-1
  while IFS= read -r db; do
    n=$(migrations "$db" "$table")
    if [ "$n" -ge "$best_n" ]; then
      best=$db
      best_n=$n
    fi
  done < "$tmp/candidates"
  echo "$best"
}

# canon_sql TABLE COLUMN ORIG: SQL that rewrites COLUMN paths under ORIG to the canonical home.
canon_sql() {
  echo "update or ignore $1 set $2 = '$(sq "$canon")' || substr($2, length('$(sq "$3")') + 1)
    where $2 = '$(sq "$3")' or substr($2, 1, length('$(sq "$3")') + 1) = '$(sq "$3")/';"
}

# --- Claude Code -------------------------------------------------------------

step "Claude Code"
while IFS='|' read -r home orig; do
  for dir in "$home"/.claude-*; do
    profile=${dir##*/.claude-}
    case "$profile" in '' | *.* | *'*'*) continue ;; esac
    [ -d "$dir" ] || continue
    dst="$out/claude-$profile"
    mkdir -p "$dst"
    from=$(encode "$orig")
    to=$(encode "$canon")
    for sub in projects file-history paste-cache uploads jobs tasks; do
      [ -d "$dir/$sub" ] || continue
      (cd "$dir/$sub" && find . -type f ! -name .DS_Store ! -name .lock) > "$tmp/files"
      while IFS= read -r rel; do
        rel=${rel#./}
        src="$dir/$sub/$rel"
        target=$rel
        if [ "$orig" != "$canon" ]; then
          if [ "$sub" = projects ]; then
            case "$rel" in "$from"/* | "$from"-*) target="$to${rel#"$from"}" ;; esac
          fi
          case "$sub/$rel" in
            projects/*.jsonl)
              sed "s#\"cwd\":\"$orig\([/\"]\)#\"cwd\":\"$canon\1#g" "$src" > "$tmp/file"
              touch -r "$src" "$tmp/file"
              src="$tmp/file"
              ;;
            jobs/* | tasks/*)
              sed "s#$orig\([/\"]\)#$canon\1#g" "$src" > "$tmp/file"
              touch -r "$src" "$tmp/file"
              src="$tmp/file"
              ;;
          esac
        fi
        put "$src" "$dst/$sub/$target"
      done < "$tmp/files"
    done
    if [ -f "$dir/history.jsonl" ]; then
      sed "s#\"project\":\"$orig\([/\"]\)#\"project\":\"$canon\1#g" "$dir/history.jsonl" >> "$tmp/prompts-$profile"
      echo >> "$tmp/prompts-$profile"
    fi
  done
done < "$homes"

for dst in "$out"/claude-*; do
  [ -d "$dst" ] || continue
  profile=${dst##*/claude-}
  if [ -f "$tmp/prompts-$profile" ]; then
    # one copy of each prompt, oldest first
    LC_ALL=C awk 'NF && !seen[$0]++ {
        t = 0
        if (match($0, /"timestamp":[0-9]+/)) t = substr($0, RSTART + 12, RLENGTH - 12)
        print t "\t" $0
      }' "$tmp/prompts-$profile" > "$tmp/prompts"
    LC_ALL=C sort -s -n -k1,1 "$tmp/prompts" | cut -f2- > "$dst/history.jsonl"
  fi
  while IFS='|' read -r _ orig; do
    if [ "$orig" != "$canon" ] && [ -d "$dst/projects" ] && grep -rlq --include="*.jsonl" "\"cwd\":\"${orig}[/\"]" "$dst/projects"; then
      die "claude-$profile still has $orig paths"
    fi
  done < "$homes"
  find "$dst" -path '*/projects/*' -name '*.jsonl' > "$tmp/transcripts"
  echo "    $profile: $(grep -vc '/subagents/' "$tmp/transcripts") transcripts," \
    "$(wc -l < "$tmp/transcripts" | tr -d ' ') with subagents"
done

# Session IDs that can still be resumed, for dropping dead `claude --resume <id>` entries.
find "$out" -path '*/projects/*' -name '*.jsonl' ! -path '*/subagents/*' > "$tmp/transcripts"
sed 's#.*/##; s#\.jsonl$##' "$tmp/transcripts" | sort -u > "$tmp/sessions"

# --- History cleanup -----------------------------------------------------------

# clean TABLE COLUMN [EXTRA]: SQL that deletes known typos and dead `--resume <id>` entries
# from TABLE and strips --dangerously-skip-permissions from COLUMN (and from EXTRA, a column
# holding a copy of it). Expects temp tables typo1(w), typo2(tool, w) and sessions(id).
clean() {
  extra_set=
  [ -z "${3-}" ] || extra_set=", $3 = replace($3, ' --dangerously-skip-permissions', '')"
  cat <<SQL
create temp view words as
  select rowid as r, $2 as c,
    substr($2, 1, instr($2 || ' ', ' ') - 1) as w1,
    ltrim(substr($2, instr($2 || ' ', ' ') + 1)) as rest
  from $1;
delete from $1 where rowid in (
  select r from words
  where w1 in (select w from typo1)
     or exists (select 1 from typo2 where tool = w1 and w = substr(rest, 1, instr(rest || ' ', ' ') - 1)));
delete from $1 where rowid in (
  select r from (select r, c, trim(substr(c, instr(c, '--resume ') + 9)) as id from words
                 where c like '%--dangerously-skip-permissions%' and instr(c, '--resume ') > 0)
  where length(id) >= 8 and id not glob '*[^0-9a-f-]*' and id not in (select id from sessions));
update or ignore $1 set $2 = replace($2, ' --dangerously-skip-permissions', '')$extra_set
  where $2 like '% --dangerously-skip-permissions%';
delete from $1 where $2 like '% --dangerously-skip-permissions%';
drop view words;
SQL
}

# Temp tables clean() reads.
cleanup_tables() {
  echo "create temp table typo1(w text primary key);"
  echo "create temp table typo2(tool text, w text);"
  echo "create temp table sessions(id text primary key);"
  for w in gi gt it gig gigt gik gitt gitj 1git ngit igt giot cgit gfit gti got gint gits gitl gut qgit ggit \
    gitlk lgit gitst gitdc gitnst vit gitlog Git ggo cod cde cdoe ode coe coed coded ccode lcode code. sud udo \
    gsudo dbrew bre yar pnp pnvm clader opencde basg bas cleat cler claer ckear qclear nclear cwd gcd asdas lsa \
    cla za gg gf rp rs mg eg ki ';n'; do
    echo "insert into typo1 values ('$w');"
  done
  for w in reabse publosh publsh punlish publ cgit stgit gitk fetc fetcg fetct fetchg feth fech fethc featch \
    detch retch ferch psh pus push-f statu sttatus statys pulle pul pll pulk pukll pulll pullg upull purege \
    purger amendy amenbd amenb amned dad add-u lgo lig logf lof loq low mergee idc ddc dic list-files ddiff \
    difff diiff dif dff difg diffr iff idff fiff com cc clea clear rese stc stg sti sst brach tags remove; do
    echo "insert into typo2 values ('git', '$w');"
  done
  for w in isntall unistall insta instll instal instlal listall; do
    echo "insert into typo2 values ('pnpm', '$w');"
  done
  echo "insert into typo2 values ('npm', 'runs'), ('npm', 'instal'), ('brew', 'uninstal');"
  while IFS= read -r id; do echo "insert or ignore into sessions values ('$id');"; done < "$tmp/sessions"
}

# --- Shell histories -------------------------------------------------------------

step "Shell histories"
mkdir -p "$out/shell"

# fish: entries from every input, cleaned, each once, oldest first.
existing .local/share/fish/fish_history > "$tmp/existing"
: > "$tmp/fish.ascii"
while IFS= read -r f; do
  LC_ALL=C awk '
    function flush() { if (block != "") printf "%d\037%s\037%s\036", when, cmd, block }
    /^- cmd: / { flush(); cmd = substr($0, 8); block = $0; when = 0; next }
    block != "" { block = block "\n" $0; if ($0 ~ /^  when: /) when = substr($0, 9) + 0 }
    END { flush() }' "$f" >> "$tmp/fish.ascii"
done < "$tmp/existing"
{
  cleanup_tables
  echo "create table fish(ts integer, cmd text, block text);"
  echo ".mode ascii"
  echo ".import '$tmp/fish.ascii' fish"
  echo ".mode list"
  echo "select 'fish: read ' || count(*) || ' entries,' from fish;"
  clean fish cmd block
  echo ".output '$out/shell/fish_history'"
  echo "select block from fish group by block order by min(ts), min(rowid);"
  echo ".output stdout"
  echo "select 'kept ' || count(distinct block) from fish;"
} | sqlite3 -bail "$tmp/fish.db" > "$tmp/result"
summary "$tmp/result"

for f in .bash_history .zsh_history .python_history .node_repl_history .sqlite_history; do
  with_existing records "$out/shell/${f#.}" "$f"
done
existing .zsh_sessions > "$tmp/existing"
while IFS= read -r d; do
  for f in "$d"/*; do
    if [ -f "$f" ]; then put "$f" "$out/shell/zsh_sessions/${f##*/}"; fi
  done
done < "$tmp/existing"
with_existing newest "$out/shell/elvish/db.bolt" .local/state/elvish/db.bolt
with_existing newest "$out/shell/nushell/history.sqlite3" \
  "Library/Application Support/nushell/history.sqlite3" .config/nushell/history.sqlite3
with_existing records "$out/shell/nushell/history.txt" \
  "Library/Application Support/nushell/history.txt" .config/nushell/history.txt
(cd "$out/shell" && find . -mindepth 1 -maxdepth 2 ! -path './zsh_sessions/*') | sed 's#^\./##' > "$tmp/result"
summary "$tmp/result"

# --- atuin -------------------------------------------------------------------

# Each input is copied and its paths made canonical before merging, so the same command
# from two machines collapses to one row.
step "atuin"
mkdir "$out/atuin"
db="$out/atuin/history.db"
base=$(newest_schema _sqlx_migrations .atuin/data/history.db .local/share/atuin/history.db)
[ -n "$base" ] || die "no atuin history in any input"
existing .atuin/data/history.db .local/share/atuin/history.db > "$tmp/dbs"
i=0
while IFS= read -r input; do
  i=$((i + 1))
  copy="$tmp/atuin-$i.db"
  sqlite3 -bail "$input" "vacuum into '$(sq "$copy")'"
  while IFS='|' read -r home orig; do
    case "$input" in "$home"/*) [ "$orig" = "$canon" ] || canon_sql history cwd "$orig" | sqlite3 -bail "$copy" ;; esac
  done < "$homes"
  if [ "$input" = "$base" ]; then
    cp "$copy" "$db"
  else
    echo "$copy" >> "$tmp/atuin-others"
  fi
done < "$tmp/dbs"
if [ -f "$tmp/atuin-others" ]; then
  while IFS= read -r other; do
    cols=$(sqlite3 -bail "$db" "attach '$(sq "$other")' as o;
      select group_concat('\"' || name || '\"', ', ') from pragma_table_info('history')
      where name in (select name from pragma_table_info('history', 'o'));")
    sqlite3 -bail "$db" "attach '$(sq "$other")' as o;
      insert or ignore into main.history ($cols) select $cols from o.history;"
  done < "$tmp/atuin-others"
fi
{
  cleanup_tables
  echo "select 'read ' || count(*) || ' commands,' from history;"
  clean history command
  echo "select 'kept ' || count(*) || ', integrity' from history;"
  echo "vacuum;"
  echo "pragma integrity_check;"
} | sqlite3 -bail "$db" > "$tmp/result"
summary "$tmp/result"
[ "$(tail -n 1 "$tmp/result")" = ok ] || die "atuin history failed its integrity check"

# --- OpenCode ----------------------------------------------------------------

step "OpenCode"
mkdir "$out/opencode"
db="$out/opencode/opencode.db"
base=$(newest_schema migration .local/share/opencode/opencode.db)
[ -n "$base" ] || die "no OpenCode database in any input"
skip="'migration', '__drizzle_migrations', 'kv', 'credential', 'account', 'account_state', 'control_account'"

# opencode_canon ORIG: SQL that makes ORIG paths canonical.
opencode_canon() {
  for tc in session:directory session_v2:directory project:worktree worktree:directory project_directory:directory; do
    canon_sql "${tc%:*}" "${tc#*:}" "$1"
  done
  for k in cwd root; do
    echo "update message set data = json_set(data, '\$.path.$k',
        '$(sq "$canon")' || substr(json_extract(data, '\$.path.$k'), length('$(sq "$1")') + 1))
      where json_extract(data, '\$.path.$k') = '$(sq "$1")'
         or substr(json_extract(data, '\$.path.$k'), 1, length('$(sq "$1")') + 1) = '$(sq "$1")/';"
  done
}

existing .local/share/opencode/opencode.db > "$tmp/dbs"
i=0
: > "$tmp/opencode-others"
while IFS= read -r input; do
  i=$((i + 1))
  copy="$tmp/opencode-$i.db"
  sqlite3 -bail "$input" "vacuum into '$(sq "$copy")'"
  while IFS='|' read -r home orig; do
    case "$input" in "$home"/*) [ "$orig" = "$canon" ] || opencode_canon "$orig" | sqlite3 -bail "$copy" ;; esac
  done < "$homes"
  if [ "$input" = "$base" ]; then
    cp "$copy" "$db"
  else
    echo "$copy" >> "$tmp/opencode-others"
  fi
done < "$tmp/dbs"
while IFS= read -r other; do
  attach="attach '$(sq "$other")' as o;"
  sqlite3 -bail "$db" "$attach
    select name from o.sqlite_master where type = 'table' and name not like 'sqlite_%' and name not in ($skip)
      and name not in (select name from main.sqlite_master where type = 'table');" > "$tmp/tables"
  while IFS= read -r t; do
    [ -z "$(sqlite3 -bail "$other" "select 1 from \"$t\" limit 1")" ] ||
      die "OpenCode table $t has rows but is missing from the newest schema"
  done < "$tmp/tables"
  sqlite3 -bail "$db" "$attach
    select name from o.sqlite_master where type = 'table' and name not like 'sqlite_%' and name not in ($skip)
      and name in (select name from main.sqlite_master where type = 'table');" > "$tmp/tables"
  {
    echo "$attach"
    while IFS= read -r t; do
      cols=$(sqlite3 -bail "$db" "$attach
        select group_concat('\"' || name || '\"', ', ') from pragma_table_info('$t')
        where name in (select name from pragma_table_info('$t', 'o'));")
      echo "insert or ignore into main.\"$t\" ($cols) select $cols from o.\"$t\";"
    done < "$tmp/tables"
    if grep -qx event_sequence "$tmp/tables"; then
      # keep each event counter at its highest value, so new events don't reuse a number
      echo "update main.event_sequence set seq = s.seq from o.event_sequence s
        where s.aggregate_id = event_sequence.aggregate_id and s.seq > event_sequence.seq;"
    fi
  } > "$tmp/insert.sql"
  sqlite3 -bail "$db" < "$tmp/insert.sql"
done < "$tmp/opencode-others"
{
  echo "delete from credential; delete from account; delete from account_state; delete from control_account;"
  # Diff renderings in tool metadata are UI-only and can be huge; drop them from big rows.
  cat <<'SQL'
select 'before ' || (page_count * page_size / 1000000) || ' MB,' from pragma_page_count, pragma_page_size;
update part set data = json_remove(data, '$.state.metadata.diff') where length(data) > 1000000;
update part set data = json_set(data, '$.state.metadata.files', (
    select json_group_array(case when f.type = 'object' then json(json_remove(f.value, '$.patch', '$.before', '$.after'))
      else json(part.data -> f.fullkey) end)
    from json_each(part.data, '$.state.metadata.files') f))
  where length(data) > 1000000 and json_type(data, '$.state.metadata.files') = 'array';
update session_message set data = json_set(data, '$.content', (
    select json_group_array(case
        when c.type = 'object' and json_type(c.value, '$.state.metadata.files') = 'array' then
          json(json_set(json_remove(c.value, '$.state.metadata.diff'), '$.state.metadata.files', (
            select json_group_array(case when f.type = 'object' then json(json_remove(f.value, '$.patch', '$.before', '$.after'))
              else json(c.value -> f.fullkey) end)
            from json_each(c.value, '$.state.metadata.files') f)))
        when c.type = 'object' then json(json_remove(c.value, '$.state.metadata.diff'))
        else json(session_message.data -> c.fullkey) end)
    from json_each(session_message.data, '$.content') c))
  where length(data) > 1000000 and json_type(data, '$.content') = 'array';
vacuum;
select 'after ' || (page_count * page_size / 1000000) || ' MB,' from pragma_page_count, pragma_page_size;
select count(*) || ' sessions,' from session;
select count(*) || ' v2 sessions, integrity' from session_v2;
pragma integrity_check;
SQL
} | sqlite3 -bail "$db" > "$tmp/result"
summary "$tmp/result"
[ "$(tail -n 1 "$tmp/result")" = ok ] || die "OpenCode database failed its integrity check"

cp "$here/restore.sh" "$out/restore.sh"

if [ -s "$conflicts" ]; then
  step "Files that differed between inputs:"
  sed 's/^/    /' "$conflicts"
fi
step "Done: $out"
