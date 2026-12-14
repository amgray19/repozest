# `repozest serve`: the JSON protocol

Status: version 1, implemented in `Sources/RepoZestCore/Serve.swift` and `Workspace.swift`, tested in `Tests/RepoZestCoreTests/ServeTests.swift`. Every sample below was captured from the implementation on a fixture repository (Sam Owner, sam@example.com). Paths are shortened to `/work/...`, and commit ids and times change on every run.

## Changes since the first draft

`protocol` stays 1: everything below adds a method or a key, or makes a request fail that used to be accepted. Nothing is renamed or removed.

New methods:

- `shutdown`: answers `{"ok": true}`, finishes the request that is running and the ones queued before it, and exits 0 without waiting for stdin to close.
- `settings.set`: writes the backup settings the Mac app and CLI read.
- `repo.set`: changes a listed repository's saved profile, scope, and How to Clean choice.

New keys:

- `list` entries and the `inspect` result carry `choices` (see Shared objects).
- The `cancel` result carries `reason`: `null`, or the text to show when the stop came too late.
- `settings.get` always has `backupFolder`; it was missing when no folder was set. It is now `null` then.

Behavior that is stricter:

- `clean`, `undo`, and `combine` fail with `Add this repository first.` for a repository that was not added through `add`.
- `clean` and `combine` with `"backup": false` fail with `Backups are on in Settings. Turn them off there to clean without one.` while the saved setting has backups on. Before, `false` silently skipped the backup the user had turned on and logged "No backup folder".
- `clean` on a repository with uncommitted changes to tracked files fails before the backup and the undo point, not after them.
- A failure a client acts on by kind carries `error.code`. The one code today is `"diverged"` (a branch changed both here and on the remote): offer Combine with Remote. Do not match the message text.
- `inspect` returns `undoPoint`: the date of the undo point Undo Last Clean would restore, or null (also null for a repository that was not added).
- `clean` and `combine` refuse with `Choose a backup folder in Settings.` while backups are on and no folder is set. Call `settings.set` first.
- `undo` cannot be stopped once it starts restoring: `cancel` answers `canceled: false` with the `reason`.
- `cancel` is honored only until the history rewrite (clean) or the replay (combine) is about to start; later it answers `canceled: false` with a `reason`, and the request runs to its end. Before, a late cancel killed the engine's own cleanup.
- A request line longer than 1 MB (1,048,576 bytes) is refused with an error reply whose `id` is `null`.
- `clean`, `undo`, and `combine` first put back changes that an earlier clean set aside and never returned.
- Redaction covers every string in every line, including commit subjects and author lines (see Errors outside a method).

Smaller fixes: a line with a readable `id` and a `method` that is not a string answers with that `id`; whitespace-only lines are ignored like blank ones; no `progress` event follows the reply to its request; `undo` is documented as sending `log` events (it always did); the list of repositories is written with mode 0600 on the Mac.

The bridge makes no Git decisions. Everything a clean refuses on the command line (tracked changes, a remote that has commits you lack, a remote that refuses your pushes, a missing identity, a failed backup or verification) it refuses here with the same text.

## Transport

- Start: `RepoZestCLI serve [--data-folder <dir>]`. The installed name is `repozest`. The Swift package builds the tool as `RepoZestCLI` (`RepoZestCLI.exe` on Windows).
- `--data-folder` is where `profiles.json` and `repos.json` live. Default: the app's folder (`~/Library/Application Support/RepoZest`, `%APPDATA%\RepoZest` on Windows).
- stdin: one JSON object per line, UTF-8, ended by LF. CR LF is accepted. No byte order mark: with .NET use `new UTF8Encoding(false)`.
- stdout: one JSON object per line, UTF-8, LF only, written and flushed per line. Nothing but protocol lines is ever written to stdout.
- stderr: human warnings (for example an unreadable `profiles.json`), each said once per process. Read it or discard it; it is not part of the protocol.
- Exit: send `shutdown`, or close stdin. Either way the process finishes the request it is running, answers it, and exits 0. `shutdown` does not wait for stdin to close, so use it when a child process could be holding the pipe open.
- A request line may be at most 1 MB (1,048,576 bytes). A longer line is discarded to its newline and answered with `{"id":null,"error":{"message":"A request line may be at most 1 MB."}}`.
- On macOS a client that closes its read end does not kill the process: the running request finishes, writes are dropped, and the process exits when stdin closes or `shutdown` arrives.

## Shapes

Request:

```json
{"id": 1, "method": "list", "params": {}}
```

`id` is required: an integer or a string, echoed in every line belonging to the request. `params` may be left out when a method takes none. Unknown keys in `params` are ignored.

Success reply: `{"id": 1, "result": {...}}`

Failure reply: `{"id": 1, "error": {"message": "..."}}`, plus `"code"` inside `error` for the few failures a client handles by kind (today only `"diverged"`); the key is absent otherwise. The message is user-facing text, the same the CLI prints after `repozest: `. Show it as is.

Events, sent before the reply while a request runs:

| Event | Shape |
|---|---|
| `log` | `{"id": 9, "event": "log", "text": "$ git fetch --prune --no-tags origin\n"}` |
| `status` | `{"id": 9, "event": "status", "text": "Backing up"}` |
| `progress` | `{"id": 9, "event": "progress", "done": 92160, "total": 176128}` |

- `log` is the console text. A chunk can hold several lines or end mid-line; append it as is.
- `status` is a short label for the step now running. Display it; never parse it.
- `progress` is the backup, in bytes. `total` is an estimate (the size of the repository folder) and `null` when unknown. The first event has `done` 0; after that one arrives about every second while an archive backup is written, and `done` may repeat while the backup is checked. File-by-file backups report only the first event.
- `clean` and `combine` send all three events. `undo` sends `log` events only. Other methods send none. A line with an `event` key is never a reply; the reply is the line with `result` or `error`.

Keys are lowerCamelCase and are never renamed once documented. Every key shown is always present; `null` means "none". Dates are UTC, ISO 8601 (`2026-12-08T22:11:15Z`). Ids of profiles are UUID strings.

## Errors outside a method

A line that is not valid JSON, has no readable `id`, has a `method` that is not a string, or is not an object gets an error reply and the session continues. The id is echoed when it could be read, else `null`:

```
> not json
< {"error":{"message":"Not a valid request. Send one JSON object per line with id, method, and params."},"id":null}
> {"id":"x1","method":"nope"}
< {"error":{"message":"Unknown method \"nope\"."},"id":"x1"}
> {"id":14,"method":"clean","params":{}}
< {"error":{"message":"clean needs a path."},"id":14}
> {"id":"x1","method":5}
< {"error":{"message":"Not a valid request. Send one JSON object per line with id, method, and params."},"id":"x1"}
```

Blank and whitespace-only lines are ignored. Credentials in URLs are removed from EVERY string in EVERY line, not only the ones that look risky: log lines, error messages, `origin`, commit subjects, and author lines alike (`https://user:token@host` becomes `https://host`, also when the password holds an `@`). So a displayed string can differ from the repository's; a client must never send displayed text back as input (a path, a branch name, a subject). Use the `path` and ids that replies give.

## Order and cancel

Requests run one at a time, in the order they arrive. Send the next only after the reply (or send them all; they queue). `cancel` is the exception: it is answered at once, even while another request runs.

`cancel` `{"target": <id>}` stops the request with that id if it is running and still can be stopped, and answers `{"canceled": true, "reason": null}`. The stopped request then answers `{"error":{"message":"Stopped."}}`. A stop is honored only until the point of no return: for `clean`, until the history rewrite is about to start (after the backup and undo point are saved); for `combine`, until the replay is about to start. A stop in that window leaves the history as it was; two short steps before it (catching up with the remote, and putting back changes a cut-short clean left set aside) always run to their end. `undo` passes the point as soon as it starts restoring. From then on `cancel` answers `{"canceled": false, "reason": "Too late to stop: the history is being rewritten."}` (show `reason`), and the request runs to its normal end and answers its normal result or error, the push and the tag push included. If the target is not running (finished, queued behind another, or unknown) the answer is `{"canceled": false, "reason": null}` and nothing changes. A request whose stop was honored always answers `Stopped.`, whatever error the stopped step produced, and even if the method would otherwise have answered a result. A stopped `github.clone` still adds the copies that finished to the list and removes the partial one.

```
> {"id":21,"method":"cancel","params":{"target":20}}
< {"id":21,"result":{"canceled":true,"reason":null}}
< {"error":{"message":"Stopped."},"id":20}
> {"id":22,"method":"cancel","params":{"target":23}}
< {"id":22,"result":{"canceled":false,"reason":"Too late to stop: the history is being rewritten."}}
> {"id":9,"method":"cancel","params":{"target":8}}
< {"id":9,"result":{"canceled":false,"reason":null}}
```

(The last pair was captured; the "too late" reply is the same shape with the text from the test that parks a clean past the point.)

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

`choices` (`list` entries and the `inspect` result): the choices the user saved for the repository, as the Mac app stores them in `repos.json`. Always present; the defaults when nothing is saved or the repository was never added.

```json
{"dirtyAction":"skip","method":"mailmap","profile":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","scope":{"branches":["main"],"tags":false}}
```

| Key | Meaning |
|---|---|
| `profile` | Id of the profile chosen for this repository, or `null` for automatic (the profile whose folders match, else the default) |
| `scope.branches` | Branch names to clean, or `null` for every branch |
| `scope.tags` | `true` when tags are cleaned too |
| `method` | `rewrite` (history is rewritten) or `mailmap` (a `.mailmap` and a normal push, never a force-push) |
| `dirtyAction` | What `clean` does with uncommitted changes to tracked files: `skip` (the default), `stash`, `asIs`, or `commit` |

## Methods

### `hello`

No params. Call it first.

```
> {"id":1,"method":"hello"}
< {"id":1,"result":{"platform":"macos","protocol":1,"setup":[{"detail":"git version 2.50.1 (Apple Git-155)","id":"git","kind":"tools","ok":true,"title":"Git"},{"detail":"Python 3.13.16","id":"python","kind":"tools","ok":true,"title":"Python 3"},{"detail":"Bundled with RepoZest","id":"filter","kind":"tools","ok":true,"title":"git-filter-repo"},{"detail":"Sam Owner <sam@example.com>","id":"identity","kind":"identity","ok":true,"title":"Your Git identity"},{"detail":"/work/backups","id":"backups","kind":"backups","ok":true,"title":"Backup folder"}],"version":"dev"}}
```

`protocol` is 1. `platform` is `macos` or `windows`. `version` is the app version, or `dev` when the tool carries none. `setup` is always the five items `git`, `python`, `filter`, `identity`, `backups`, each with `kind` (`tools`, `identity`, or `backups`), `title`, `detail` (text to show), and `ok`. The first `hello` takes a moment: it runs `git` and `python` to read their versions.

### `list`

No params. The repositories in `repos.json`, each with its inspection (including `dirty`, since the user chose them) and its saved `choices`.

```
> {"id":7,"method":"list"}
< {"id":7,"result":{"repos":[{"choices":{"method":"mailmap","profile":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","scope":{"branches":["main"],"tags":false}},"error":null,"inspection":{...},"path":"/work/project"}]}}
```

A saved repository that is gone or not a repository has `"inspection": null` and `"error": "not available"`; one that fails to inspect has the failure text in `error`. `path` is the saved path.

### `add` and `remove`

Params `{"paths": ["..."]}`. Both return `{"paths": [...]}`, the whole list after the change, paths only.

```
> {"id":2,"method":"add","params":{"paths":["/work/project"]}}
< {"id":2,"result":{"paths":["/work/project"]}}
```

"Chosen" means added through `add`: `clean`, `undo`, `combine`, and `repo.set` work only on repositories in this list. The Windows app is responsible for adding only what the user picked; `serve` cannot tell a picked folder from any other. The file is shared with the Mac app: the app and `serve` must not both be writing it at the same time (the last writer wins, and an entry written by the other in between is lost). `serve` writes it with mode 0600 on the Mac.

`add` saves each path as its repository root (a subfolder is accepted), skips ones already saved, and writes new entries as `{"path": ..., "dirtyAction": "skip"}`, the form the Mac app reads. If any path is not a Git repository the request fails with `<path> is not a Git repository` and nothing is saved. `remove` takes the path as it was saved, or any path inside the same repository. Entries the Mac app wrote keep every field they had, and entries this version cannot read are kept. While `repos.json` is unreadable, `list` fails with a message naming it, never an empty list. If `repos.json` itself is unreadable, both fail with `<file> is unreadable, so the list was not changed.` and write nothing.

### `scan`

Params `{"folder": "..."}`. Repositories found under the folder (four levels deep, not hidden folders), as `{"paths": [...]}`. The folder must exist. Nothing is inspected, so repositories that are already clean are listed too.

```
> {"id":4,"method":"scan","params":{"folder":"/work"}}
< {"id":4,"result":{"paths":["/work/project"]}}
```

### `inspect`

For a saved repository, `inspect` and `list` first bring back anything a cut-short clean left behind (changes set aside, origin settings), as the Mac app does on each check. A refusal is a log line starting `ERROR:` and the repository's `error` (the inspection is still returned), not a failed request.

Params `{"path": "..."}` (any path inside the repository). Returns the repository root, its inspection, its saved `choices`, the `profileID` it resolves to, and `error` (or null).

```
> {"id":6,"method":"inspect","params":{"path":"/work/project"}}
< {"id":6,"result":{"choices":{"method":"mailmap","profile":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","scope":{"branches":["main"],"tags":false}},"inspection":{...},"path":"/work/project"}}
```

A repository that is not in the saved list is not yet chosen by the user, so `git status` is not run on it and `dirty` is `false`. `add` it first to learn `dirty`.

### `preview`

Params `{"path": "..."}`. Every commit a clean would change, newest first.

```
> {"id":6,"method":"preview","params":{"path":"/work/project"}}
< {"id":6,"result":{"changes":[{"author":"Sam Owner <sam@example.com>","date":"2026-12-08T22:11:15Z","newAuthor":null,"newCommitter":false,"removedFooters":["🤖 Generated with [Claude Code](https://claude.com/claude-code)"],"removedTrailers":[],"removesFinderFiles":false,"sha":"69b16a36bb3275a9b9cf186f69ca895a5fe373d8","subject":"Ship it"},{"author":"Claude <noreply@anthropic.com>","date":"2026-12-08T22:11:15Z","newAuthor":"Sam Owner <sam@example.com>","newCommitter":true,"removedFooters":[],"removedTrailers":[],"removesFinderFiles":false,"sha":"73cb1abe15cb83d93cdd87011eff978c61919787","subject":"Fix tests"}],"path":"/work/project"}}
```

(The real reply lists all three changed commits; one is cut here.) `newAuthor` is `null` when the author stays. `removedTrailers` and `removedFooters` are the exact lines that go. `removesFinderFiles` is true when the commit loses a `.DS_Store` file.

### `clean`

Params `{"path": "...", "push": false, "backup": true}`. `push` defaults to `false`, `backup` to `true`. This is `repozest clean`: check the remote, back up, save an undo point, rewrite, verify, and with `push` force-push every branch and tag. `push: true` is the confirmation; there is no second question. `backup: false` is `--no-backup`, and it is allowed only when the saved setting has backups off; otherwise the request fails with `Backups are on in Settings. Turn them off there to clean without one.` and changes nothing. `backup: true` follows the user's saved "backups on" setting and backup folder (an undo point is always saved). The profile for the repository, and the repository's saved scope and How to Clean choice (`.mailmap` without a rewrite or force-push), come from the same files the app uses.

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

(Excerpt: the real stream has many more `log` lines, from `git`, `tar`, and `git-filter-repo`, and a `Pushing` status before the push.) The result is the final inspection and `pushed`: `true` only when a push ran and succeeded. With `push: false`, or a repository with no `origin`, `pushed` is `false` and the text "Not pushed." is logged. Refusals reply with an error and change nothing in history. Before anything else, the repository must be one the user added (`Add this repository first.`), and leftover set-aside changes are handled (see below). Samples:

```
> {"id":3,"method":"clean","params":{"path":"/work/project"}}
< {"error":{"message":"Add this repository first."},"id":3}
> {"id":8,"method":"clean","params":{"path":"/work/project","backup":false}}
< {"error":{"message":"Backups are on in Settings. Turn them off there to clean without one."},"id":8}
```

A repository with uncommitted changes to tracked files is handled by its saved `dirtyAction`:

- `skip`: refused before the backup and the undo point with `code: "dirty"` and the sample below.
- `stash`: the changes are set aside, the repository is cleaned, and they are put back.
- `commit`: everything is committed, then cleaned.
- `asIs`: nothing is cleaned; with `push` the branches are force-pushed as they are. The result has `"cleaned": false`.

The result's `cleaned` is `true` for every other path. Leftover set-aside changes: if an earlier clean or combine was cut short while it held the user's uncommitted changes aside (the ref `refs/repocleaner/aside`), `clean`, `undo`, and `combine` put them back first and send a `log` event saying so. When newer uncommitted edits exist, they fail with `Uncommitted changes from a clean that was cut short are saved under refs/repocleaner/aside. Commit or discard your newer edits and check again to get them back, or run git stash apply refs/repocleaner/aside in the repository.` and change nothing. (`combine` itself also refuses a leftover ref when it must set changes aside.)

```
> {"id":15,"method":"clean","params":{"path":"/work/project","backup":false}}
< {"error":{"message":"Files changed after RepoZest checked this repository, so history was not rewritten. Choose what to do with them under Uncommitted changes, then run again."},"id":15}
```

Others come from the engine unchanged, for example the remote having commits you lack, `The remote doesn't accept pushes from you. RepoZest leaves someone else's project alone.`, `The Personal profile has no name and email. Set them in the RepoZest app.`, and `Verification failed, so nothing was pushed. Run repozest undo <path> to put it back.`

### `undo`

Params `{"path": "..."}`. Puts branches and tags back as they were before the last clean (local only; a pushed clean stays on the remote). Returns `{"inspection": {...}, "path": "..."}`. Fails with `No undo point from the last 7 days.` or, when work was done after the clean, the engine's `Undo would lose work done since the clean, so nothing was undone: ...`. Sends `log` events. Needs a repository added through `add`.

### `recycle.check`

Params `{"path": "..."}`. Returns `{"path": "...", "reason": null}`, or in `reason` what only this folder holds: uncommitted, untracked, or ignored files, commits or tags the remote lacks, submodules, extra worktrees, a saved copy from a clean, or a remote that can't be reached. A client moves a clone to the Recycle Bin only when `reason` is null. It asks the remote. Needs a repository added through `add`.

### `combine`

Params `{"path": "...", "backup": true}`. Takes the same safety copy as a clean (backup when backups are on, then an undo point), then combines branches that changed both here and on the remote. Returns `{"branches": [...], "inspection": {...}, "path": "..."}`; `branches` is empty when nothing needed combining. Refuses a repository whose remote refuses your pushes. Needs a repository added through `add`, and `backup: false` is refused while backups are on, as in `clean`. Uncommitted changes are set aside for the replay and put back (the engine does that; there is no pre-check). Sends `log`, `status`, and `progress` events. A stop is honored until the replay is about to start (see Order and cancel).

### `cancel`

See Order and cancel above. Params `{"target": <id>}`; result `{"canceled": true|false, "reason": "..."|null}`.

### `worktrees.list` and `worktrees.remove`

Params `{"path": "..."}`. Returns `{"path": "...", "removed": [...], "worktrees": [{"path": "...", "keep": null}]}`. `worktrees` is every checkout besides the main folder (after `worktrees.remove`, the ones that stayed); `keep` says why one would stay (locked, uncommitted or untracked files, commits on no branch, a drive that isn't connected), or null. `worktrees.remove` moves every one with `keep: null` to the Trash (Recycle Bin on Windows), ignored files included; branches stay. Confirm with the user first. Needs a repository added through `add`. A `clean` or `combine` refused because of extra worktrees fails with `code: "worktrees"`.

### `profiles.get`

No params. The profiles in `profiles.json`.

```
> {"id":7,"method":"profiles.get"}
< {"id":7,"result":{"defaultID":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","profiles":[{"aliases":[],"folders":[],"id":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","identity":{"email":"sam@example.com","name":"Sam Owner"},"label":"Personal","setRepoEmail":false}]}}
```

A profile may also carry `"sign": true|false` (sign credited commits); it is absent when never set. With no `profiles.json`, `profiles` is `[]` and `defaultID` is `null`; cleaning then uses the global Git identity as a profile named Personal.

### `profiles.set`

Params `{"profiles": [...], "defaultID": "<id>"}`, the whole list in the shape `profiles.get` returns. Each profile needs a name and an email address, and `defaultID` must be one of them. Returns what `profiles.get` returns. An unreadable `profiles.json` is never overwritten, and while it is unreadable `clean`, `combine`, `autoClean`, and `run.plan` fail with a message naming it. Keys in the file that this build does not know are kept.

### `profiles.claim`

Params `{"path": "...", "email": "..."}`. "This Is Me": adds the address to the profile the repository uses, and returns the profiles. Needs a repository added through `add`.

### `push`

Params `{"path": "..."}`. "Push Only": no backup and no rewrite. A rewrite-method repository is pushed with leases, a `.mailmap` one normally. Returns `path`, `inspection`, and `pushed`.

### `largeFiles.strip`

Params `{"path": "...", "backup": true}`. Takes the same safety copy a clean does, removes every file over 95 MB from history, and pushes again.

A push that fails, here or in `clean`, answers with `code` `tooLarge`, `protected`, `auth`, or `pushFailed`.

### Cleaning settings

`settings.get` and `settings.set` also carry `extraAI` (the "Also Treat as AI" texts, at least three characters each) and `scanHidden`. `scan` returns `paths`, every repository found, `needing`, the ones with something to clean, and `failed`, the ones that could not be read (the reason is in the log).

### `ai.refresh` and `backup.estimate`

`ai.refresh` reads the published AI list at most once a day (`"force": true` reads it now), only when `useRemoteAI` is on, and returns the settings, which carry `useRemoteAI` and `remoteAI`. Besides Git, only it and the `github.*` methods use the network.

`backup.estimate` takes `paths` and returns `bytes` the backups would copy, `bytesPerSecond` last measured for this backup folder (or null), and whether the folder is `remote`.

### `github.*`

The token is found as the Mac app finds it (the saved one, then the GitHub CLI's) and never appears in a reply.

| Method | Parameters | Result |
|---|---|---|
| `github.status` | | `signedIn`, `login` (null when GitHub can't be reached), `source`, `rejected` |
| `github.signIn` | `token` | the same, after GitHub accepted the token and it was saved |
| `github.deviceStart`, then `github.deviceWait` | | `userCode` and `verificationUri`; then the status once approved. `cancel` stops the wait |
| `github.signOut` | | the status; the GitHub CLI stays signed in, and its token isn't used again until you sign in or RepoZest restarts |
| `github.info` | `paths` (added repositories) | `repos`: `path`, `fullName`, `private`, `forks`, `parent`, `canPush`, `admin` |
| `github.repos` | | your repositories that aren't in the list |
| `github.local` | `folder` (default: the home folder) | `repos`: `fullName` and the `paths` of copies already there |
| `github.graph` | `path` | `fork`, `yours`, `branch`, `email`, `verified`, `known` |
| `backup.usage` | | `repos`: `name`, `count`, `bytes` |
| `github.clone` | `repos` (names from the last listing), `folder` | `paths` cloned and added, `failed` |
| `github.texts`, then `github.cleanTexts` | `path` | `total` and the `changes` to approve; then exactly those are written, except any edited on GitHub since it was read, which is left alone and fails the request after the others are written |
| `github.pushProtected` | `path` | like `push`, lifting only what blocks a force push and putting it back |
| `github.restoreProtection` | | `warnings` for protection an interrupted push left off |

A debug build talks to a stand-in server on `127.0.0.1` when `REPOZEST_GITHUB_API` names one, and keeps its token apart. Release builds ignore the variable.

### `takeRemote` and `autoClean`

`takeRemote` with `path` fast-forwards a copy that is behind, or moves an older copy to the remote's cleaned history after a safety copy. A push or clean refused for those reasons carries the code `behind` or `rewritten`.

`autoClean` cleans unpushed commits in every repository set to do that (`repo.set` `autoClean`, or the `autoCleanAll` setting) and returns `cleaned` (`path`, `commits`) and `failed`. It never pushes. A stop lets the repository being rewritten finish and ends the run before the next one.

### `access.check` and `copies.check`

`access.check` with `path` asks the remote, by a dry-run push, whether you may push: `notYours` when it refuses, `known` false when it couldn't be decided. `copies.check` returns `older`, a map from each added copy that is behind to the up-to-date copy of the same remote. On Windows neither contacts a remote on a file share (`\\host\share`): `access.check` answers `known` false, and `copies.check` compares local refs only.

`scan` also returns `candidates` for the `needing` paths: `kept` contributors, `trailers`, `toClaim`, `backedUp`, and `olderThan` (the up-to-date copy of the same remote, or null).

### `safety.get` and `hook.set`

Params `{"path": "..."}`, plus `"on": true|false` for `hook.set`. Return `path`, `hook` (`none`, `installed`, or `blocked`), `hookReason`, `branches` (the local branch names), `backupProblem` (why the backup folder cannot be read, or null), and `backups`: `name`, `path`, and `date`, newest first.

### `restore`

Params `{"path": "...", "folder": "<a backup's path>"}`. Only a backup `safety.get` lists for this repository is accepted. `safety.get` and `restore` also work on a listed folder Git can no longer read, so a damaged repository can be restored. A backup that fails `git fsck` is refused and the current folder stays. The current folder moves aside (`replaced` names where it went on Windows), and the backup takes its place.

Changes that a clean had set aside inside that backup are put back after the restore; if they cannot be, the log says so and the restore still succeeds.

### `secrets.scan`

Params `{"path": "..."}`. Returns `findings`: `id`, `kind` (`file` or `token`), `label`, `path`, and a masked `preview`. `clean` takes `removeSecrets`, a list of those ids, and removes them in the same rewrite. The ids are good for this session only.

### `trial` and `share`

Params `{"path": "..."}`. `trial` cleans a temporary copy and returns `planned`, `ok`, `mismatches`, `aiLinesLeft`, and `toClaimLeft`. `share` returns `commits`, `aiCommits`, `percent`, and `byTool`.

### `settings.get`

No params. The backup settings the app saved. All four keys are always present.

```
> {"id":1,"method":"settings.get"}
< {"id":1,"result":{"backupFolder":null,"backupMode":"archive","backupsEnabled":true,"keepBackups":0}}
```

`backupFolder` is `null` when none is chosen. `backupMode` is `archive` or `files`. `keepBackups` 0 keeps every backup.

### `settings.set`

Params, each optional: `{"backupFolder": "...", "backupsEnabled": true, "backupMode": "archive", "keepBackups": 3}`. Writes the same store the Mac app and CLI read (their defaults suite), changes only the keys it is given, and returns the new settings as `settings.get` does. `backupFolder` must be a full path; the empty string `""` clears it. `backupMode` must be `archive` or `files`; `keepBackups` must be 0 or more. A bad value fails with `backupMode must be archive or files.`, `keepBackups must be 0 or more.`, or `backupFolder must be a full path.` and changes nothing.

```
> {"id":2,"method":"settings.set","params":{"backupFolder":"/work/backups","keepBackups":3}}
< {"id":2,"result":{"backupFolder":"/work/backups","backupMode":"archive","backupsEnabled":true,"keepBackups":3}}
> {"id":11,"method":"settings.set","params":{"backupMode":"zip"}}
< {"error":{"message":"backupMode must be archive or files."},"id":11}
```

### `repo.set`

Params `{"path": "...", "profile": "<profile id>", "scope": {"branches": ["main"], "tags": false}, "method": "mailmap"}`; every key but `path` is optional, and only the keys given change. `dirtyAction` is `skip`, `stash`, `asIs`, or `commit`; anything else fails with `dirtyAction must be skip, stash, asIs, or commit.`. The repository must be one added through `add`. `profile` is an id from `profiles.get`; `""` goes back to automatic. `scope` replaces the whole scope: `branches` left out means every branch, `tags` left out means `true`, so `{}` means everything. `method` is `rewrite` or `mailmap`. Every other field of the repository's entry in `repos.json` is kept as the Mac app wrote it. Returns `{"path": ..., "choices": {...}}`. Fails with `That profile doesn't exist.`, `method must be rewrite or mailmap.`, or `Add this repository first.`.

```
> {"id":5,"method":"repo.set","params":{"path":"/work/project","profile":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","scope":{"branches":["main"],"tags":false},"method":"mailmap"}}
< {"id":5,"result":{"choices":{"method":"mailmap","profile":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","scope":{"branches":["main"],"tags":false}},"path":"/work/project"}}
> {"id":10,"method":"repo.set","params":{"path":"/work/project","profile":"","scope":{},"method":"rewrite"}}
< {"id":10,"result":{"choices":{"method":"rewrite","profile":null,"scope":{"branches":null,"tags":true}},"path":"/work/project"}}
```

### `shutdown`

No params. Answers `{"ok": true}` once every request queued before it has finished, then the process exits 0. Requests sent after it are dropped.

```
> {"id":12,"method":"shutdown"}
< {"id":12,"result":{"ok":true}}
```

### Sidebar, run confirmation, and undo

| Method or key | Parameters | Result |
|---|---|---|
| `list` entries: `profileID` | | the profile each repository resolves to (saved choice, folders, default), or null with no `profiles.json` |
| `choices.include` | | "Include in the next run": true, false, or null for the default. Forgotten after a clean (also one whose push failed), push, combine, `takeRemote`, or `largeFiles.strip`, as the Mac app does |
| `repo.set` `include` | `path`, `include` | saves it |
| `undo.losses` | `path` | `date` (the undo point, or null) and `losses`, one line per branch or tag made or moved since the clean |
| `undo` `force` | `path`, `force` | `true` is "Undo Anyway": undo although `losses` is not empty. Uncommitted and untracked files still refuse |
| `run.plan` | `paths` (added repositories), `pushOnly` | `jobs`: `path`, `job` (`clean`, `commitClean`, `asIs`, `push`), `credit` (empty with no identity), `mailmap`; a repository set to skip its uncommitted changes is left out, and one with no `origin` counts as no push. Also `summary` (`noPush`, `rewrite`, `mailmapOnly`, `plainPushOnly`, `mixed`), `safetyCopies`, `rewrites`, `forcePushes`, `plainPushes`, `mailmapCleans`, `cleans`, `backupsEnabled` |
| `hooks.apply` | `on` (optional) | saves "Keep it clean as you commit" for every repository when `on` is given, then installs or removes hooks as the Mac app does; a repository's own `hook.set` choice wins, and turning it on records a hook already there as that choice, so turning it off keeps it. `failed` lists paths |
| `preview` `mailmap` | | the `.mailmap` lines a mailmap repository would get, or null |
| `share` `months` | | `month`, `tool` (`People` for no AI), `commits` |
| `settings.get` `hookAll`, `builtInAI` | | the setting above; the names of the built-in AI tools |

## Left out of version 1

- `settings.set`, `profiles.set`, and `repo.set` (profile, scope, How to Clean, uncommitted changes) exist.
- Secrets scan, large files, the AI share chart, hooks, GitHub sign-in, Not Yours status, and automatic cleaning.

## For the Windows app

1. Start the process once per app session with redirected stdin and stdout, no console window, and a UTF-8 encoding without a byte order mark on both streams. Read stderr (or redirect it) so its pipe never fills.
2. Send `hello` first; show `setup` items that are not `ok`, and refuse to continue when `protocol` is not 1.
3. Read stdout line by line. Match lines to requests by `id`. Lines with `event` are progress for the request with that id; the line with `result` or `error` ends it. Use a new id for every request.
4. Send one request, wait for its reply, then send the next. Send `cancel` while a long request runs; it is the only request answered out of order.
5. Send `shutdown` to end the session (closing stdin also works). The process finishes the running request first, so do not kill it while a clean is running. Do not let a child process you start inherit serve's stdin pipe, or closing it will not deliver end of file.
6. Put the same `--data-folder` in every launch so the list and profiles stay one set.
