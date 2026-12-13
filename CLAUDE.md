# RepoZest

A Mac app and Swift engine that rewrites a repository's Git history (AI co-author lines, wrong identities), with a Windows app in progress. This repository is **public**: never put tokens, email addresses, account names, or machine paths in a commit, a comment, or a test.

## Start every session

1. `git pull`, then read the newest block in `docs/handoff/RESUME.md`. It is the source of truth for the exact next move. Repository evidence beats it if they disagree.
2. Before you stop, add a new block at the top of that file, commit it, and push the branch. Format and rules are in the file.

## Where things are

| What | Where |
|---|---|
| Engine (Swift): all Git decisions | `Sources/RepoZestCore` |
| Mac app | `Sources/RepoZest` |
| Windows app (C# WinUI 3) | `windows/`, see `windows/README.md` |
| What the Windows app must match | `docs/design/windows-ui.md` (read first), then `windows-help.md` |
| Engine and app protocol (JSON over stdin and stdout) | `docs/design/serve-protocol.md` |
| Tests | `Tests/RepoZestCoreTests` |

## The Windows goal

Feature parity with the Mac app, and the same look: colors, fonts, icons, wording. The Mac Swift is the specification. When a design doc and the Swift disagree, the Swift is right. Words differ only where `windows-ui.md` lists the substitutions (Finder to File Explorer, and so on). Where native Windows styling and the Mac look disagree, the Mac look wins.

## Safety invariants

Invariants (tests guard each):
- Never run filter-repo with tracked changes (untracked files are safe: its cleanup is reset --hard, and a rewrite only removes paths); never rewrite without a verified undo bundle (and a checked backup when backups are on); never push an unverified rewrite.
- Never force-push over remote commits not in the local branch.
- Repos not yet chosen by the user are untrusted: no `git status` on them, and every git call disables `core.fsmonitor` and `log.showSignature`.
- Repos marked Not Yours (the remote refuses a dry-run push) are never cleaned or pushed.
- A profile claims only its own addresses; another profile's addresses are kept like anyone else's.
- AI matching is by bot identity, never by a person's name. Swift `Rules` and the Python callbacks must decide identically.
- Re-signing signs only commits whose author and committer are both you. Secrets are masked everywhere they are shown.
- The commit hook never replaces a hook it didn't write.
- Protection lifted for a push is saved to disk first and always put back (at next launch if interrupted); from rulesets only the force-push rule is lifted, never the whole ruleset.
- Self-update installs only an app that meets the running copy's designated requirement and bundle ID; ad hoc builds never self-install.
- `repozest` CLI ships in Contents/Helpers and reads the same profiles.json, repos.json, and defaults suite as the app.
- Automatic cleaning touches only commits not on origin and never pushes.
- The published AI list contributes only exact addresses and GitHub [bot] names.
- The Finder extension is sandboxed and read-only: it reads finder.json from the App Group container `Y9UCS5F3PM.com.leftwardlabs.repozest` (no file-path exceptions), never runs git. `scripts/build.sh` unregisters the staging copy so only /Applications is registered.
- No telemetry or crash reporting. Network use is git (fetch, push, the dry-run push probe), the GitHub API, and the once-a-day update check and published AI list fetch. Export Diagnostics is the only diagnostic signal, and the user sends it by hand.

## Rules that save time

- **The Windows app makes no Git decisions.** If a feature has no bridge method in `serve`, the method is added to the engine on the Mac side with tests before the screen is built. Never reimplement a rule in C#.
- **Never run Add, Clean, rewrite, or push on a real repository** from a test or a trial. Make a throwaway repository with the author `Sam Owner <sam@example.com>`.
- **Do not merge to `main`.** Work on a branch and push it. Do not edit `.github/workflows`, bump versions, tag, or publish; those need the owner.
- **US English, no em-dashes** in code comments, docs, commit messages, and replies.

## Build and test

Swift engine, from the repository root:

```
swift build --product RepoZestCLI
swift test
```

On a Windows PC with more than one Swift install, `swift test` can fail to start with "platform 'android' already registered". Use `swift test --build-system native`.

Windows app, from the repository root (needs .NET 10 SDK, Git for Windows, and Python from python.org; the Store's Python does not work):

```
$env:REPOZEST_ENGINE = "<full path to the built RepoZestCLI.exe>"   # PowerShell
dotnet build windows/RepoZest.sln -c Release -p:Platform=x64
dotnet test windows/RepoZest.Engine.Tests/RepoZest.Engine.Tests.csproj -c Release -p:Platform=x64 --no-build
dotnet run --project windows/RepoZest.App/RepoZest.App.csproj -c Release -p:Platform=x64
```

## Windows test pitfalls

- Tests that check file contents must not assume `\n`. Python text mode and git's `core.autocrlf` both write `\r\n` on Windows. Write bytes from callbacks, and set `core.autocrlf` false in fixture repositories.
- Symlinks, execute bits, and `chmod` do not behave as on macOS. Skip such tests with `#if !os(Windows)` and say why in a comment, or write a Windows version.
- Quote paths with spaces and non-ASCII names in every command a test runs.
