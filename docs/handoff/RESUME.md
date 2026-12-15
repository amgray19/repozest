# RESUME HERE: cross-machine handoff

This file is the one place a session on the Mac and a session on Windows hand work to each other. Git carries it, so `git pull` is the whole sync.

## Rules

1. **Read the newest block first**, before changing code. It is the block at the top of "Blocks" below.
2. **Add a new block at the top on every pause, shutdown, or handoff**, then commit and push it. Never edit an earlier block; a newer one supersedes it.
3. **Repository evidence beats the block.** If HEAD, the files, or a test result disagree with it, trust the repository and say so in the new block.
4. **`checked:` means you measured it yourself** (test output, a count, a rendered screen). Anything you are passing along goes under `reported only:`.
5. **Next move is one action.** Start it with `_needs you_` when the owner has to act.
6. **Nothing private goes here.** This repository is public: no tokens, no email addresses, no machine paths outside the repository, no account names.
7. **Write `none` rather than omit a field.**

## Template

Copy this to the top of "Blocks" and fill it in. Get the HEAD line from `git log -1 --format="%h"` and `git branch --show-current`; do not type the sha by hand.

```
## RESUME HERE (<machine: Mac|Windows> <command> YYYY-MM-DD HH:MM)
- **Agent:** claude|codex · <model>
- **HEAD:** <short sha> · <branch>
- **In flight:** what is mid-air, with repository-relative paths in backticks.
- **Done this block:** one bullet per item; add `[uncommitted]` to anything not in a commit.
- **Verified:** `checked:` ... · `reported only:` ...
- **Next move:** ONE exact action. `_needs you_` first if the owner must act.
- **Do not stage:** dirty paths that are not yours, or `none`.
- **Watch out:** running processes, CI state, gates, blockers, or `none`.
```

## Blocks

## RESUME HERE (Windows gn 2026-12-14)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** nothing
- **Done this block:** fixed the two P2 bugs (commit hook ownership, `check-mailmap` options); release `windows-v1.0.1` published from 5994198, not marked latest; Windows download buttons live on leftwardlabs.com/repozest.
- **Verified:** `checked:` 403 Swift and 109 .NET tests; core audit gate passes at 5994198; packaged 1.0.1 cleaned a throwaway repository from a fresh extraction; public download returns 200; live page has the buttons. `reported only:` none. Not tried on a PC without developer tools; Mac not built.
- **Next move:** _needs you_: try the 1.0.1 zip on a second PC.
- **Do not stage:** `dist/`
- **Watch out:** never mark a Windows release latest. The website button links the tag, so bump it each release. An MSIX still takes its version from `Info.plist` (1.0); fix before any Store submission (backlog STORE-s1-001). The branch is not merged to main.

## RESUME HERE (Windows 2026-12-14, Windows 1.0 released)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** nothing
- **Done this block:** all 17 audit dimensions clean at df79483; privacy policy published on main and leftwardlabs.com; release `windows-v1.0` published from df79483, not marked latest so the Mac updater and download link stay on `v1.0`.
- **Verified:** `checked:` 402 Swift and 109 .NET tests; packaged build launched from a fresh extraction and cleaned a throwaway repository; public download returns 200. `reported only:` none. Not tried on a PC without this one's tools; Python install manager untested on a real install; Mac not built.
- **Next move:** _needs you_: try the released zip on a second PC.
- **Do not stage:** `dist/`
- **Watch out:** never mark a Windows release latest (the Mac updater takes any .zip from latest). Seven dimensions are not calibrated on Windows. The branch is not merged to main.

## RESUME HERE (Windows 2026-12-13, audit stage 4 fixed)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** the owner's hands-on pass
- **Done this block:** fixed the confirmed security and network findings: UTF-16 key scanning and removal at every path, unattended write probes open no sign-in window and skip Windows file shares, full paths for launched programs, no build paths in the Windows package.
- **Verified:** `checked:` 390 Swift and 95 .NET tests pass on Windows; packaging passes. `reported only:` none. Mac not compiled or tested. The 30 Mac help translations were written by the agent.
- **Next move:** _needs you_: review `PRIVACY.md` (untracked on the Windows PC, linked from About), then commit it; then build and test on the Mac.
- **Do not stage:** `dist/`, `PRIVACY.md` until reviewed
- **Watch out:** commits on this branch before 2026-12-13 afternoon carry a personal author email; the owner decides on a rewrite before merging. Audit stages 5 to 7 have not run.

## RESUME HERE (Windows 2026-12-13, audit stage 3 fixed)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** the owner's hands-on pass
- **Done this block:** fixed the confirmed findings of the state and failure audits and their reviews: stopped requests answer `Stopped.`, set-aside changes and origin settings survive a killed clean, a per-repository rewrite lock, `repos.json` locked, secret values no longer written to disk.
- **Verified:** `checked:` 380 Swift and 93 .NET tests pass on Windows; Release build clean. `reported only:` none. Mac not compiled or tested, including `FileLock.swift` and the lock in `AppModel.swift`.
- **Next move:** _needs you_ (Mac session): build and test on the Mac before any release; several fixes are in the shared engine.
- **Do not stage:** `dist/`
- **Watch out:** the Mac app writes `repos.json` without the new lock. Audit stages 4 to 7 have not run.

## RESUME HERE (Windows 2026-12-13, audit re-check fixed)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** the owner's hands-on pass; audit stage 3 (state, failure)
- **Done this block:** fixed the findings of the re-check of stages 1 and 2 and of its review. Highlights: a damaged repository inside another never reaches the outer one; a clone is recycled only when everything in it is on the remote; backups of a damaged repository can be listed and restored.
- **Verified:** `checked:` 360 Swift and 83 .NET tests pass on Windows; Release build clean. `reported only:` none. Mac not compiled or tested; new strings in the locale files have no native-speaker review.
- **Next move:** _needs you_ (Mac session): build and test on the Mac, run `scripts/strings.py --check`, and make `AppModel` add use `Workspace.root` so a damaged nested folder can't add the outer repository.
- **Do not stage:** `dist/`
- **Watch out:** `windows/package.ps1` changed and was only syntax-checked. An outdated commit hook is rewritten at the next add or hook setting change, not at launch.

## RESUME HERE (Windows 2026-12-13, combine-then-clean loop fixed)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** the owner's hands-on pass
- **Done this block:** fixed the loop where a repository with unpushed commits, once cleaned, was told to combine with the remote again and again. Undo points now record which remote tips each branch held (`.has` file beside the bundle), because the rewrite deletes the old commits.
- **Verified:** `checked:` 345 Swift tests pass on Windows; the new test fails without the fix; reviewer approved. `reported only:` none. Mac not compiled or tested.
- **Next move:** _needs you_ (Mac session): build and test on the Mac; this bug is in the shared engine, so the Mac app needs this commit before its next release.
- **Do not stage:** `dist/`
- **Watch out:** a repository already stuck from a clean made before this commit stays stuck (its undo points have no `.has` record).

## RESUME HERE (Windows 2026-12-13, audit stages 1 and 2 fixed)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** the owner's hands-on pass on the .NET 10 build
- **Done this block:** fixed the confirmed findings of the feature-gap, dependency, data-migration, and round-trip audits. Windows now targets .NET 10 and Windows App SDK 2.7.2, and ships third-party license notices.
- **Verified:** `checked:` 344 Swift and 75 .NET tests pass on Windows; Release build clean; the app launches. `reported only:` none. Mac not compiled or tested (engine changes apply there). One .NET test run hung once, cause unknown; use `--blame-hang --blame-hang-timeout 120s` if it recurs.
- **Next move:** _needs you_ (Mac session): build and test on the Mac; move the "edited on GitHub since it was read" check into `GitHub` so the Mac app uses it too.
- **Do not stage:** `dist/`
- **Watch out:** open minor items: `repozest clean` does not refuse on an unreadable `profiles.json`; two doc comments in `MainViewModel.cs` sit on the wrong methods; two texts in `windows/licenses/SOURCES.txt` come from a branch, not a tag; recycle on a drive with no Recycle Bin is untested.

## RESUME HERE (Windows 2026-12-12, missing Mac features added)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** the owner's hands-on pass with throwaway repositories
- **Done this block:** Windows now has include checkboxes, failed-push banner, filters, Auto-Push and Push Only, Undo Anyway, new statuses and progress, full preview, AI share card, commit hook setting, run confirmation, and window sizing. New serve methods `undo.losses`, `run.plan`, `hooks.apply` (see `docs/design/serve-protocol.md`). Reviewed and fixed.
- **Verified:** `checked:` 335 Swift and 68 .NET tests pass on Windows; main window opens. `reported only:` none. Not checked on screen: share image, spinning icon, chart axes, dialogs. Mac suite not run.
- **Next move:** _needs you_ (Mac session): run the Mac tests; in the Mac app, stop a push as is from uploading ticked secrets, and do not count a repository with no origin as a force-push in the run confirmation.
- **Do not stage:** `dist/`
- **Watch out:** none.

## RESUME HERE (Windows 2026-12-12, safety review fixes)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** fixed a Windows review's findings: a second dialog crashed the app; Run never sent ticked secrets; Stop, fork auto-push, Quit while busy, stale results, Undo confirmation, and a `;` injection into Windows Terminal. Engine: archive backups with `'` or `{a,b}` in the path; push as is now refuses ticked secrets; .mailmap push as is no longer force-pushes.
- **Verified:** `checked:` Windows Swift and .NET suites pass; Release build clean. `reported only:` none. Window code was not exercised in the running app. Mac suite not run (engine changes in Workspace and Serve apply to Mac too).
- **Next move:** _needs you_ (Mac session): add the same guard to the Mac app's own as-is job in `Sources/RepoZest/AppModel.swift`, which still pushes ticked secrets without saying so, and run the Mac tests.
- **Do not stage:** `dist/`
- **Watch out:** Windows still lacks "Undo Anyway" (needs `undo.losses` and `undo {force}` in serve) and a remembered include choice (needs `choices.include` in `list` and `repo.set {include}`). Missing Mac screens and controls are the next stage of work.

## RESUME HERE (Windows 2026-12-12, backups of non-ANSI file names)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** the owner's hands-on pass with throwaway repositories
- **Done this block:** archive backups crashed Windows' tar.exe on file names outside the ANSI code page (Cyrillic). Windows now uses Git for Windows' GNU tar with `--force-local --no-wildcards`.
- **Verified:** `checked:` 323 Swift and 51 .NET tests pass on Windows; a throwaway repository with Cyrillic names cleans with backups on. `reported only:` none. Mac suite not run (Swift changes in Tool, Timing, Engine; no behavior change intended off Windows).
- **Next move:** finish the hands-on pass. Then, on both platforms: add `noreply@openai.com` (Codex) to the built-in AI list if the owner says yes; and in the Combine message for a branch with nothing to replay, offer to update the branch instead of pointing to Terminal (seen when another clone had already cleaned and pushed).
- **Do not stage:** `dist/`
- **Watch out:** restore of an archive backup now also goes through GNU tar.

## RESUME HERE (Windows 2026-12-12, Mac Help needs the same changes)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** the owner's hands-on pass on Windows
- **Done this block:** Windows Help bulleted lists are indented.
- **Verified:** `checked:` the app builds with no warnings. `reported only:` none; the indent has not been seen.
- **Next move:** Mac session, update `Sources/RepoZest/HelpView.swift` (owner asked 2026-12-12):
  1. Under AI Tools Recognized, after "Settings > Cleaning lists the tools it recognizes.", add the two bulleted lists exactly as in `docs/design/windows-help.md` ("Built in" and the published-list tools).
  2. Indent bulleted lists.
  3. Check that long topic names, such as the one for the menu bar, Finder, and Terminal, are not cut off in the Help sidebar (they were on Windows).
  Changing the Help string also means updating the string catalog and translations (`scripts/strings.py --check`).
- **Do not stage:** `dist/`
- **Watch out:** the tool list is typed by hand from `Rules.builtInAI` and `ai-identities.json`.

## RESUME HERE (Windows 2026-12-12, Help topic names and AI tool list)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** the owner's hands-on pass; check 1 (main window and Help) done apart from these two fixes
- **Done this block:** long Help topic names wrap; AI Tools Recognized lists the tools as bullets (Windows Help only).
- **Verified:** `checked:` 322 Swift and 51 .NET tests pass before these edits; the app builds with no warnings after them. `reported only:` the owner found the rest of the main window and Help good.
- **Next move:** confirm the two Help fixes, then tray menu and notifications.
- **Do not stage:** `dist/`
- **Watch out:** the tool list is typed by hand from `Rules.builtInAI` and `ai-identities.json`; update it when either changes. `HelpView.swift` does not have the list, so a Mac session should add it or decide not to.

## RESUME HERE (Windows 2026-12-12, dialogs and Help on the backdrop)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** every dialog and the Help window sit on the blue backdrop, buttons included; the Run dialog fits "Clean Without Pushing"; About has a centered Close button that takes the focus.
- **Verified:** `checked:` 51 .NET tests pass on Windows; Settings, About, the three-button Run dialog, and Help seen in window captures (dark theme). `reported only:` none. Light theme not seen. Swift suite not rerun (no Swift changes). Mac suite not run.
- **Next move:** _needs you_ on a Mac, run `swift test` on `windows-handoff`, then compare the two apps side by side.
- **Do not stage:** `dist/`
- **Watch out:** painting a dialog's inner `DialogSpace` grid loads the image but never shows it; paint `dialog.Background` instead. The Help window text looks like a different font from the main window; not yet checked against the Mac.

## RESUME HERE (Windows 2026-12-12, Swift suite green on Windows)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** fixed the 12 failing Swift tests on Windows; restoring a symlinked secret no longer warns falsely when Windows returns the target with backslashes; author pills are centered; the sidebar footer has the Edit button the Mac has.
- **Verified:** `checked:` 322 Swift tests and 51 .NET tests pass on Windows (the .NET run needs the debug engine; the fake GitHub override is ignored by release builds); the pill's center matches its row through UI Automation. `reported only:` none. The Edit button's pencil icon has not been seen. Mac suite not run.
- **Next move:** _needs you_ on a Mac, run `swift test` on `windows-handoff`, then compare the two apps side by side.
- **Do not stage:** `dist/`
- **Watch out:** needs a person: tray menu and notifications, a Narrator pass, a keyboard walk, real 150% scaling, real GitHub sign-in, the Store listing and package identity.

## RESUME HERE (Windows 2026-12-12, only Mac and hands-on work left)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** run results open after a run of several repositories, Last Backup shows its date, Windows paths in scan results, wider results dialog, packaged File Explorer menu entry (`windows/shell`).
- **Verified:** `checked:` 51 .NET tests pass; scan results, run results, and backup card screenshots read; the registered package's menu command, called from a script, added a throwaway folder to the running app; no clickable control on the main or Settings screens is skipped by Tab apart from the window buttons; layout at 853 px wide (what 1280 becomes at 150%) does not clip the detail cards. `reported only:` none. The menu entry has not been seen in File Explorer. Mac suite not run.
- **Next move:** _needs you_ on a Mac, run `swift test` on `windows-handoff`, then compare the two apps side by side.
- **Do not stage:** `dist/`
- **Watch out:** needs a person: tray menu and notifications, a Narrator pass, a keyboard walk, real 150% scaling, real GitHub sign-in, the Store listing and package identity.

## RESUME HERE (Windows 2026-12-12, screens checked and MSIX built)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** scan result pills, Profiles Revert, rotating log, Not Yours and Older Copy icons, Settings tab order, dialogs follow the window theme, plural graph line, parity screenshots in both themes, `package.ps1 -Msix`.
- **Verified:** `checked:` 50 .NET tests pass; main, detail, Not Yours, Settings, GitHub card, and Add from GitHub screenshots read in light or dark, GitHub ones against a local stand-in; the registered package launched, its `repozest` alias answered, and it was removed. `reported only:` none. The scan results dialog, Run confirm and results, tray menu, and notifications have not been looked at. Never run against real GitHub. Mac suite not run.
- **Next move:** _needs you_ on a Mac, run `swift test` on `windows-handoff`, then compare the two apps side by side.
- **Do not stage:** `dist/`
- **Watch out:** still not done: a packaged File Explorer menu entry (needs a shell extension), the Store listing and real package identity, keyboard-only, Narrator, and 150% scaling passes.

## RESUME HERE (Windows 2026-12-12, end of the parity build)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** `access.check` and `copies.check` with the Not Yours and Older Copy statuses, the Verification card, `windows/package.ps1`.
- **Verified:** `checked:` 48 .NET tests pass; full Swift suite on Windows ran 323 tests with 12 failing, all symlink, file-mode, or path cases that failed before this work; the packaged folder starts with only Git and Python on PATH. `reported only:` none. The screens added after the Help and Safety work have never been seen or clicked. Never run against real GitHub. Mac suite not run.
- **Next move:** _needs you_ on a Mac, run `swift test` on `windows-handoff`, then compare the two apps side by side.
- **Do not stage:** none
- **Watch out:** still not done: MSIX and the Store listing (publisher identity), keyboard-only, Narrator, and 150% scaling passes, side-by-side comparison. Smaller known differences: scan results have no pills, the Profiles tab has no Revert, and the log is not rotated to disk.

## RESUME HERE (Windows 2026-12-12, parity table sweep)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** contribution graph line, Measure Space Used, full Help for built features, notification-area menu with names and Check Now, quit refused mid-run, Copy Message, Add from GitHub finds copies on this PC and can recycle a clone after it is pushed.
- **Verified:** `checked:` 48 .NET tests pass; recycling a throwaway folder puts it in the Recycle Bin. `reported only:` none. The new dialogs and buttons have not been clicked or seen. Mac suite not run.
- **Next move:** packaging (MSIX layout, `repozest` alias).
- **Do not stage:** none
- **Watch out:** the recycle-after-push marks live in `%APPDATA%\RepoZest\recycle-after-push`.

## RESUME HERE (Windows 2026-12-12, remaining actions)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** `takeRemote` and `autoClean` in serve (`behind` and `rewritten` codes); Update from Remote, Use Remote Version, scheduled cleaning of unpushed commits, Auto-Push, Retry Failed Pushes, hooks for every repository, Export Diagnostics, Open Remote and Branch Settings, Save Image.
- **Verified:** `checked:` 48 .NET tests and the targeted Swift tests pass; the menu items are present in the running app. `reported only:` none. None of the new buttons has been clicked, and Update from Remote has no test of its own. Mac suite not run.
- **Next move:** bring Help up to date with these features.
- **Do not stage:** none
- **Watch out:** the screen was asleep, so nothing added since the GitHub work has been seen.

## RESUME HERE (Windows 2026-12-12, GitHub)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** `github.*` serve methods (sign in by token or browser, repository facts, Add from GitHub, text cleanup, push through branch protection, restore at launch) and their screens: Settings > GitHub, File > Add from GitHub, the GitHub card, "Allow Force Push and Push".
- **Verified:** `checked:` 48 .NET tests pass, one of them running the GitHub flow end to end against a stand-in on 127.0.0.1; the Settings tab's controls are present in the window. `reported only:` none. Not seen on screen (the display was asleep), never run against real GitHub, browser sign-in not exercised, Mac suite not run.
- **Next move:** _needs you_ sign in under Settings > GitHub with the real account and try Add from GitHub.
- **Do not stage:** none
- **Watch out:** unlike the Mac, Add from GitHub doesn't look for copies already on this PC or offer to trash the clone after pushing. The GitHub card has no contribution graph check. Not built: MSIX and the Store listing.

## RESUME HERE (Windows 2026-12-12, AI list, estimate, File Explorer)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** `ai.refresh` (published AI list), `backup.estimate` and backup speed in the Run dialog, "Clean with RepoZest" in File Explorer (off until turned on), one instance per data folder.
- **Verified:** `checked:` 47 .NET tests pass with the real engine; a second launch hands its folder to the first; every focusable control on the main window has a name. `reported only:` none. The real File Explorer entry was not turned on; its test uses a throwaway registry key. The Mac suite has not run.
- **Next move:** GitHub features.
- **Do not stage:** none
- **Watch out:** `Sources/RepoZestCore/Workspace.swift` now imports FoundationNetworking off Apple platforms.

## RESUME HERE (Windows 2026-12-12, run flow and notification area)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** Include in the next run, Stop After This Repository, Run asks to clean and push or clean only, Check the list again, Open in Terminal, Copy Note for Collaborators, notification area icon with menu and notifications, remaining Help icons.
- **Verified:** `checked:` 45 .NET tests pass with the real engine; Windows accepted the tray icon. `reported only:` none. Not clicked by hand: the tray menu, notifications, and Open in Terminal. The Mac suite has not run on any of this.
- **Next move:** _needs you_ on a Mac, run `swift test` on `windows-handoff` before it goes near `main`.
- **Do not stage:** none
- **Watch out:** not built: GitHub (sign-in, repo cards, Add from GitHub, text cleanup, branch protection) which needs the owner's GitHub sign-in to check; the published AI list fetch; run confirm time estimate; File Explorer right-click menu; MSIX and the Store listing (publisher identity is the owner's). No keyboard-only, Narrator, or 150% scaling pass.

## RESUME HERE (Windows 2026-12-12, settings, results, addresses)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** profile and branch menus, Setup Check, AI in This History, Settings > Cleaning (`extraAI`, `scanHidden`), scan offers only repositories with something to clean, Last Run Results with a saved report, Find My Other Addresses.
- **Verified:** `checked:` 43 .NET tests pass with the real engine; the new Swift tests pass on Windows. `reported only:` none. The Mac suite has not run on any of this.
- **Next move:** _needs you_ on a Mac, run `swift test` on `windows-handoff` before it goes near `main`.
- **Do not stage:** none
- **Watch out:** still missing from the Mac app: GitHub (sign-in, repo cards, clone, text cleanup, protection), Add from GitHub, watching and the notification area, scheduled cleaning, notifications, General settings, the published AI list fetch, run confirm sheet with time estimate, Include in the next run, Stop After This Repository (Stop cancels now), File Explorer menu, MSIX, and the Store listing. No keyboard-only, Narrator, or 150% scaling pass yet.

## RESUME HERE (Windows 2026-12-12, parity screens and bridge methods)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** none
- **Done this block:** engine and `docs/design/serve-protocol.md`: saved choice for uncommitted changes, `profiles.set`, `profiles.claim`, `push`, `largeFiles.strip`, push failure codes, `safety.get`, `hook.set`, `restore`, `secrets.scan` with `clean` `removeSecrets`, `trial`, `share`. Windows app: How to Clean, Authors with This Is Me, uncommitted-changes card, Settings (Profiles, Backups), Help window, About, app icon, shortcuts, Push Only, failed-push states, Safety card, Test in a Copy.
- **Verified:** `checked:` 41 .NET tests pass with the real engine; Swift on Windows 317 tests with 13 named failures (12 are the known symlink, mode, and path-spelling ones; one is an error 32 file-lock flake that passes alone). Screens captured in `docs/design/windows-parity/`. `reported only:` none. The Mac suite has not run on any of this.
- **Next move:** _needs you_ on a Mac, run `swift test` on `windows-handoff` before it goes near `main`.
- **Do not stage:** none
- **Watch out:** still missing from the Mac app: GitHub (sign-in, repo cards, clone, text cleanup, protection), watching, scheduled cleaning and notifications, the AI-tools and General settings, run results and report, Find My Other Addresses, AI share card (`share` exists, no screen), profile picker in the header, branch picker, Setup Check screen, scan results page, MSIX, and the Store listing. No keyboard-only, Narrator, or 150% scaling pass yet. Help ships only the text for features that exist; a test holds it to `docs/design/windows-help.md`.

## RESUME HERE (Windows 2026-12-12, Mac look)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** the commit holding this block · windows-handoff (pushed)
- **In flight:** `windows/`: working toward `docs/design/windows-ui.md` step 2 (How to Clean, Authors, worktrees, Help, Settings tabs).
- **Done this block:** step 1, the look: Mac colors, backdrop, fonts, Fluent icons, title bar, toolbar, sidebar, status card, stats, console pane, drag and drop. The .NET integration test now uses its own settings store; before, it wrote a temp backup folder into the real app's settings.
- **Verified:** `checked:` app build 0 warnings, 34 .NET tests pass, both themes captured in `docs/design/windows-parity/`. `reported only:` none. Mac suite not run.
- **Next move:** header, How to Clean, Authors list, and worktrees on the detail page.
- **Do not stage:** none
- **Watch out:** WinUI draws a shared Geometry only once, so icon paths are inline in the XAML. Do not merge to `main` before `swift test` passes on the Mac.

## RESUME HERE (Windows 2026-12-11, non-ASCII path fix)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** 5341c67 · windows-handoff (local, not pushed)
- **In flight:** none
- **Done this block:** the log redaction test no longer needs `sleep`. Fixed `createExclusive` on Windows (`_wsopen_s`, binary mode): it wrote `ключ.env` under a garbled name. Added a regression test and gated one execute-bit check.
- **Verified:** `checked:` Git Bash, 304 tests, 15 failing, 26 issues. The log test and the new test also pass from PowerShell. `reported only:` none. The Mac suite has not run on these changes.
- **Next move:** find what holds `.env` open (error 32) in `aScopedRunDropsTheSavedCopyWhenTheStashStillHoldsTheSameEdit`.
- **Do not stage:** none
- **Watch out:** `swift test` must pass on the Mac before any of this reaches `main`.

## RESUME HERE (Windows handoff 2026-12-11, combined)
- **Agent:** claude · claude-sonnet-5-5
- **HEAD:** 3c9b412 · windows-handoff (local, not pushed)
- **In flight:** none
- **Done this block:** combined the two blocks below; added `CLAUDE.md`; committed the three line-ending test fixes.
- **Verified:** `checked:` Swift 6.4.3, native build system, Git Bash: 303 tests, 16 failing, 27 issues. `logRedactsCredentialsSplitAcrossReads` passes there and fails from PowerShell with `sleep: command not found`, which splits the line the test feeds in: a test harness problem. `aScanOrTrimNeverDeletesThroughALinkedUndoFolder` now passes. `cancelStopsACleanAndLeavesTheRepositoryUntouched` and `cancelAfterThePointOfNoReturnIsRefusedAndTheCleanFinishes` fail in the full run and pass alone (likely load timing, not proven). Error 32 seen in `aScopedRunDropsTheSavedCopy...`; the non-ASCII path test fails with error 2 (file not found). `aFailedWriteBack...` produces no failure to test, as the Mac block predicted. The symlink tests fail on link-target or mode checks, not on creating links. `reported only:` the Windows app has not been launched.
- **Next move:** make the splitter in `logRedactsCredentialsSplitAcrossReads` need no external tool.
- **Do not stage:** none
- **Watch out:** the Mac block's skip verdicts are not applied. Read each real failure first.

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

### 1. Bridge methods today, and what still needs engine work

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

### 2. Windows engine state, seen from the Mac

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

### 3. The two open questions at the end of `windows-ui.md`

**Python: require python.org's, do not bundle (for now).** Reasons: the brief already decides it ("Python comes from python.org", and the Words table says so); `hello.setup` already reports Python with a fix button, and the user needs Git for Windows anyway, so one more setup line is not a new class of step; a bundled interpreter makes every Python security patch a Store resubmission; and `git-filter-repo` needs only the standard library. The cost is a first-run step, which hurts conversion, so make the setup item's fix button open the download page. Two things to check before locking it: the Store's rules for bundled interpreters (not checked here), and that the engine's "absolute PATH, `.exe` only" lookup does not pick up the Microsoft Store `python.exe` stub in `WindowsApps` (it is a zero-byte alias, not a real interpreter). Revisit bundling only if first-run setup completion is measurably the leak.

**Windows CI to a newer Swift: no, not now.** `windows.yml` pins 6.2 and `Package.swift` needs 6.2. Moving buys nothing until the 16 failures are sorted and `createExclusive` has compiled once; a toolchain change on top would blur which change broke what. Move only for a concrete reason (a fix you need), as its own change, with the owner's OK, since it is a workflow edit. This handoff does not touch the workflow.

### 4. The 16 failing tests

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

### 5. The next engine method: dirty choices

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

## RESUME HERE (Windows first handoff 2026-12-11)
- **Agent:** claude · Sonnet 5.5
- **HEAD:** 55ec150 · main (this file is added on `windows-handoff-draft`)
- **In flight:** Windows test fixes, in a local clone only and not pushed: `Tests/RepoZestCoreTests/EngineTests.swift` (`Fixture.make` sets `core.autocrlf` false), `PreflightEngineFixTests.swift` and `PreflightReviewFixTests.swift` (Python edit callbacks write bytes). The three edit-survival tests pass with them.
- **Done this block:**
  - Read CI run 48917703678 (Windows, failed): 303 tests, 25 issues, and the package compiles, so the `mode_t` break is gone.
  - Ran `swift test --build-system native` on a Windows 11 PC with Swift 6.4.3: 29 issues before the two test fixes, 25 after. [uncommitted]
  - Added this file and `CLAUDE.md` on `windows-handoff-draft`. [uncommitted]
- **Verified:** `checked:` the edit-survival failures were line endings in the tests (Python text mode writes `\r\n`; git `autocrlf` writes `\r\n`), not an engine bug; the three tests pass after the fixes. `checked:` Windows has Git, Python 3.13 from python.org, .NET 8.0.428, Visual Studio 2022 with MSVC, and Developer Mode on. `reported only:` the app window has not been built or launched on Windows by anyone.
- **Next move:** Mac session reads the 16 still-failing tests below and decides which become `#if !os(Windows)` skips and which are engine bugs. Then Windows session builds `windows/RepoZest.sln` and writes `docs/design/windows-first-look.md`.
- **Do not stage:** nothing on `main`. The three test files above are a draft, not reviewed.
- **Watch out:** `swift test` fails to start with the default build system on this PC because a leftover `Platforms/6.2.4` folder collides with Swift 6.4.3 (Android platform registered twice); use `--build-system native`. CI is on a different Swift than 6.4.3, so a Windows-only difference may be the toolchain. Moving CI to a newer toolchain is a workflow edit and needs the owner's OK.

### The 16 tests still failing on Windows (same groups as CI)

| Group | Tests | Likely cause |
|---|---|---|
| Symlinks and mode bits | `aDanglingSecretLinkIsRestoredAsALink`, `aSecretThatIsALinkComesBackAsALink…`, `aSymlinkOnDiskIsNeverRemovedOrRecreatedByPutBack`, `aSavedModeForAFileThatIsGoneOrIsALinkIsSkippedAndNeverFollowed`, `aHeldExecutableSecretKeepsItsExecuteBitThroughPutBack`, `anUntrackedExecutableSecretKeepsItsExecuteBit`, `aTrackedSecretKeptAt0600…`, `aRestoredFileWithAnUnreadableMode…` | Windows has no execute bit, and symlinks need rights. Probably test assumptions. |
| File in use (error 32) | `aScanOrTrimNeverDeletesThroughALinkedUndoFolder`, `aScopedRunDropsTheSavedCopy…`, `aDifferentFileAtThePathKeepsTheSavedCopy…`, `leftoverSavedCopiesAreNamedInTheLog…` | Something holds `.env` or `.bundle` open during delete or replace. Unknown: this PC or a real engine problem. |
| Write-back failure | `aFailedWriteBackKeepsTheEditedSecretOwnerOnly…` | Probably forces failure with `chmod`, which Windows ignores. |
| Non-ASCII path | `aThrowAfterTheHoldStillPutsTheNestedSecretBackAtItsMode` (`dir one/ключ.env`) | File missing after hold and put-back. Possibly a real Unicode path bug. |
| Venv listing | `venvNamesInGitAndTrackedFilesAreBackedUp` | Not line endings. Not yet diagnosed. |
| Log redaction | `logRedactsCredentialsSplitAcrossReads` | Not yet read. If it is a real bug, a credential could reach a log on Windows. Look at this first. |
