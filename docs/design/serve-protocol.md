# `repozest serve`: the JSON protocol

Status: version 1, implemented in `Sources/RepoZestCore/Serve.swift` and `Workspace.swift`, tested in `Tests/RepoZestCoreTests/ServeTests.swift`. Every sample below was captured from the implementation on a fixture repository (Sam Owner, sam@example.com). Paths are shortened to `/work/...`, and commit ids and times change on every run.

The bridge makes no Git decisions. Everything a clean refuses on the command line (tracked changes, a remote that has commits you lack, a remote that refuses your pushes, a missing identity, a failed backup or verification) it refuses here with the same text.

## Transport

- Start: `RepoZestCLI serve [--data-folder <dir>]`. The installed name is `repozest`. The Swift package builds the tool as `RepoZestCLI` (`RepoZestCLI.exe` on Windows).
- `--data-folder` is where `profiles.json` and `repos.json` live. Default: the app's folder (`~/Library/Application Support/RepoZest`, `%APPDATA%\RepoZest` on Windows).
- stdin: one JSON object per line, UTF-8, ended by LF. CR LF is accepted. No byte order mark: with .NET use `new UTF8Encoding(false)`.
- stdout: one JSON object per line, UTF-8, LF only, written and flushed per line. Nothing but protocol lines is ever written to stdout.
- stderr: human warnings (for example an unreadable `profiles.json`). Read it or discard it; it is not part of the protocol.
- Exit: when stdin closes the process finishes the request it is running, answers it, and exits 0. Close stdin to stop it.

## Shapes

Request:

```json
{"id": 1, "method": "list", "params": {}}
```

`id` is required: an integer or a string, echoed in every line belonging to the request. `params` may be left out when a method takes none. Unknown keys in `params` are ignored.

Success reply: `{"id": 1, "result": {...}}`

Failure reply: `{"id": 1, "error": {"message": "..."}}`. The message is user-facing text, the same the CLI prints after `repozest: `. Show it as is.

Events, sent before the reply while a request runs:

| Event | Shape |
|---|---|
| `log` | `{"id": 9, "event": "log", "text": "$ git fetch --prune --no-tags origin\n"}` |
| `status` | `{"id": 9, "event": "status", "text": "Backing up"}` |
| `progress` | `{"id": 9, "event": "progress", "done": 92160, "total": 176128}` |

- `log` is the console text. A chunk can hold several lines or end mid-line; append it as is.
- `status` is a short label for the step now running. Display it; never parse it.
- `progress` is the backup, in bytes. `total` is an estimate (the size of the repository folder) and `null` when unknown. The first event has `done` 0; after that one arrives about every second while an archive backup is written, and `done` may repeat while the backup is checked. File-by-file backups report only the first event.
- Events come only for `clean` and `combine`. A line with an `event` key is never a reply; the reply is the line with `result` or `error`.

Keys are lowerCamelCase and are never renamed once documented. Every key shown is always present; `null` means "none". Dates are UTC, ISO 8601 (`2026-12-08T22:11:15Z`). Ids of profiles are UUID strings.

## Errors outside a method

A line that is not valid JSON, has no readable `id`, or is not an object gets an error reply and the session continues. The id is echoed when it could be read, else `null`:

```
> not json
< {"error":{"message":"Not a valid request. Send one JSON object per line with id, method, and params."},"id":null}
> {"id":"x1","method":"nope"}
< {"error":{"message":"Unknown method \"nope\"."},"id":"x1"}
> {"id":14,"method":"clean","params":{}}
< {"error":{"message":"clean needs a path."},"id":14}
```

Blank lines are ignored. Every text that could carry a secret (log lines, error messages, `origin`) has credentials in URLs removed (`https://user:token@host` becomes `https://host`).

## Order and cancel

Requests run one at a time, in the order they arrive. Send the next only after the reply (or send them all; they queue). `cancel` is the exception: it is answered at once, even while another request runs.

`cancel` `{"target": <id>}` stops the request with that id if it is running, and answers `{"canceled": true}`. The stopped request then answers `{"error":{"message":"Stopped."}}`. If the target is not running (finished, queued behind another, or unknown) the answer is `{"canceled": false}` and nothing changes. A stop during the backup ends the clean before the undo point is saved and before history is rewritten. A stop during the rewrite or the push kills that Git process; the engine's own recovery applies, and Undo restores the branches. A request that finishes before the stop lands answers with its result.

```
> {"id":21,"method":"cancel","params":{"target":20}}
< {"id":21,"result":{"canceled":true}}
< {"error":{"message":"Stopped."},"id":20}
```

## Shared objects

Inspection (`inspect`, `list`, `clean`, `undo`, `combine`):

```json
{"analysis":{"authors":[{"commits":1,"email":"noreply@anthropic.com","likelyYou":false,"line":"Claude <noreply@anthropic.com>","role":"ai"},{"commits":1,"email":"pat@example.com","likelyYou":false,"line":"Pat Human <pat@example.com>","role":"kept"},{"commits":1,"email":"sam@example.com","likelyYou":false,"line":"Sam Owner <sam@example.com>","role":"you"}],"commits":3,"footers":1,"hasYours":true,"toClaim":1,"trailers":1},"dirty":false,"finderFiles":0,"isClean":false,"lastCommit":"2026-12-08T22:11:15Z","latestBackup":null,"origin":"/work/remote.git"}
```

| Key | Meaning |
|---|---|
| `isClean` | Nothing left to clean: `trailers`, `toClaim`, `footers`, and `finderFiles` are all 0 |
| `dirty` | Tracked files have uncommitted changes. Always `false` for a repository that is not in the saved list (see `inspect`) |
| `origin` | The `origin` URL, credentials removed, `""` when there is none |
| `latestBackup` | File or folder name of the newest backup, or `null` |
| `lastCommit` | Date of the newest commit on any branch, or `null` |
| `finderFiles` | Commits that add or change a `.DS_Store` file |
| `analysis.commits`, `trailers`, `footers`, `toClaim` | Commits read; AI co-author lines; AI footer lines; commits whose author or committer becomes you |
| `analysis.hasYours` | At least one commit is by one of your addresses |
| `analysis.authors[]` | `line`, `email`, `commits`, `likelyYou`, and `role`: `you`, `alias`, `ai`, or `kept` (another person, keeps credit) |

## Methods

### `hello`

No params. Call it first.

```
> {"id":1,"method":"hello"}
< {"id":1,"result":{"platform":"macos","protocol":1,"setup":[{"detail":"git version 2.50.1 (Apple Git-155)","id":"git","kind":"tools","ok":true,"title":"Git"},{"detail":"Python 3.13.16","id":"python","kind":"tools","ok":true,"title":"Python 3"},{"detail":"Bundled with RepoZest","id":"filter","kind":"tools","ok":true,"title":"git-filter-repo"},{"detail":"Sam Owner <sam@example.com>","id":"identity","kind":"identity","ok":true,"title":"Your Git identity"},{"detail":"/work/backups","id":"backups","kind":"backups","ok":true,"title":"Backup folder"}],"version":"dev"}}
```

`protocol` is 1. `platform` is `macos` or `windows`. `version` is the app version, or `dev` when the tool carries none. `setup` is always the five items `git`, `python`, `filter`, `identity`, `backups`, each with `kind` (`tools`, `identity`, or `backups`), `title`, `detail` (text to show), and `ok`. The first `hello` takes a moment: it runs `git` and `python` to read their versions.

### `list`

No params. The repositories in `repos.json`, each with its inspection (including `dirty`, since the user chose them).

```
> {"id":3,"method":"list"}
< {"id":3,"result":{"repos":[{"error":null,"inspection":{...},"path":"/work/project"}]}}
```

A saved repository that is gone or not a repository has `"inspection": null` and `"error": "not available"`; one that fails to inspect has the failure text in `error`. `path` is the saved path.

### `add` and `remove`

Params `{"paths": ["..."]}`. Both return `{"paths": [...]}`, the whole list after the change, paths only.

```
> {"id":2,"method":"add","params":{"paths":["/work/project"]}}
< {"id":2,"result":{"paths":["/work/project"]}}
```

`add` saves each path as its repository root (a subfolder is accepted), skips ones already saved, and writes new entries as `{"path": ..., "dirtyAction": "skip"}`, the form the Mac app reads. If any path is not a Git repository the request fails with `<path> is not a Git repository` and nothing is saved. `remove` takes the path as it was saved, or any path inside the same repository. Entries the Mac app wrote keep every field they had, and entries this version cannot read are kept. If `repos.json` itself is unreadable, both fail with `<file> is unreadable, so the list was not changed.` and write nothing.

### `scan`

Params `{"folder": "..."}`. Repositories found under the folder (four levels deep, not hidden folders), as `{"paths": [...]}`. The folder must exist. Nothing is inspected, so repositories that are already clean are listed too.

```
> {"id":4,"method":"scan","params":{"folder":"/work"}}
< {"id":4,"result":{"paths":["/work/project"]}}
```

### `inspect`

Params `{"path": "..."}` (any path inside the repository). Returns the repository root and its inspection.

```
> {"id":5,"method":"inspect","params":{"path":"/work/project"}}
< {"id":5,"result":{"inspection":{...},"path":"/work/project"}}
```

A repository that is not in the saved list is not yet chosen by the user, so `git status` is not run on it and `dirty` is `false`. `add` it first to learn `dirty`.

### `preview`

Params `{"path": "..."}`. Every commit a clean would change, newest first.

```
> {"id":6,"method":"preview","params":{"path":"/work/project"}}
< {"id":6,"result":{"changes":[{"author":"Sam Owner <sam@example.com>","date":"2026-12-08T22:11:15Z","newAuthor":null,"newCommitter":false,"removedFooters":["🤖 Generated with [Claude Code](https://claude.com/claude-code)"],"removedTrailers":[],"sha":"69b16a36bb3275a9b9cf186f69ca895a5fe373d8","subject":"Ship it"},{"author":"Claude <noreply@anthropic.com>","date":"2026-12-08T22:11:15Z","newAuthor":"Sam Owner <sam@example.com>","newCommitter":true,"removedFooters":[],"removedTrailers":[],"sha":"73cb1abe15cb83d93cdd87011eff978c61919787","subject":"Fix tests"}],"path":"/work/project"}}
```

(The real reply lists all three changed commits; one is cut here.) `newAuthor` is `null` when the author stays. `removedTrailers` and `removedFooters` are the exact lines that go.

### `clean`

Params `{"path": "...", "push": false, "backup": true}`. `push` defaults to `false`, `backup` to `true`. This is `repozest clean`: check the remote, back up, save an undo point, rewrite, verify, and with `push` force-push every branch and tag. `push: true` is the confirmation; there is no second question. `backup: false` is `--no-backup`; `backup: true` still follows the user's saved "backups on" setting and backup folder (an undo point is always saved). The profile for the repository, and the repository's saved scope and How to Clean choice (`.mailmap` without a rewrite or force-push), come from the same files the app uses.

```
> {"id":9,"method":"clean","params":{"path":"/work/project","push":true,"backup":true}}
< {"event":"log","id":9,"text":"Profile Personal: commits become Sam Owner <sam@example.com>\n"}
< {"event":"status","id":9,"text":"Checking the remote"}
< {"event":"status","id":9,"text":"Backing up"}
< {"done":0,"event":"progress","id":9,"total":176128}
< {"event":"log","id":9,"text":"Backup saved: /work/backups/project-bd53b22f/backup-20261208221117Z.tar\n"}
< {"event":"log","id":9,"text":"Backup checked: 3 commits, git fsck passed.\n"}
< {"event":"status","id":9,"text":"Saving an undo point"}
< {"event":"status","id":9,"text":"Cleaning history"}
< {"event":"status","id":9,"text":"Checking the result"}
< {"event":"log","id":9,"text":"Verified clean. 1 other person keeps their credit.\n"}
< {"id":9,"result":{"inspection":{"analysis":{"authors":[{"commits":2,"email":"sam@example.com","likelyYou":false,"line":"Sam Owner <sam@example.com>","role":"you"},{"commits":1,"email":"pat@example.com","likelyYou":false,"line":"Pat Human <pat@example.com>","role":"kept"}],"commits":3,"footers":0,"hasYours":true,"toClaim":0,"trailers":0},"dirty":false,"finderFiles":0,"isClean":true,"lastCommit":"2026-12-08T22:11:15Z","latestBackup":"backup-20261208221117Z.tar","origin":"/work/remote.git"},"path":"/work/project","pushed":true}}
```

(Excerpt: the real stream has many more `log` lines, from `git`, `tar`, and `git-filter-repo`, and a `Pushing` status before the push.) The result is the final inspection and `pushed`: `true` only when a push ran and succeeded. With `push: false`, or a repository with no `origin`, `pushed` is `false` and the text "Not pushed." is logged. Refusals reply with an error and change nothing in history. Samples:

```
> {"id":15,"method":"clean","params":{"path":"/work/project","backup":false}}
< {"error":{"message":"Files changed after RepoZest checked this repository, so history was not rewritten. Choose what to do with them under Uncommitted changes, then run again."},"id":15}
```

Others come from the engine unchanged, for example the remote having commits you lack, `The remote doesn't accept pushes from you. RepoZest leaves someone else's project alone.`, `The Personal profile has no name and email. Set them in the RepoZest app.`, and `Verification failed, so nothing was pushed. Run repozest undo <path> to put it back.`

### `undo`

Params `{"path": "..."}`. Puts branches and tags back as they were before the last clean (local only; a pushed clean stays on the remote). Returns `{"inspection": {...}, "path": "..."}`. Fails with `No undo point from the last 7 days.` or, when work was done after the clean, the engine's `Undo would lose work done since the clean, so nothing was undone: ...`. Sends `log` events.

### `combine`

Params `{"path": "...", "backup": true}`. Takes the same safety copy as a clean (backup when backups are on, then an undo point), then combines branches that changed both here and on the remote. Returns `{"branches": [...], "inspection": {...}, "path": "..."}`; `branches` is empty when nothing needed combining. Refuses a repository whose remote refuses your pushes. Sends `log`, `status`, and `progress` events.

### `cancel`

See Order and cancel above. Params `{"target": <id>}`; result `{"canceled": true|false}`.

### `profiles.get`

No params. The profiles in `profiles.json`.

```
> {"id":7,"method":"profiles.get"}
< {"id":7,"result":{"defaultID":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","profiles":[{"aliases":[],"folders":[],"id":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","identity":{"email":"sam@example.com","name":"Sam Owner"},"label":"Personal","setRepoEmail":false}]}}
```

A profile may also carry `"sign": true|false` (sign credited commits); it is absent when never set. With no `profiles.json`, `profiles` is `[]` and `defaultID` is `null`; cleaning then uses the global Git identity as a profile named Personal.

### `settings.get`

No params. The backup settings the app saved.

```
> {"id":8,"method":"settings.get"}
< {"id":8,"result":{"backupFolder":"/work/backups","backupMode":"archive","backupsEnabled":true,"keepBackups":0}}
```

`backupFolder` is `null` when none is chosen. `backupMode` is `archive` or `files`. `keepBackups` 0 keeps every backup.

## Left out of version 1

- Setters: `profiles.set`, `settings.set`, and per-repository choices (profile, scope, How to Clean, uncommitted-changes action). The Windows app cannot yet change them, and it cannot yet read per-repository choices.
- Secrets scan, large files, the AI share chart, hooks, GitHub sign-in, Not Yours status, and automatic cleaning.

## For the Windows app

1. Start the process once per app session with redirected stdin and stdout, no console window, and a UTF-8 encoding without a byte order mark on both streams. Read stderr (or redirect it) so its pipe never fills.
2. Send `hello` first; show `setup` items that are not `ok`, and refuse to continue when `protocol` is not 1.
3. Read stdout line by line. Match lines to requests by `id`. Lines with `event` are progress for the request with that id; the line with `result` or `error` ends it. Use a new id for every request.
4. Send one request, wait for its reply, then send the next. Send `cancel` while a long request runs; it is the only request answered out of order.
5. Close stdin to end the session. The process finishes the running request first, so do not kill it while a clean is running.
6. Put the same `--data-folder` in every launch so the list and profiles stay one set.
