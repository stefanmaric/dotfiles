# Backup

Three POSIX `sh` scripts back up a machine's home, merge the shell and agent history of several machines, and restore that merged history, so every machine ends up with the same history. They run on macOS and Linux and need `sqlite3` 3.38 or newer.

- `backup.sh` writes one timestamped folder of tar archives.
- `merge.sh` combines the history in any number of backups into one snapshot.
- `restore.sh` puts that snapshot in place on a machine.

Machine-specific notes, such as partitions to keep or one-off decisions, live next to the backups, not here.

## Backup

Close Claude Code and OpenCode, then run:

```sh
sh ~/Code/stefanmaric/dotfiles/backup/backup.sh DEST
```

`DEST` is an existing folder, usually one per machine on a mounted share. The script writes `DEST/<timestamp>/` with these archives, a `.files` list for each, `SHA256SUMS` and a copy of these scripts:

| Archive         | Contents                                                                                                                                    |
| --------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `databases.tar` | consistent copies of the atuin, OpenCode and nushell SQLite databases                                                                       |
| `shell.tar`     | bash, zsh, fish, elvish, nushell and REPL histories, the rest of atuin's data (key, config), `~/.config/fish` and `~/.ssh`                  |
| `opencode.tar`  | `~/.local/share/opencode` and `~/.config/opencode`, without `node_modules`, `service.json` and `daemon.env`                                 |
| `personal.tar`  | `~/Pictures`, `~/.agents/.skill-lock.json` and every path in `~/.config/backup/extra`                                                       |
| `downloads.tar` | `~/Downloads`                                                                                                                               |
| `claude.tar`    | the conversation data of `~/.claude-personal` and `~/.claude-work`: projects, prompt history, file history, pastes, uploads, jobs and tasks |

It refuses to run while any repository in `~/Code` (up to two folders deep) has local-only work: uncommitted changes, unpushed commits, stashes or no remote. Push that work, or pass `--allow-dirty` to back up anyway after listing what must be kept in `~/.config/backup/extra`.

`~/.config/backup/extra` is a local file, one home-relative path per line, for anything else worth keeping on that machine, such as notes, env files or app exports. Lines starting with `#` are ignored. It is not part of dotfiles, so private paths stay out of this repository.

Archives store paths relative to `/`, so a plain restore is `cd / && tar -xpf <archive>` on a machine with the same home path.

## Merge

Check each machine's backup, extract its `databases.tar`, `shell.tar`, `opencode.tar` and `claude.tar` into a folder of its own, then merge them, listing the newest backup last. Every input needs an atuin history and an OpenCode database between them.

```sh
cd <backup> && sha256sum -c SHA256SUMS   # shasum -a 256 -c on macOS
mkdir -p ~/merge/mac
for a in databases shell opencode claude; do tar -xf <backup>/$a.tar -C ~/merge/mac || break; done
# the same for each other machine, then:
sh ~/Code/stefanmaric/dotfiles/backup/merge.sh ~/merge/out ~/merge/linux ~/merge/mac
```

The snapshot lands in `~/merge/out/history/`:

- **fish:** entries from every input, each once, oldest first.
- **bash, zsh, REPL histories and nushell's `history.txt`:** every input's entries, each once. Bash timestamps and multi-line commands stay with their entry.
- **zsh sessions, elvish and nushell's database:** copied as they are, keeping the newest copy where inputs overlap.
- **atuin:** built on the input with the newest schema, plus every other input's commands.
- **Claude Code:** one folder per profile, `claude-personal` and `claude-work`, with transcripts, subagents, tool results, memory, prompt history, file history, pastes, uploads, jobs and tasks. A transcript continued on a later machine keeps the longer copy. One continued differently on two machines keeps both branches in one file, since Claude Code links entries by parent ID, and resuming it picks up the newest branch. `MEMORY.md` indexes are merged line by line. Any other file that differs keeps the newer copy and saves the other next to it as `<name>.conflict-<n>`. The merge lists all of these at the end.
- **OpenCode:** one database built on the input with the newest schema, plus every other input's rows. Logins are removed, and diff renderings are dropped from rows over 1 MB.

Paths under each input's home are stored in the `/home/<name>` form, and `restore.sh` rewrites them for the machine it runs on. Message text is left as it is.

Both fish and atuin are cleaned along the way. Known typos such as `git reabse` or `cdoe` are deleted, `--dangerously-skip-permissions` is stripped from commands, and `claude --resume <id>` entries for sessions that no longer exist are dropped. The typo list is in `merge.sh`.

To restore the snapshot on another machine, pack it with `tar -cf history.tar -C ~/merge/out history` and copy it over.

## Restore

1. Install fish, atuin 18.24 or newer, Claude Code and OpenCode, and open a shell once so atuin creates its data folder. Don't start Claude Code yet.
2. Write this `settings.json` into both `~/.claude-personal` and `~/.claude-work`. Without `cleanupPeriodDays`, Claude Code deletes transcripts older than 30 days at startup, and `restore.sh` refuses to run until both have at least 3650.

   ```json
   {
     "cleanupPeriodDays": 36500,
     "permissions": { "defaultMode": "bypassPermissions" },
     "skipDangerousModePermissionPrompt": true
   }
   ```

3. Close Claude Code and OpenCode, then run `sh ~/merge/out/history/restore.sh`. It rewrites paths inside the snapshot first, then moves anything already in place aside as `<name>.pre-restore-<timestamp>`. Commands run since the reinstall stay at the end of fish and atuin history.
4. Open a new terminal, then start sessions with `ccp` and `ccw`.
5. After cloning repositories, rebuild zoxide's database from atuin with `zoxide import atuin --merge`.
