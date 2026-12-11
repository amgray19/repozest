# RepoZest for Windows: the brief

Owner direction, 2026-12-07: "Feature parity, same repo. I want it a full match." Owner direction, 2026-12-10: the brief covers **all** functionality, and the Windows app **looks like the Mac app** (colors, styling, icons, fonts) as far as Windows allows. This replaces the earlier "looks native on Windows 11" goal: where native Windows styling and the Mac look disagree, the Mac look wins. Windows keeps its own window buttons, keyboard keys, file dialogs, and system names.

**Start here, then `windows-help.md`** (the user guide, ready to paste).

The Mac source is the specification. When this file and the Swift disagree, the Swift is right. Copy wording from the Swift word for word, apart from the substitutions in "Words".

## How it is built

A C# WinUI 3 app drives the Swift engine as `repozest serve` (JSON over stdin and stdout, `serve-protocol.md`). **The Windows app makes no Git decisions.** If a feature has no bridge method, the method is added to the engine (Mac session) before the screen is built. Never reimplement a rule in C#.

Windows engine behavior already decided: programs are found only through absolute PATH entries, only as `.exe` or `.com`; Python comes from python.org; `tar` is System32's; folder walks never follow junctions or symbolic links; the GitHub token is in Credential Manager; a replaced folder goes to the Recycle Bin.

# Part 1: appearance

## Reference

| What | Where |
|---|---|
| Colors, backdrop, cards, pills, status styles | `Sources/RepoZest/Theme.swift`, `Sources/RepoZestCore/Palette.swift` |
| Window, toolbar, console, welcome | `Sources/RepoZest/ContentView.swift` |
| Sidebar | `Sources/RepoZest/SidebarView.swift` |
| Detail cards | `RepoDetailView.swift`, `DetailCards.swift` |
| Dialogs | `Sheets.swift`, `MoreSheets.swift` |
| Settings, About, Help, tray menu | `SettingsView.swift`, `AboutView.swift`, `HelpView.swift`, `MenuBarContent.swift` |

## Assets (bundle these; do not redraw them)

| Asset | File | Used |
|---|---|---|
| Backdrop, dark | `docs/design/windows-brand/backdrop-dark.png` | Behind every window, dialog, and page |
| Backdrop, light | `docs/design/windows-brand/backdrop-light.png` | Same, light theme |
| App icon | `Resources/AppIcon-1024.png` | Build the `.ico` (16 to 256) and Store tiles from it |
| Merge glyph (orange gradient `#FFB000` to `#FF6B1A`) | `Resources/Brand/repozest-glyph.png` | About |
| Leftward Labs mark | `Resources/Brand/ll-mark.png` | About, 64 px, cyan glow (45% opacity, 14 px blur) |
| Leftward Labs wordmark | `Resources/Brand/leftwardlabs.png` (dark), `leftwardlabs-light.png` (light) | About, 18 px tall |

The backdrop PNGs are the Mac's mesh gradient rendered at 1280×800. Draw them `UniformToFill`. They replace Mica.

## Color

| Token | Light | Dark | Use |
|---|---|---|---|
| brandFill | `#0F766E` | `#0F766E` | Filled buttons (white text), identity circle |
| brandText | `#0F766E` | `#5EEAD4` | Teal words and icons, links |
| warnText | `#8A3B00` | `#FF9F0A` | Warning words |
| okText | `#1B6B2E` | `#32D74B` | Success words |
| dangerText | `#B3261E` | `#FF6961` | Error words |
| footer | `#E9F0FF` | `#0B1633` | Solid fill under the sidebar footer |
| green | `#34C759` | `#30D158` | Status icons and pills |
| orange | `#FF9500` | `#FF9F0A` | |
| red | `#FF3B30` | `#FF453A` | |
| blue | `#007AFF` | `#0A84FF` | |
| purple | `#AF52DE` | `#BF5AF2` | |
| secondary text | black 50% | white 55% | Captions, details |

**The system accent must not show anywhere.** Override `SystemAccentColor` *and* `SystemAccentColorLight1` to `Light3` and `Dark1` to `Dark3` with teal shades, so checkboxes, radio buttons, toggles, progress bars, selection marks, and focus visuals are teal (this fixes first-look findings 12 and 13). The Mac lets plain controls use the user's accent; Windows does not, so the app reads as RepoZest on every PC.

## Type

SF Pro and SF Mono are licensed for Apple platforms only and must not be shipped on Windows. The closest legal match:

- Text: **Inter** (SIL OFL), bundled.
- Large numbers and initials (Mac uses SF Rounded): **Nunito** SemiBold or Bold (OFL), tabular figures.
- Monospace: Cascadia Mono, falling back to Consolas.

Ship each font's license file with it.

| Mac style | Size / weight (Windows px) | Used for |
|---|---|---|
| largeTitle bold | 26 / 700 | Repository name |
| title2 bold | 18 / 700 | Dialog titles |
| title3 semibold | 16 / 600 | Status title |
| headline | 14 / 600 | Card titles, list names |
| body | 14 / 400 | |
| callout | 13 / 400 | Explanations |
| subheadline | 12 / 400 or 500 | Row status, stat titles |
| caption | 11 / 400 | Dates, paths |
| stat value | 30 / 600 Nunito | Stat cards |

## Surfaces and shapes

- **Card:** 18 padding, radius 16, 1 px border white 12%, fill a frosted layer over the backdrop (`AcrylicBrush` in-app, tint white 55% light, white 6% dark). 20 between cards, 28 page padding, content at most 920 wide and centered.
- **Lists** in dialogs: the same frosted fill and border, radius 10, no alternating stripes.
- **Pill:** capsule, 8 × 3 padding, 11 semibold, primary text on the color at 14%.
- **Failure banner:** red at 10%, radius 12, 12 padding.
- **Buttons:** radius 6. Prominent is brandFill with white text; everything else is a quiet glassy button. Toolbar buttons are rounded capsules with icon and label; Run is brandFill, Stop is red.
- **Sidebar:** a translucent panel over the backdrop, 290 wide (250 to 400, resizable).
- **Title bar:** `ExtendsContentIntoTitleBar` so the backdrop runs under it and follows the theme (first-look finding 24). Title "RepoZest" with a subtitle line, as the Mac shows.
- Motion: smooth transitions when a status changes; the working icon spins. Honor the system "Animation effects" setting.
- Follow the system light or dark theme live. Window 1280×780 by default, minimum 900×620 (1240 wide with the console open).

## Icons

SF Symbols may not be used on Windows. Use **Fluent UI System Icons** (Microsoft, MIT), bundled as path data, picking the shape closest to the Mac's symbol. Confirm each name exists in the set; where none fits, use the nearest and say so in the commit.

| Mac symbol | Fluent icon | Where |
|---|---|---|
| plus | Add | Add Repositories |
| magnifyingglass | Search | Scan, checking |
| play.fill / stop.fill | Play (filled) / Stop (filled) | Run, Stop |
| bolt | Flash | Auto-Push |
| arrow.up.circle | ArrowCircleUp | Push Only |
| terminal | WindowConsole | Console |
| questionmark.circle | QuestionCircle | Help |
| sparkles | Sparkle | Ready to clean, Clean Now, welcome, tray |
| checkmark.seal(.fill) | CheckmarkStarburst | Already clean |
| checkmark.circle.fill / xmark.circle.fill | CheckmarkCircle / DismissCircle (filled) | Pass, fail |
| checkmark.shield(.fill) / xmark.shield.fill | ShieldCheckmark / ShieldDismiss | Verification |
| exclamationmark.triangle(.fill) | Warning | Warnings |
| exclamationmark.circle.fill | ErrorCircle | Setup item |
| xmark.octagon(.fill) | DismissSquare or ErrorCircle | Stopped, push failed |
| hand.raised.fill | HandRight | Not yours |
| doc.on.doc | Copy | Older copy, Copy Message |
| minus.circle | SubtractCircle | Not in the next run |
| forward.end.circle | Next | Skipped |
| arrow.triangle.2.circlepath | ArrowSync | Working |
| arrow.down.circle.fill | ArrowCircleDown | Behind the remote |
| arrow.triangle.branch | BranchFork | Diverged, branches |
| externaldrive(.badge.xmark) | HardDrive / HardDriveDismiss | Backups, too large |
| lock.fill | LockClosed | Branch protection |
| person.crop.circle(...) | PersonCircle / PersonAlert / PersonAvailable | Identity, sign-in, claim |
| person.2 | People | Contributors kept |
| text.badge.minus | TextBulletListDismiss | AI Lines |
| arrow.uturn.backward | ArrowUndo | Undo |
| clock.arrow.circlepath | History | Restore |
| hook | PlugConnected | Commit hook |
| folder / link / pencil / gearshape / cpu / keyboard / key | Folder / Link / Edit / Settings / DeveloperBoard / Keyboard / Key | |
| square.and.arrow.down / ShareLink | ArrowDownload / Share | AI chart |
| tray / sidebar.left | Mailbox / PanelLeft | Empty states |
| wrench.and.screwdriver | Wrench | Help: Troubleshooting |
| line.3.horizontal.decrease.circle / arrow.up.arrow.down | Filter / ArrowSort | List controls |

Status icons in the detail card are 26 px inside a 54 px circle filled with the status color at 14%.

## Charts

AI in This History: stacked monthly bars, 180 tall. Series colors: People gray 55%, Claude Code orange, GitHub Copilot blue, Cursor purple, Aider green, Google Jules pink `#FF2D55`/`#FF375F`, Gemini Code Assist cyan `#32ADE6`/`#64D2FF`, Devin indigo `#5856D6`/`#5E5CE6`, OpenAI Codex mint `#00C7BE`/`#63E6E2`, Windsurf teal `#30B0C7`/`#40C8E0`, Other AI yellow `#FFCC00`/`#FFD60A`. Saved image: 760 wide, 2×, repository name above, "Made with RepoZest by Leftward Labs" below.

## Words

Finder → File Explorer. Trash → Recycle Bin. Keychain → Credential Manager. Command Line Tools → Git for Windows and Python from python.org. Terminal → Terminal. "this Mac" → "this PC". "menu bar" (the extra) → "notification area". ⌘ → Ctrl, ⌥ → Alt, ⇧ → Shift. Show paths with backslashes; send the engine's own path back to it. US English, no em-dashes.

# Part 2: functionality

Every item below is required. "Bridge" says whether `serve` can do it today: **yes**, **partly**, or **no** (engine work first).

## Window

| Item | Bridge |
|---|---|
| Sidebar and detail; console pane 380 wide on the right | n/a |
| Toolbar: Add Repositories, Scan Folder (left); Run N or Stop, Auto-Push, Push Only, Console, Help (right) | partly: no auto-push or push-only |
| Drop folders on the window | yes |
| Welcome screen with Scan Folder and Add Repositories; empty and no-selection states | yes |
| Console: monospace 11, Copy Log, Clear, follows the end unless scrolled up, CRLF normalized | yes |
| Getting Started opens once on first launch | n/a |

## Sidebar

| Item | Bridge |
|---|---|
| Search; filter (All, Needs Cleaning, Needs You, Done, Not Yours, Older Copies, one per profile) with counts; sort | partly: no Not Yours or Older Copies |
| Row: status icon, name, status title, include checkbox | partly |
| Row menu: Clean Now, Push Only, Show in File Explorer, Open Remote, Copy Path, Copy Status, Remove from List | partly: no Push Only |
| Failed Pushes banner with Retry Failed Pushes | no |
| Footer: initials circle, name, email, profile label, Edit; Backup Location with status dot, Select or Change, full path wrapped, offline-drive warning | partly: no offline reason |
| Taskbar badge with the failed or needs-cleaning count | n/a |

## Repository detail, top to bottom

| Card | Contents | Bridge |
|---|---|---|
| Header | Name, remote link, path, profile picker (Automatic or one profile), Show in File Explorer | yes |
| Status | Icon, title, detail, backup progress bar, Copy Message, and the actions below | partly |
| Stats | AI Lines, Commits to Claim, Contributors Kept, Last Backup; four across or two by two | yes |
| Verification | Verified Clean or Verification Failed with four checked lines | no |
| Next Run | Include in next run, uncommitted-changes choice (Skip; Set aside, clean, put back; Force-push as is; Commit everything), Clean Now, Push Only | no (`clean` refuses a dirty repository) |
| How to Clean | Rewrite history or `.mailmap`; branch menu; Include tags | yes (`repo.set`) |
| Safety | Undo Last Clean (enabled only with `undoPoint`), Restore from Backup list, commit hook switch, scheduled cleaning of unpushed commits, Recycle after push, secrets scan with masked list and tick to remove | partly: undo only |
| AI in This History | Chart, Preview Changes, Save Image, Share | no (preview: yes) |
| GitHub | Visibility and fork pills, contribution graph line, Clean on GitHub, branch settings | no |
| Authors | Up to 40, role pills (You, Your other address, AI becomes you, Keeps credit, Probably you), This Is Me | partly: list yes, claim no |

**Every status, its icon, color, wording, and buttons** is defined in `Theme.swift` (`style(included:)`) and `RepoDetailView.swift` (`StatusCard`): checking, already clean, uncommitted changes, ready, not in next run, not yours, older copy, working, done, skipped, file too large (Strip Files Over 95 MB), branch protection (Allow Force Push and Push, Open Branch Settings, Push Again), sign-in failed (Sign-In Help, Push Again), push failed, behind (Update from Remote), cleaned elsewhere (Use Remote Version), diverged (Open in Terminal, Combine with Remote), stopped, stopped by extra worktrees (Remove Extra Worktrees: `worktrees.list`, confirm, `worktrees.remove`; error code `worktrees`).

## Dialogs and pages

Long lists are full pages with a Back button; the rest are dialogs.

| Screen | Contents | Bridge |
|---|---|---|
| Scan results | Candidates with pills (other contributors, backed up before, older copy), Select All, Add N | partly: paths only |
| Setup Check | Items with fix buttons, Check Again | partly (`hello.setup`) |
| Run confirm (always, unless Auto-Push is on) | Each repository, who it is credited to, clone warnings, the job, backup size, time estimate and link type, Clean Without Pushing, Clean and Force-Push | no |
| Run results | Needs You, Done, Not Pushed; Show; Export Report; Copy Note for Collaborators | no |
| Preview Changes | Newest 500 commits, author change, struck-through removed lines, Test in a Copy | partly: no test run |
| Find My Other Addresses | Suggestions, tick and Claim N | no |
| Add from GitHub | Search, On this PC and visibility and fork pills, ambiguous copies, keep or recycle after cleaning, Clone | no |
| Confirms | Combine, Use Remote Version, Strip, Remove Extra Worktrees, Undo, Restore; wording from `AppModel*.swift` | n/a |
| Error dialogs | Always with Copy Message | n/a |

## Settings (five tabs, in this order)

| Tab | Contents | Bridge |
|---|---|---|
| Profiles | List with Default mark, add and delete; label, name, email, other addresses, folders, set identity per repository, sign commits, Make Default; Revert and Save | partly: `profiles.get` only |
| Backups | On or off, folder, status, method, show folder, keep count, space used per repository | partly: no usage |
| Cleaning | Hook and scheduled cleaning for every repository; AI tools recognized; published list; Also Treat as AI; include hidden folders when scanning | no |
| GitHub | Signed in as, token source, Sign Out; browser code sign-in; paste a token | no |
| General | Notification-area icon, check-again interval, notifications, command-line alias, updates note (the Store updates the app), Explorer integration | no |

## Menus and keys

Menu bar menus match the Mac's (`RepoZestApp.swift`, `AppCommands`): File, View, Repository, Help.

Ctrl+O Add · Ctrl+Shift+F Scan · Ctrl+Shift+O Add from GitHub · Ctrl+R Run · Ctrl+. Stop · Ctrl+Shift+R and F5 Check All · Ctrl+Shift+P Preview · Ctrl+Shift+L Last Run Results · Ctrl+Alt+R Show in File Explorer · Ctrl+Alt+L Console · Delete Remove from List · Ctrl+, Settings · F1 Help.

## Background and system

| Item | Windows form | Bridge |
|---|---|---|
| Menu bar extra | Notification-area icon: count needing cleaning, up to 10 names, last checked, Check Now, Open, Quit | no |
| Check the list again (never, hourly, 6 hours, daily); scheduled cleaning of unpushed commits | Timer in the tray process; startup task | no |
| Notifications | Windows notifications | n/a |
| Close with the tray on keeps running; quitting mid-run is refused | Same | yes |
| Launch recovery: restore lifted protection and set-aside changes | Same | partly: set-aside only |
| Services > Clean with RepoZest | File Explorer context menu entry from the MSIX package | n/a |
| Command line | App execution alias for `repozest` | n/a |
| Export Diagnostics, rotating log | Help menu | no |
| About | Glyph, name, version, one line, LL mark, wordmark, license, link | n/a |
| Help and user guide | `windows-help.md`: the full text and how to build the window. Needs no engine work | n/a |

## Decisions already made (owner, 2026-12-07)

1. Tray icon, **no Explorer overlay badges** (Windows allows about 15 system-wide and sync apps take them). The one recorded departure from a full match.
2. Microsoft Store distribution, free; the Store signs and updates. No self-updater.
3. Company developer account, Leftward Labs LLC (registration is the owner's task).

## Order of work

1. **Look** (Windows session, no engine work): backdrop, fonts, colors and accent override, cards, pills, icons, title bar, toolbar, sidebar, status card, stats.
   Then the Help window from `windows-help.md`.
2. **Screens the bridge already supports** (Windows session): header, How to Clean, Preview, Undo, Authors list, worktrees, backup settings, first-look findings.
3. **Bridge methods** (Mac session, with tests), in this order: dirty choices, push and auto-push, failure statuses and verification; run plan and report; profiles write and claim; restore, hook, secrets, large files, AI share, trial run; GitHub; watching and settings.
4. Screens for step 3, then MSIX, Store listing, and the Windows QC pass.

## Done means

Side by side with the Mac app at the same repository, in light and in dark: same colors, same layout, same words (apart from "Words"), every row in Part 2 working. Screenshot each screen in both themes into `docs/design/windows-parity/` as it lands. Keyboard-only and Narrator passes, and 100% and 150% scaling.

## Open questions

- Python: bundle a private copy in the package, or require python.org's. Bundling removes a setup step; check the Store's rules for bundled interpreters first.
- Whether Windows CI moves to a newer Swift toolchain (a workflow edit, needs the owner's OK).
