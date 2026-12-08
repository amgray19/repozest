# RepoZest for Windows: design

Status: plan, owner-approved in conversation 2026-12-07. Nothing in this file is built yet except the engine port on the `windows-engine` branch.

## Goal

Feature parity with the Mac app, in the same repository (owner: "Feature parity, same repo. I want it a full match."). A Windows user gets the same cleaning, backups, undo, GitHub features, and automatic cleaning, in an app that looks native on Windows 11.

## Approach (owner picked option B)

Three approaches were considered:

1. **A C# port of the engine.** Two engines to keep identical, and the invariants in `CLAUDE.md` would need a second test suite. Rejected: every rule would exist twice.
2. **A C# WinUI 3 app that drives the Swift engine as a process (chosen).** The engine in `RepoZestCore` is compiled for Windows and runs beside the app as `repozest serve`, speaking JSON. The Windows app makes no Git decisions of its own, so the tested engine and its invariants are shared word for word.
3. **One cross-platform app (Electron, Tauri).** Rejected: it would make the Mac app non-native.

## Parts

| Part | State |
|---|---|
| `RepoZestCore` on Windows (branch `windows-engine`) | Ported, Windows CI green. Not merged to main. |
| Engine-side orchestration now living in the Mac app (push through protection, launch recovery, scheduling, GitHub sign-in) | To move into the engine with tests, so both apps share it |
| `repozest serve` (JSON over stdin and stdout) | Not started |
| C# WinUI 3 app | Not started |
| MSIX package and Microsoft Store listing | Not started |

Windows-specific engine behavior already decided on the branch: programs are found only through absolute PATH entries and only as `.exe` or `.com`; Python comes from python.org (the Microsoft Store alias is excluded); `tar` is the one in System32; folder walks never follow junctions or symbolic links; the saved GitHub token lives in Windows Credential Manager; a replaced folder goes to the Recycle Bin.

## Main window

Windows 11 Mica background, two panes like Mail.

```
┌ RepoZest ─────────────────────────────────────── _ □ x ┐
│ File  Repository  View  Help                           │
│ [Add] [Scan] [From GitHub]   [Check all] [▶ Run]  [⚙]  │
├──────────────────┬─────────────────────────────────────┤
│ ● repozest   ✓   │ repozest                            │
│ ● riftwords  3   │ [Stats] [Status] [Verification]     │
│ ● carecat   !    │ [Run options] [Authors] [Profile]   │
│                  │ [Method] [Safety] [GitHub] [AI share]│
│ Failed push ▸    │                                     │
│ sort / filter    │                                     │
│ Sam Owner ▾      ├─────────────────────────────────────┤
│                  │ ▾ Log (expandable)                  │
└──────────────────┴─────────────────────────────────────┘
```

The left pane is the repository list with the failure banner, the sort and filter controls, and the identity footer. The right pane holds the same cards as the Mac app. The Welcome screen shows there when the list is empty.

## Mac pieces and their Windows equivalents

| Mac | Windows |
|---|---|
| Menu bar menus | A menu bar in the window with the same items. Shortcuts move from Cmd to Ctrl; Check All Again is F5; Remove from List is Delete. |
| Scan, Setup Check, Run confirm, Addresses sheets | Dialogs |
| Preview Changes, Last Run Results, Add from GitHub sheets | Full pages with a Back button (long lists don't fit Windows dialogs) |
| Settings window (5 tabs) | A Settings page laid out like Windows 11 Settings: Profiles, Backups, Cleaning, GitHub, General |
| Menu bar extra | Notification-area (tray) icon with Check Now, Open, and Quit. WinUI has no tray support of its own; H.NotifyIcon is the candidate library and needs a license and maintenance check before adoption. |
| Console pane | Expandable log under the detail pane |
| Help and About windows | Pages |
| Login item | Windows startup task |
| CLI install button | An app execution alias from the MSIX package, so `repozest` works in any terminal |
| Finder badges | None. See the decision below. |
| Self-updater | None. The Store updates the app. |
| Wording | Finder becomes File Explorer, Trash becomes Recycle Bin, Keychain becomes Credential Manager, Command Line Tools becomes Git for Windows |

## Decisions (owner, 2026-12-07)

1. **Tray icon, no Explorer badges.** Explorer allows about 15 overlay icons system-wide and sync apps take most of them, so a RepoZest badge would often not show. The tray icon carries a count instead. This is the one recorded departure from a full match.
2. **Microsoft Store distribution.** The Store signs the app and delivers updates. RepoZest stays free there, as on the Mac.
3. **Company developer account**, Leftward Labs LLC. Registration is the owner's task; the identifiers it asks for are in the owner's vault, not in this repository.

## Open questions

- Whether Windows CI moves to a newer Swift toolchain so the `Tool.exclusive` workaround can go (a workflow edit; needs the owner's OK).
- Python: bundle a private copy in the package, or require python.org's. Bundling removes a setup step for Store users; the Store's rules for bundled interpreters need checking first.
- Automatic cleaning on Windows: a startup task plus a timer in the tray process is the plan; a Windows service was not considered necessary.

## Order of work

1. Merge `windows-engine` to main after its review.
2. Move the Mac app's orchestration logic into the engine, with tests.
3. `repozest serve` and its JSON contract, with tests on both platforms.
4. WinUI 3 shell: main window, repository list, detail cards, log.
5. Dialogs and pages, Settings, tray icon, startup task.
6. MSIX package, Store listing, and the Windows pass of the QC gate.
