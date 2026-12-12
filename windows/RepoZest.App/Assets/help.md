# Getting Started

`id: start` `icon: Sparkle`

RepoZest cleans up who gets credit in your Git history. Commits made by you, or by AI tools working for you, become yours. AI co-author lines like **Co-Authored-By: Claude** and footers like **Generated with Claude Code** are removed. Commits by other people keep their credit, always.

## Your first clean

Add a repository with **Add Repositories…** (Ctrl+O), by dropping its folder on the window, or with **Scan Folder…** (Ctrl+Shift+F) to find every repository in a folder that needs cleaning. RepoZest reads each one and shows what a clean would change: AI lines to remove, commits to claim, and contributors kept.

Select a repository to see its details.

Before rewriting anything, RepoZest backs the repository up, saves an undo point, and checks both.

## Who you are

Cleaned commits are credited to your profile: the name and email at the bottom of the sidebar. Set it, and any other addresses you have used, in Settings > Profiles.

## Before you start

**Setup Check…** in the Repository menu checks Git for Windows, Python 3, git-filter-repo, your Git identity, and the backup folder. If Git or Python is missing, install Git for Windows from git-scm.com and Python 3 from python.org (the Microsoft Store version of Python doesn't work), then choose **Check Again**.

# What a Clean Changes

`id: changes` `icon: BranchFork`

A clean rewrites history. Every commit stays, with the same files, date, and message, except:

**Author.** Commits by any of your profile's addresses, or by a recognized AI tool, get your profile's name and email. Commits by anyone else are left exactly as they were.

**Co-author lines.** Trailers that credit an AI tool, such as **Co-Authored-By: Claude <noreply@anthropic.com>**, are removed. Co-author lines that credit people stay.

**Footers.** Lines like **Generated with Claude Code** that AI tools add to commit messages are removed.

**Finder files.** .DS_Store files, which the Mac's Finder writes into folders you open, are removed from every commit. They never belong in a project, and a commit RepoZest makes for you never includes them.

## What else changes

Rewriting a commit changes its hash, and every commit after it. That is why a clean ends in a force-push, and why anyone with a clone of the repository has to clone it again.

Tags move with the history when **Include tags** is on. Turn it off to keep release tags pointing at the history they were made from.

**All branches** cleans every local branch. Choose one branch from the same menu to clean only that one.

## The other method: .mailmap

In a repository's **How to Clean** card, **Add a .mailmap (no force-push)** leaves history alone and adds a .mailmap file that credits your other addresses and AI identities to you, then pushes normally. Nothing anyone has cloned changes. git log, shortlog, and blame show the corrected names; GitHub's web pages ignore .mailmap, and AI co-author lines stay.

# Adding Repositories

`id: adding` `icon: FolderAdd`

**Add Repositories…** (Ctrl+O) adds folders you choose.

**Scan Folder…** (Ctrl+Shift+F) searches a folder for repositories and lists the ones with something to clean. Caches, tool installs, and repositories with none of your commits are always left out. Turn on **Include hidden folders when scanning** in Settings > Cleaning to also find repositories like ~/.claude.

## The list

The sidebar shows each repository's state. Right-click a repository for **Clean Now**, **Push Only**, **Show in File Explorer**, **Open in Terminal**, **Copy Path**, **Copy Status**, and **Remove from List**. Removing a repository from the list never deletes it.

**Check All Again** (Ctrl+Shift+R or F5) re-reads every repository, for example after you commit from another app.

# Profiles and Your Addresses

`id: profiles` `icon: PersonCircle`

A profile is an identity commits are credited to: a name, an email, and the other addresses that are also you. Most people need one. Add more in Settings > Profiles if, for example, work repositories should be credited to your work address.

**Other Email Addresses** lists addresses whose commits become this profile's. A profile only claims its own addresses: another profile's addresses are kept like anyone else's.

**Folders** assigns a profile by location. Repositories inside these folders use this profile, and the closest folder wins. You can also pick a profile for any one repository from the line under its name.

**Set this identity in each repository it cleans** writes the profile's name and email into each repository's Git settings, so new commits there carry it even when your global Git setting is different.

**Sign cleaned commits with my Git signing key** re-signs commits after a clean, using the GPG or SSH key in git config user.signingkey. Only commits you both wrote and committed are signed, so GitHub shows them as Verified again.

## Finding your other addresses

**Find My Other Addresses…** looks through your repositories for authors that look like you, such as an old address or a GitHub noreply address. Mark the ones that are yours, choose **Claim**, and their commits become yours too, in every repository. Nothing is claimed until you choose Claim.

# Running a Clean

`id: running` `icon: PlayCircle`

**Run** (Ctrl+R) cleans every repository marked **Include in the next run**, one at a time. **Stop After This Repository** (Ctrl+.) stops once the current one is finished; RepoZest never stops in the middle of a rewrite.

Each repository goes through the same steps: back up, save an undo point, rewrite, check that the result matches the preview, then push. If any step fails, the steps after it don't run, and the repository shows what happened.

## Pushing

**Push Only** skips the backup and rewrite and only force-pushes, for a repository you already cleaned.

RepoZest never force-pushes over commits on the remote that your copy doesn't have.

## Uncommitted changes

Each repository's **Uncommitted changes** setting decides what happens when files Git tracks have changes that aren't committed. Untracked files, like the Thumbs.db files File Explorer can make, don't count: a clean never touches them.

**Skip this repository** leaves it out of the run.

**Set changes aside, clean, then put them back** stashes the changes, cleans, and restores them afterward, even if the clean fails.

**Force-push as is, without cleaning** pushes the existing commits and leaves your changes alone.

**Commit everything, then clean** commits the changes first so they are part of the clean.

## After a run

**Last Run Results…** (Ctrl+Shift+L) shows what happened to each repository. **Export Run Report…** saves it as a file.

# Previewing and Testing

`id: preview` `icon: Eye`

**Preview Changes…** (Ctrl+Shift+P) lists every commit a clean would change and how: the author before and after, and the lines that will be removed. Nothing is changed by looking.

**Test in a Copy**, in the preview, cleans a temporary copy of the repository exactly as the real clean would, then checks the result against the preview. Your repository isn't touched. When it says **The test copy came out exactly as listed, with no AI lines left**, the real clean will do the same.

The **AI in This History** card shows how much of the repository's history involved AI tools, as author, co-author, or footer.

# Backups, Undo, and Restore

`id: safety` `icon: History`

RepoZest keeps two kinds of safety copies.

**Undo point.** Before every clean, the repository's branches and tags are saved inside the repository itself. **Undo Last Clean** puts every branch and tag back as they were before the clean. Undo offers a point for 7 days. While a clean has not been pushed, RepoZest keeps its undo point file for up to 180 days, so it can tell its own cleaned history from other people's work. That file holds the history as it was before the clean, including any secrets or large files the clean removed. Pushing the clean, or deleting the **repocleaner** folder inside the repository's **.git** folder, ends that.

**Backup.** With **Back up to a folder before each clean** on, a dated copy of the whole repository is saved to your backup folder first, skipping node_modules and Python virtual environments. RepoZest checks the backup before it rewrites anything. **Restore from Backup** brings a repository back from any of its backups.

## Backup settings

The backup location shows at the bottom left of the main window; choose **Change…** to pick another folder. In Settings > Backups you can pick the format: **One archive file (fastest)** makes a single .tar file, much faster over a network drive, that you open in File Explorer to unpack. **File by file (browsable in File Explorer)** makes a folder you can browse, but copies slowly to a network drive when a repository has thousands of files.

**Keep** decides how many backups each repository keeps. Older backups are deleted only after a new one checks out.

## How long backups take

Each backup measures how fast it wrote to your backup folder. Before a run, the confirm screen shows how much the backups copy and how long that should take at the last measured speed, and whether a network folder is reached over Wi-Fi or Ethernet.

# Keeping It Clean

`id: keep` `icon: CheckmarkStarburst`

**Keep it clean as you commit** installs a commit hook that removes AI co-author lines and "Generated with" footers from each new commit message, whichever AI tool wrote it. Nothing is rewritten and nothing needs a force-push. RepoZest never replaces a hook it didn't write: a repository with its own commit hook, such as one from Husky or lefthook, keeps it.

# Secrets and Large Files

`id: secrets` `icon: Key`

**Scan History**, in the **Safety** card, looks through every commit for keys, tokens, and credential files. Anything it finds is listed, with the secret itself masked. Tick the ones to remove, and they are taken out of history in the next clean. Removing a secret from history doesn't make it safe again: revoke or rotate it as well, because copies may already exist.

GitHub refuses files over 100 MB.

# Collaborators and Clones

`id: collaborators` `icon: People`

A clean rewrites history, so after the force-push, everyone else's clone and every fork still holds the old history. Pushing from an old clone can bring the old commits back.

Before cleaning a repository other people use, tell them. **Copy Note for Collaborators** copies a short note that explains what changed and what anyone with a clone runs after the force-push. The safest thing for them is to clone again.

If you'd rather not rewrite a shared repository at all, use the .mailmap method instead: see **What a Clean Changes**.

# AI Tools Recognized

`id: ai` `icon: DeveloperBoard`

RepoZest recognizes AI tools by their bot addresses and GitHub bot names, never by a person's name, so a person named Claude keeps their credit.

**Also Treat as AI** adds your own entries: any author or co-author containing the text, case ignored, is treated as an AI tool.

**Use RepoZest's list of new AI tools** checks RepoZest's GitHub repository once a day for AI tools added since this version. Only exact bot addresses and GitHub [bot] names are used, and the preview shows every change before a clean.

# Notification Area, File Explorer, and Terminal

`id: extras` `icon: WindowApps`

**Notification area.** Turn on **Show RepoZest in the notification area** in Settings > General, and RepoZest keeps running after you close its window, re-reading your repositories on schedule. Nothing is pushed on its own.

**Notifications.** **Notify me when a run finishes or a repository needs cleaning again** sends a notification for each.

**File Explorer.** Right-click repository folders and choose **Clean with RepoZest**.

# Keyboard Shortcuts

`id: keys` `icon: Keyboard`

| Ctrl+O | Add Repositories
| Ctrl+Shift+F | Scan Folder
| Ctrl+R | Run
| Ctrl+. | Stop After This Repository
| Ctrl+Shift+R, F5 | Check All Again
| Ctrl+Shift+P | Preview Changes
| Ctrl+Shift+L | Last Run Results
| Ctrl+Alt+R | Show in File Explorer
| Ctrl+Alt+L | Show or Hide Console
| Delete | Remove from List
| Ctrl+, | Settings
| F1 | RepoZest Help

# Troubleshooting

`id: trouble` `icon: Wrench`

**Copying an error.** Every message in RepoZest can be selected and copied. The **Console** (Ctrl+Alt+L) shows every Git command RepoZest ran and its output; **Copy Log** copies all of it.

**Extra worktrees.** A repository with extra worktrees (git worktree list) can't be backed up, so it isn't cleaned. **Remove Extra Worktrees…** in its status card moves the clean, unlocked ones to the Recycle Bin and keeps their branches. A worktree with uncommitted work, a lock, or commits on no branch stays, and the message says which.

**The remote has newer commits.** RepoZest never force-pushes over them. If both sides have changes the other lacks, **Combine with Remote…** replays your commits on top of the remote's, then you clean again. If both changed the same lines, it stops, leaves your branch as it was, and says what to run.

**The push asked for a password or was refused for sign-in.** Git on this PC isn't signed in to the remote. **Sign-In Help** opens GitHub's guide to saving your credentials, then choose **Push Again**.

**A file is too large.** See **Secrets and Large Files**.

**Changes couldn't be put back.** If set-aside changes conflict with the cleaned history, they stay saved, and the message says the command that brings them back.

**Something looks wrong after a clean.** **Undo Last Clean** puts the repository back exactly as it was, for 7 days. After that, use **Restore from Backup**.

**A tool is missing.** **Setup Check…** in the Repository menu shows what's installed and what's missing, with where to get it.
