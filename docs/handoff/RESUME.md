# RepoZest: Mac to Windows handoff

## RESUME HERE (mac-handoff, 2026-12-11)

**Agent:** Claude Code, Mac session. Handing the Windows work to a Windows PC.

**HEAD:** `55ec1501ab5f9239057cd699c9c17e8b16d64fb9` on `main` (branch `mac-handoff` adds only this file). Not merged to `main`. `.github/workflows` untouched.

**In flight:** Nothing running. The Windows app (WinUI 3 plus `RepoZest.Engine` client library) exists and drives `repozest serve`. No engine method work is half done.

**Done this block:** This file only. Everything below was read from the source and docs on the Mac. Nothing was compiled or run on Windows.

**Verified (checked, not reported):**
- The method list in section 1 matches the `case` labels in `Sources/RepoZestCore/Serve.swift` and `docs/design/serve-protocol.md`.
- `createExclusive` is `Sources/RepoZestCore/More.swift`, with a Windows branch behind `#if os(Windows)`. The Mac never compiles it.
- `.github/workflows/windows.yml` pins Swift 6.2 (`swift-6.2-release`) for both the `engine` and `app` jobs. `Package.swift` is `swift-tools-version:6.2`.
- The test bodies in section 4 were read in full.

**Reported only (not checked):**
- That these 16 tests fail on Windows. I saw no failure output. Section 4 is a reading of the code, not a Windows run.
- Whether the Store allows a bundled Python interpreter. `windows-ui.md` says to check; I did not.

**Next move:** On the PC, run `logRedactsCredentialsSplitAcrossReads` alone and read which `#expect` fails (section 4, first row). Then apply the section 4 verdicts. Then build the next engine method (section 5), which needs a Mac session.

**Do not stage:** `.github/workflows/*` (a Swift version change needs the owner's OK). Anything under `Sources/` that a test fix does not need. `docs/design/serve-protocol.md` until the method in section 5 is implemented there (that file documents only what exists).

**Watch out:**
- The repository is public. No tokens, emails, account names, or machine paths in commits, logs, or test output you paste.
- A test marked `#if !os(Windows)` hides it from CI for good. Gate the smallest piece (a mode line, not the whole test) wherever the rest still means something.
- The Mac app and `serve` share `repos.json`. Never run both at once against one data folder.

---

## 1. Bridge methods today, and what still needs engine work

**Exist now (protocol 1, 18 methods):** `hello`, `list`, `add`, `remove`, `scan`, `inspect`, `preview`, `clean`, `undo`, `combine`, `cancel`, `worktrees.list`, `worktrees.remove`, `profiles.get`, `settings.get`, `settings.set`, `repo.set`, `shutdown`.

**Still need engine work**, in the order of `docs/design/windows-ui.md`, Part 2, "Order of work", step 3. Each is a Mac session with tests, then the Windows screen:

1. **Dirty choices.** The per-repository uncommitted-changes action (Skip; Set aside, clean, put back; Force-push as is; Commit everything). Today `clean` refuses a dirty repository.
2. **Push and auto-push.** Push Only, Auto-Push, Retry Failed Pushes.
3. **Failure statuses and verification.** Too large, branch protection, sign-in failed, push failed, behind, cleaned elsewhere, and the four-line Verification card.
4. **Run plan and report.** The run confirm sheet, run results, Export Report, Copy Note for Collaborators.
5. **Profiles write and claim.** `profiles.set`, Find My Other Addresses, This Is Me.
6. **Restore, hook, secrets, large files, AI share, trial run.** Restore from Backup, the commit hook, the secrets scan, Strip Files Over 95 MB, the AI chart and Share, Test in a Copy.
7. **GitHub.** Sign-in, visibility and fork pills, contribution graph, Clean on GitHub, Add from GitHub.
8. **Watching and settings.** Not Yours and Older Copies, tray counts, check interval, scheduled cleaning, Cleaning and General settings tabs, backup usage, diagnostics.

The Windows screens that need no new method (look, header, How to Clean, Preview, Undo, Authors list, worktrees, backup settings) are step 2 of that list and can proceed now.

## 2. Windows engine state, seen from the Mac

**Built and covered on the Mac side:**
- `repozest serve` (Windows stdio, no BOM) and the `RepoZestCLI` product, which builds as `RepoZestCLI.exe` on Windows.
- `#if os(Windows)` branches in `Tool.swift` (programs found only through absolute PATH entries, `.exe` and `.com` only), `Engine.swift` (`isLink` reads reparse tags, so junctions count as links; folder walks never follow them; restore moves the old folder aside, then to the Recycle Bin through `SHFileOperationW`; file-copy backups), `Safety.swift`, `Extras.swift` (commit hook: a `commit-msg.exe` counts as someone else's hook; a Python launcher script), `Migration.swift`, `GitHub.swift` (Credential Manager), `Worktrees.swift`, `Timing.swift`.
- Windows-only tests in `Tests/RepoZestCoreTests/WindowsPortTests.swift` (junctions never followed, a `Locked` helper that holds a handle, a `unix()` helper that finds Git for Windows' `usr\bin` tools).
- CI: `.github/workflows/windows.yml`, jobs `engine` (build and `swift test`) and `app` (engine, then `dotnet build` and `dotnet test` of `windows/RepoZest.sln`; integration tests run when `REPOZEST_ENGINE` is set).

**Never built on Windows: the `createExclusive` Windows branch** (`More.swift`). It calls the C runtime's `open(path, O_WRONLY | O_CREAT | O_EXCL, Int32(mode))` and wraps the result in `FileHandle(fileDescriptor:closeOnDealloc:)`. The Mac writes it blind. Check on Windows:
- It compiles at all (the C runtime may want `_open` and `_S_IREAD` or `_S_IWRITE`, not mode bits like `0o600`).
- Bytes round-trip exactly. The C runtime opens in text mode unless `O_BINARY` is given, so confirm there is no LF to CRLF change. Add `O_BINARY` if the symbol is available.
- A mode without the owner write bit (for example `0o444`, which the secret put-back can pass) may create a read-only file. The write on the open descriptor should still work; check it does.
- Who calls it: `saveAsideModes` (`0o600`) and `putBack`'s `restoreHeld` (the held file's own mode). Every test in section 4 that holds a secret goes through it.

**Open engine question the reading raised (not a test):** `removeSecrets` and `putBack` call `createSymbolicLink` for a secret that is a link. On Windows that needs Developer Mode or admin rights, so a repository with real symlinks (Git for Windows with `core.symlinks`) would throw at put-back. Decide: log and skip links on Windows, or document the requirement. File it with the engine backlog; do not fix it inside a test change.

## 3. The two open questions at the end of `windows-ui.md`

**Python: require python.org's, do not bundle (for now).** Reasons: the brief already decides it ("Python comes from python.org", and the Words table says so); `hello.setup` already reports Python with a fix button, and the user needs Git for Windows anyway, so one more setup line is not a new class of step; a bundled interpreter makes every Python security patch a Store resubmission; and `git-filter-repo` needs only the standard library. The cost is a first-run step, which hurts conversion, so make the setup item's fix button open the download page. Two things to check before locking it: the Store's rules for bundled interpreters (not checked here), and that the engine's "absolute PATH, `.exe` only" lookup does not pick up the Microsoft Store `python.exe` stub in `WindowsApps` (it is a zero-byte alias, not a real interpreter). Revisit bundling only if first-run setup completion is measurably the leak.

**Windows CI to a newer Swift: no, not now.** `windows.yml` pins 6.2 and `Package.swift` needs 6.2. Moving buys nothing until the 16 failures are sorted and `createExclusive` has compiled once; a toolchain change on top would blur which change broke what. Move only for a concrete reason (a fix you need), as its own change, with the owner's OK, since it is a workflow edit. This handoff does not touch the workflow.

## 4. The 16 failing tests

Verdicts are from reading each test and the code it calls. None is confirmed against a Windows failure message. Rule of thumb used: a test whose whole point is a POSIX mode bit or a symlink gets `#if !os(Windows)`; a test with a Windows analogue gets a Windows branch; a test I cannot explain by reading is not skipped until you see why it fails.

**Look at first: `logRedactsCredentialsSplitAcrossReads` (`EngineTests.swift`).** Not POSIX-only, so do not skip it. The engine code is platform-neutral: `Tool.run` logs whole lines only (it cuts at LF or CR), so a credential split across two reads is joined before `redact` runs. What the test adds is a shell script that calls `sleep` with the child's PATH limited to absolute entries; `unix("sh")` finds Git's `sh.exe`, but `sleep` may not be on that PATH. If `sleep` is missing, `sh` prints an error line, and the first half of the URL goes out unredacted, which would match a failure. Run it alone and read the assertion:
- Fails on `contains("https://github.com/o/r")` and the log shows a `sleep` error: a test harness problem. Fix the test (a splitter that needs no external tool), keep it on Windows.
- Fails on `!contains("sec")` with no `sleep` error: a real engine bug in the Windows read path, and a credential leak into the log. Treat as 🟠P1, fix before any release.

| # | Test | Verdict | Why | Action |
|---|---|---|---|---|
| 1 | `logRedactsCredentialsSplitAcrossReads` | Undetermined | See above | Run first |
| 2 | `aHeldExecutableSecretKeepsItsExecuteBitThroughPutBack` | Skip | Asserts `0o755`; Windows has no execute bit | `#if !os(Windows)` |
| 3 | `anUntrackedExecutableSecretKeepsItsExecuteBit` | Skip | Asserts `mode & 0o111` | `#if !os(Windows)` |
| 4 | `aTrackedSecretKeptAt0600ComesBackAt0600...` | Skip | The point is mode `0600` and the umask | `#if !os(Windows)` |
| 5 | `aRestoredFileWithAnUnreadableMode...` | Skip | Needs a mode like 0000; Windows has only a read-only flag | `#if !os(Windows)` |
| 6 | `aSavedModeForAFileThatIsGoneOrIsALinkIsSkippedAndNeverFollowed` | Skip | chmod-through-a-link, plus a symlink | `#if !os(Windows)` |
| 7 | `aSecretThatIsALinkComesBackAsALink...` | Skip | `createSymbolicLink` needs privilege; see the engine question in section 2 | `#if !os(Windows)` |
| 8 | `aDanglingSecretLinkIsRestoredAsALink` | Skip | Same | `#if !os(Windows)` |
| 9 | `aSymlinkOnDiskIsNeverRemovedOrRecreatedByPutBack` | Skip | Same | `#if !os(Windows)` |
| 10 | `aFailedWriteBackKeepsTheEditedSecretOwnerOnly...` | Skip | Forces the failure with `chmod 0o555` on the repo folder, which Windows ignores, so no failure occurs; it also asserts `0o077` | `#if !os(Windows)` |
| 11 | `aThrowAfterTheHoldStillPutsTheNestedSecretBackAtItsMode` | Keep, gate one line | Content restore, folder recreate, and "ref kept" are platform-neutral; only `mode == 0o755` is POSIX | `#if !os(Windows)` around that one `#expect` |
| 12 | `aDifferentFileAtThePathKeepsTheSavedCopyAndTheWarningNamesIt` | Keep, gate two lines | The keep-folder behavior is neutral; the two `& 0o077` lines are POSIX | Gate those lines. If it still fails, see row 14 |
| 13 | `aScanOrTrimNeverDeletesThroughALinkedUndoFolder` | Windows branch, do not skip | The protection matters on Windows: `undoFolderIsPlain` uses `isLink`, which reads reparse tags, so a junction counts. Only the test's `createSymbolicLink` needs privilege | Use the `junction()` helper from `WindowsPortTests.swift` on Windows |
| 14 | `leftoverSavedCopiesAreNamedInTheLog...` | Probably a test fix | No POSIX call. It compares the log against `"\(f.repo)/.git/repocleaner/keep-old"`, but the engine logs the path Git returns (`--git-dir`, forward slashes, possibly a long or short form) | Compare with `Tool.canonicalPath` on both sides. If the text still differs, it is an engine bug |
| 15 | `venvNamesInGitAndTrackedFilesAreBackedUp` | Test fix, do not skip | No POSIX call. Files mode lists paths from `FileManager.enumerator`, which uses backslashes on Windows, so `contains("refs/heads/fix/venv")` fails. The two negative asserts (`dep.js`, `.venv/lib`) would pass vacuously | Replace `\` with `/` in the listing before the asserts, so the negatives mean something again. The engine's skip logic (`skippedFolders`) uses `/` paths and is not implicated |
| 16 | `aScopedRunDropsTheSavedCopyWhenTheStashStillHoldsTheSameEdit` | Undetermined | No POSIX call, no path compare. Expects the keep folder gone when the set-aside ref still holds the same bytes. Candidates: `asideCopy` or `catFileBatch` returning different bytes on Windows, or removing the keep folder failing | Run alone, print `keepFolders` and the log. If the folder remains, treat as a real engine bug in the keep-folder cleanup (🟠P1: a saved secret copy is left on disk) |

**Count:** 9 skips (rows 2 to 10), 2 gate-a-line (11, 12), 1 Windows branch (13), 2 test fixes (14, 15), 2 undetermined (1, 16). **Real engine bugs confirmed: none.** Rows 1 and 16 are the two that could be.

Skipping rows 2 to 10 leaves the "never follow a link, never widen a mode" behaviors tested only on the Mac. Windows' own link rule is covered by `junctionsAreNeverFollowed`; the permission rules have no Windows meaning.

## 5. The next engine method: dirty choices

First item of Part 2, step 3. It unblocks the Next Run card (Include in next run, the four uncommitted-changes choices, Clean Now, Push Only). Today `clean` refuses a repository with tracked changes (`Files changed after RepoZest checked this repository...`), and `add` writes `"dirtyAction": "skip"`, the field the Mac app already reads. The Mac's values are `skip`, `stash`, `asIs`, `commit` (`DirtyAction` in `Sources/RepoZest/AppModel.swift`).

**Proposed shape**, to be added to `docs/design/serve-protocol.md` when implemented (it is not there yet). Everything is additive; `protocol` stays 1.

- `choices` (on `list` entries and `inspect`) gains `dirtyAction`: `skip`, `stash`, `asIs`, or `commit`. Always present; `skip` when unset, as `add` writes it today.
- `repo.set` gains an optional `dirtyAction` with the same four values. Others fail with `dirtyAction must be skip, stash, asIs, or commit.`. Only the keys given change.
- `clean` on a repository with uncommitted changes to tracked files acts on the saved choice instead of refusing:
  - `skip`: fails with `error.code: "dirty"` and the existing message; nothing changes. The client shows Skipped.
  - `stash`: set aside (`setAside`), clean, put back (`putBack`), as the Mac does. Sends the usual `log` and `status` events. Leftover-aside rules in the protocol file still apply first.
  - `commit`: commit everything, then clean.
  - `asIs`: no clean; force-push as is when `push` is true. The result adds `"cleaned": false`.
- The `clean` result gains `cleaned` (`true` for every path but `asIs`). Nothing is renamed or removed.

Reuse the engine's `setAside` and `putBack`; do not reimplement either in C#. Tests go in `ServeTests.swift` and, for the client, `MainViewModelTests.cs`. The Windows put-back goes through `createExclusive`, so land the section 2 check first.
