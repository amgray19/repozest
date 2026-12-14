import SwiftUI

/// One page of the user guide. Paragraphs are separated by blank lines and may use inline Markdown (bold, code).
struct HelpTopic: Identifiable, Hashable {
    let id: String
    let title: String
    let symbol: String
    let body: String
}

/// The user guide, in its own window: Help > RepoZest Help (⌘?).
struct HelpView: View {
    @State private var selection: String? = HelpTopic.all.first?.id
    @State private var search = ""

    private var visible: [HelpTopic] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return HelpTopic.all }
        return HelpTopic.all.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.body.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationSplitView {
            List(visible, selection: $selection) { t in
                Label(t.title, systemImage: t.symbol).tag(t.id)
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search Help")
            .navigationSplitViewColumnWidth(min: 240, ideal: 280)
            .overlay { if visible.isEmpty { ContentUnavailableView.search(text: search) } }
        } detail: {
            if let t = HelpTopic.all.first(where: { $0.id == selection }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(t.title, systemImage: t.symbol).font(.largeTitle.weight(.semibold)).padding(.bottom, 4)
                        ForEach(Array(t.paragraphs.enumerated()), id: \.offset) { _, p in
                            if p.hasPrefix("## ") {
                                Text(p.dropFirst(3)).font(.title3.weight(.semibold)).padding(.top, 8)
                            } else if p.hasPrefix("| ") {
                                ShortcutGrid(rows: p)
                            } else {
                                Text(HelpTopic.inline(p)).font(.body).lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if Bundle.main.preferredLocalizations.first != "en" {
                            Text("This translation was made by machine. Where it is unclear, the English text applies. To use RepoZest in English, open System Settings > General > Language & Region > Applications.")
                                .font(.footnote).foregroundStyle(.secondary).padding(.top, 12)
                        }
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
            } else {
                ContentUnavailableView("Choose a Topic", systemImage: "questionmark.circle")
            }
        }
        .onChange(of: search) { if let first = visible.first, !visible.contains(where: { $0.id == selection }) { selection = first.id } }
        .frame(minWidth: 760, minHeight: 480)
    }
}

/// "| Keys | What they do" lines, one row each.
private struct ShortcutGrid: View {
    let rows: String
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
            ForEach(Array(rows.split(separator: "\n").enumerated()), id: \.offset) { _, line in
                let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                GridRow {
                    Text(cells.first ?? "").font(.body.monospaced()).foregroundStyle(.secondary)
                    Text(cells.dropFirst().joined(separator: " "))
                }
            }
        }
    }
}

extension HelpTopic {
    var paragraphs: [String] { body.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    static let all: [HelpTopic] = [
        HelpTopic(id: "start", title: String(localized: "Getting Started"), symbol: "sparkles", body: String(localized: """
        RepoZest cleans up who gets credit in your Git history. Commits made by you, or by AI tools working for you, become yours. AI co-author lines like **Co-Authored-By: Claude** and footers like **Generated with Claude Code** are removed. Commits by other people keep their credit, always.

        ## Your first clean

        Add a repository with **Add Repositories…** (⌘O), by dropping its folder on the window, or with **Scan Folder…** (⇧⌘F) to find every repository in a folder that needs cleaning. RepoZest reads each one and shows what a clean would change: AI lines to remove, commits to claim, and contributors kept.

        Select a repository to see its details. When it looks right, choose **Run** (⌘R) to clean every repository marked for the next run, or **Clean Now** from a repository's right-click menu to clean just that one.

        Before rewriting anything, RepoZest backs the repository up (unless you turn backups off), saves an undo point, and checks both. After the clean it checks the result, then force-pushes, asking you first unless **Auto-Push** is on.

        ## Who you are

        Cleaned commits are credited to your profile: the name and email at the bottom of the sidebar. Set it, and any other addresses you have used, in Settings > Profiles. **Find My Other Addresses…** in the Repository menu suggests addresses from your history that look like yours.

        ## Before you start

        **Setup Check…** in the Repository menu checks Git, Python 3, git-filter-repo, your Git identity, and the backup folder, and offers to install Apple's command line tools if Git or Python is missing.
        """)),

        HelpTopic(id: "changes", title: String(localized: "What a Clean Changes"), symbol: "arrow.triangle.branch", body: String(localized: """
        A clean rewrites history. Every commit stays, with the same files, date, and message, except:

        **Author.** Commits by any of your profile's addresses, or by a recognized AI tool, get your profile's name and email. Commits by anyone else are left exactly as they were.

        **Co-author lines.** Trailers that credit an AI tool, such as **Co-Authored-By: Claude <noreply@anthropic.com>**, are removed. Co-author lines that credit people stay.

        **Footers.** Lines like **Generated with Claude Code** that AI tools add to commit messages are removed.

        **Finder files.** .DS_Store files, which Finder writes into folders you open, are removed from every commit. They never belong in a project, and a commit RepoZest makes for you never includes them. A commit that only changed them stays, with nothing in it.

        **Committer.** When **Committer becomes you** is shown, the committer on rewritten commits is set to you as well.

        ## What else changes

        Rewriting a commit changes its hash, and every commit after it. That is why a clean ends in a force-push, and why anyone with a clone of the repository has to clone it again. See **Collaborators and Clones** before cleaning a repository other people use.

        Tags move with the history when **Include tags** is on. Turn it off to keep release tags pointing at the history they were made from.

        **All branches** cleans every local branch. Choose one branch from the same menu to clean only that one, then choose others to add them.

        ## The other method: .mailmap

        In a repository's **How to Clean** card, **Add a .mailmap (no force-push)** leaves history alone and adds a .mailmap file that credits your other addresses and AI identities to you, then pushes normally. Nothing anyone has cloned changes. git log, shortlog, and blame show the corrected names; GitHub's web pages ignore .mailmap, and AI co-author lines stay.
        """)),

        HelpTopic(id: "adding", title: String(localized: "Adding Repositories"), symbol: "plus.rectangle.on.folder", body: String(localized: """
        **Add Repositories…** (⌘O) adds folders you choose. You can also drop folders on the window or the Dock icon, or choose **Services > Clean with RepoZest** on folders selected in Finder.

        **Scan Folder…** (⇧⌘F) searches a folder for repositories and lists the ones with something to clean. Caches, tool installs, and repositories with none of your commits are always left out. Turn on **Include hidden folders when scanning** in Settings > Cleaning to also find repositories like ~/.claude.

        **Add from GitHub…** (⇧⌘O) lists your GitHub repositories that aren't in the list yet. Choose some, and RepoZest clones them to a folder you pick and adds them. Under **After cleaning**, choose **Keep the local copies**, or **Move them to the Trash once they're cleaned and pushed** if you only want them cleaned on GitHub; any backup made before the clean stays either way (with backups off, the undo point goes to the Trash with the copy), and each copy's **Safety** card can change the choice before it runs. It needs GitHub sign-in.

        ## The list

        The sidebar shows each repository's state. The menu at the top filters the list by state, and the button and menu beside it sort it. Right-click a repository for **Clean Now**, **Push Only**, **Show in Finder**, **Open in Terminal**, **Copy Path**, **Copy Status**, and **Remove from List**. Removing a repository from the list never deletes it.

        **Check All Again** (⇧⌘R) re-reads every repository, for example after you commit from another app.
        """)),

        HelpTopic(id: "profiles", title: String(localized: "Profiles and Your Addresses"), symbol: "person.crop.circle", body: String(localized: """
        A profile is an identity commits are credited to: a name, an email, and the other addresses that are also you. Most people need one. Add more in Settings > Profiles if, for example, work repositories should be credited to your work address.

        **Other Email Addresses** lists addresses whose commits become this profile's. A profile only claims its own addresses: another profile's addresses are kept like anyone else's.

        **Folders** assigns a profile by location. Repositories inside these folders use this profile, and the closest folder wins. You can also pick a profile for any one repository from the line under its name.

        **Set this identity in each repository it cleans** writes the profile's name and email into each repository's Git settings, so new commits there carry it even when your global Git setting is different.

        **Sign cleaned commits with my Git signing key** re-signs commits after a clean, using the GPG or SSH key in git config user.signingkey. Only commits you both wrote and committed are signed, so GitHub shows them as Verified again.

        ## Finding your other addresses

        **Find My Other Addresses…** looks through your repositories for authors that look like you, such as an old address or a GitHub noreply address. Mark the ones that are yours, choose **Claim**, and their commits become yours too, in every repository. When you're signed in to GitHub, the verified addresses on your GitHub account that appear as authors in your repositories are listed too, ticked and marked as from your GitHub account. Nothing is claimed until you choose Claim.
        """)),

        HelpTopic(id: "running", title: String(localized: "Running a Clean"), symbol: "play.circle", body: String(localized: """
        **Run** (⌘R) cleans every repository marked **Include in the next run**, one at a time. Repositories that are already clean are left out unless you include them. **Stop After This Repository** (⌘.) stops once the current one is finished; RepoZest never stops in the middle of a rewrite.

        Each repository goes through the same steps: back up (when backups are on), save an undo point, rewrite, check that no AI lines or commits to claim are left, then push. If any step fails, the steps after it don't run, and the repository shows what happened.

        ## Pushing

        With **Auto-Push** off, RepoZest asks once before a run that force-pushes. With it on, cleaned repositories are force-pushed without asking, except that a run including a repository with forks or other people's commits still asks first. **Push Only** skips the backup and rewrite and only force-pushes, for a repository you already cleaned. **Clean Without Pushing** cleans and stops before the push.

        RepoZest never force-pushes over commits on the remote that your copy doesn't have. See **Troubleshooting** for what to do when it finds some.

        ## Uncommitted changes

        Each repository's **Uncommitted changes** setting decides what happens when files Git tracks have changes that aren't committed. Untracked files, like the .DS_Store files Finder makes, don't count: a clean never touches them, except with **Set changes aside**, which sets untracked files aside too and puts them back.

        **Skip this repository** leaves it out of the run.

        **Set changes aside, clean, then put them back** stashes the changes and untracked files, cleans, and restores them afterward, even if the clean fails.

        **Force-push as is, without cleaning** pushes the existing commits and leaves your changes alone.

        **Commit everything, then clean** commits the changes first so they are part of the clean.

        ## After a run

        **Last Run Results…** (⇧⌘L) shows what happened to each repository. **Export Run Report…** saves it as a file. **Retry Failed Pushes** pushes again every repository whose push didn't go through.
        """)),

        HelpTopic(id: "preview", title: String(localized: "Previewing and Testing"), symbol: "eye", body: String(localized: """
        **Preview Changes…** (⇧⌘P) lists the commits a clean would change and how (the newest 500): the author before and after, the lines that will be removed, and commits that lose .DS_Store files. For a repository set to .mailmap, it lists the lines that will be added instead. Nothing is changed by looking.

        **Test in a Copy**, in the preview, cleans a temporary copy of the repository and checks the result against the preview. Your repository isn't touched. When it says **The test copy came out exactly as listed, with no AI lines left**, the real clean will credit and remove the same. The test copy does not remove ticked secrets or sign commits.

        The **AI in This History** card shows how much of the repository's history involved AI tools, as author, co-author, or footer. **Save Image…** and **Share…** make a picture of it.
        """)),

        HelpTopic(id: "safety", title: String(localized: "Backups, Undo, and Restore"), symbol: "clock.arrow.circlepath", body: String(localized: """
        RepoZest keeps two kinds of safety copies.

        **Undo point.** Before every clean, the repository's branches and tags are saved inside the repository itself. **Undo Last Clean** puts every branch and tag back as they were before the clean. Undo offers a point for 7 days. While a clean has not been pushed, RepoZest keeps its undo point file for up to 180 days, so it can tell its own cleaned history from other people's work. That file holds the history as it was before the clean, including any secrets or large files the clean removed. Pushing the clean, or deleting the **repocleaner** folder inside the repository's **.git** folder, ends that.

        **Backup.** With **Back up to a folder before each clean** on, a dated copy of the whole repository is saved to your backup folder first, skipping node_modules and Python virtual environments. RepoZest checks the backup before it rewrites anything. **Restore from Backup** brings a repository back from any of its backups.

        ## Backup settings

        The backup location shows at the bottom left of the main window; choose **Change…** to pick another folder. In Settings > Backups you can pick the format: **One archive file (fastest)** makes a single .tar file, much faster over a network drive, that you open in Finder to unpack. **File by file (browsable in Finder)** makes a folder you can browse, but copies slowly to a network drive when a repository has thousands of files.

        **Keep** decides how many backups each repository keeps. Older backups are deleted only after a new one checks out. **Measure Space Used** shows how much room they take.

        ## How long backups take

        Each backup measures how fast it wrote to your backup folder. Before a run, the confirm screen shows how much the backups copy and how long that should take at the last measured speed, and whether a network folder is reached over Wi-Fi or Ethernet. When it will take more than a few minutes, it says so in orange; over Wi-Fi, plugging in Ethernet or choosing a backup folder on this Mac is usually much faster. While a backup runs, the repository shows how much is copied and about how long is left.

        If the backup folder is on a drive that isn't connected, the sidebar says so in orange. With backups on, no clean, scheduled ones included, rewrites anything without a checked backup, so connect the drive or choose another folder first.
        """)),

        HelpTopic(id: "keep", title: String(localized: "Keeping It Clean"), symbol: "checkmark.seal", body: String(localized: """
        Two settings keep new commits clean so you don't have to rewrite history again.

        **Keep it clean as you commit** installs a commit hook that removes co-author lines and "Generated with" footers of the AI tools RepoZest recognizes from each new commit message. Nothing is rewritten and nothing needs a force-push. RepoZest never replaces a hook it didn't write: a repository with its own commit hook, such as one from Husky or lefthook, keeps it.

        **Clean unpushed commits on a schedule** cleans the commits you haven't pushed yet each time RepoZest rechecks your list, here on this Mac. Your next push is a normal push. Nothing already on GitHub changes, and nothing is pushed for you. Like any clean, it saves an undo point and, with backups on, a backup first. Repositories set to .mailmap are left out. It needs **Check the list again** turned on in Settings > General, and RepoZest running, in the menu bar if its window is closed.

        ## Every repository, or one at a time

        Turn either on for every repository in Settings > Cleaning, under **Every Repository**. That includes repositories you add later. A repository's own switch, in its **Safety** card, overrides the setting either way. **Keep Every Repository Clean as You Commit** in the Repository menu is the same switch as the one in Settings.
        """)),

        HelpTopic(id: "github", title: String(localized: "GitHub"), symbol: "link", body: String(localized: """
        Signing in to GitHub lets RepoZest show forks and visibility, add your GitHub repositories, clean your pull request and issue text, and turn branch protection off and back on around a push. Cleaning and pushing work without it, using the Git sign-in already on your Mac.

        ## Signing in

        In Settings > GitHub, choose **Sign In with GitHub…**. RepoZest shows a code. Choose **Copy Code and Open GitHub**, paste the code on the page that opens, and approve RepoZest. The Settings window signs you in on its own after that. You can paste a personal access token with the repo scope instead. Either way the token is kept in your Keychain. If the GitHub CLI is signed in, RepoZest uses its sign-in.

        ## Cleaning text on GitHub

        Pull request descriptions, issue descriptions, and comments can carry the same AI footers as commits. **Clean on GitHub…**, in a repository's **GitHub** card, finds the ones you wrote that have AI co-author lines or footers, lists them, and removes those lines when you confirm. Only your own text is changed, and GitHub keeps the old text in each one's edit history.

        ## Branch protection

        When a push is refused because the branch is protected, and you are an admin of the repository, **Allow Force Push and Push…** turns on force pushes for that branch, pushes, and turns protection back on. For a ruleset, only the rule that blocks force pushes is lifted; every other rule stays in force. RepoZest saves what it changed before changing it, so if the app quits mid-push, it puts protection back the next time it opens.

        GitHub only enforces protection on private repositories for paid plans, so on a free plan, private repositories never block a push.

        ## The contribution graph

        The **GitHub** card says how many commits on the default branch will be yours and whether they count toward your contribution graph. Commits count only when your profile's email is a verified address on your GitHub account; if it isn't, the card says so. In a fork, commits count only after they're merged into the original repository.
        """)),

        HelpTopic(id: "secrets", title: String(localized: "Secrets and Large Files"), symbol: "key", body: String(localized: """
        **Scan History**, in the **Safety** card, looks through every commit for keys, tokens, and credential files. Anything it finds is listed, with the secret itself masked. It searches the branches and tags chosen under **How to Clean**. Files over 1 MB and binary files aren't searched for keys. Tick the ones to remove, and they are taken out of history in the next clean. Removing a secret from history doesn't make it safe again: revoke or rotate it as well, because copies may already exist. A key found in a UTF-16 file can only go with its whole file, which is removed from all history.

        GitHub refuses files over 100 MB. When a push fails for that reason, the repository shows the largest files, and **Strip Files Over 95 MB…** removes every file over 95 MB from history and pushes again.
        """)),

        HelpTopic(id: "collaborators", title: String(localized: "Collaborators and Clones"), symbol: "person.2", body: String(localized: """
        A clean rewrites history, so after the force-push, everyone else's clone and every fork still holds the old history. Pushing from an old clone can bring the old commits back.

        Before cleaning a repository other people use, tell them. **Copy Note for Collaborators** copies a short note that explains what changed and what anyone with a clone runs after the force-push. The safest thing for them is to clone again.

        When a repository has forks or other people's commits, RepoZest asks before force-pushing it, even with **Auto-Push** on, and shows the warning. If you'd rather not rewrite a shared repository at all, use the .mailmap method instead: see **What a Clean Changes**.

        **Not Yours** marks a repository whose remote refuses a test push from you. RepoZest never cleans or pushes those.
        """)),

        HelpTopic(id: "ai", title: String(localized: "AI Tools Recognized"), symbol: "cpu", body: String(localized: """
        RepoZest recognizes AI tools by their bot addresses and GitHub bot names, never by a person's name, so a person named Claude keeps their credit. Settings > Cleaning lists the tools it recognizes.

        **Also Treat as AI** adds your own entries: any author or co-author containing the text, case ignored, is treated as an AI tool.

        **Use RepoZest's list of new AI tools** checks RepoZest's GitHub repository once a day for AI tools added since this version. Only exact bot addresses and GitHub [bot] names are used, and the preview shows every change before a clean.
        """)),

        HelpTopic(id: "extras", title: String(localized: "Menu Bar, Finder, and Terminal"), symbol: "menubar.rectangle", body: String(localized: """
        **Menu bar.** Turn on **Show RepoZest in the menu bar** in Settings > General, and RepoZest keeps running after you close its window, re-reading your repositories on schedule. Nothing is pushed on its own.

        **Notifications.** **Notify me when a run finishes or a repository needs cleaning again** sends a notification for each.

        **Finder badges.** A badge on a repository's folder in Finder shows it needs cleaning. Turn on RepoZest under System Settings > General > Login Items & Extensions > Finder, or choose **Manage in System Settings…** in Settings > General.

        **Finder service.** Select repository folders in Finder and choose **Services > Clean with RepoZest**. If it's missing, turn it on in System Settings > Keyboard > Keyboard Shortcuts > Services.

        **Command line.** Settings > General installs the repozest command. repozest status, preview, clean, undo, secrets, hook, and share use the same engine and profiles as the app. Run repozest --help for details.

        **Updates.** **Check for Updates…** in the RepoZest menu looks for a newer version, and **Check for updates automatically** does it once a day.
        """)),

        HelpTopic(id: "keys", title: String(localized: "Keyboard Shortcuts"), symbol: "keyboard", body: String(localized: """
        | ⌘O | Add Repositories
        | ⇧⌘F | Scan Folder
        | ⇧⌘O | Add from GitHub
        | ⌘R | Run
        | ⌘. | Stop After This Repository
        | ⇧⌘R | Check All Again
        | ⇧⌘P | Preview Changes
        | ⇧⌘L | Last Run Results
        | ⌥⌘R | Show in Finder
        | ⌥⌘L | Show or Hide Console
        | ⌥⌘⌫ | Remove from List
        | ⌘, | Settings
        | ⌘? | RepoZest Help
        """)),

        HelpTopic(id: "trouble", title: String(localized: "Troubleshooting"), symbol: "wrench.and.screwdriver", body: String(localized: """
        **Copying an error.** Every message in RepoZest can be selected and copied. Alerts have **Copy Message**, a repository that needs attention has **Copy Message** in its status card, and right-clicking a repository offers **Copy Status**. The **Console** (⌥⌘L) shows the commands that change things and their output, not the ones that only read. It keeps the most recent text, and **Copy Log** copies it.

        **Extra worktrees.** A repository with extra worktrees (git worktree list) can't be backed up, so it isn't cleaned. **Remove Extra Worktrees…** in its status card moves the clean, unlocked ones to the Trash and keeps their branches. A worktree with uncommitted work, a lock, or commits on no branch stays, and the message says which.

        **The remote has newer commits.** RepoZest never force-pushes over them. If the remote only has new commits on top, **Update from Remote** catches your copy up. If the remote was already cleaned from another copy, **Use Remote Version…** replaces this older copy with it. If both sides have changes the other lacks, **Combine with Remote…** replays your commits on top of the remote's, then you clean again. If both changed the same lines, it stops, leaves your branch as it was, and says what to run.

        **The push was refused by branch protection.** See **GitHub > Branch protection**, or choose **Open Branch Settings** to change it on GitHub.

        **The push asked for a password or was refused for sign-in.** Git on this Mac isn't signed in to the remote. **Sign-In Help** opens GitHub's guide to saving your credentials, then choose **Push Again**.

        **A file is too large.** See **Secrets and Large Files**.

        **Changes couldn't be put back.** If set-aside changes conflict with the cleaned history, they stay saved, and the message says the command that brings them back.

        **Something looks wrong after a clean.** **Undo Last Clean** puts the repository back exactly as it was, for 7 days. After that, use **Restore from Backup**.

        **A tool is missing.** **Setup Check…** in the Repository menu shows what's installed and offers to install what isn't.
        """)),
    ]
}
