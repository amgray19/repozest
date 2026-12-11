# RepoZest

A Mac app that cleans up Git history after working with AI coding tools. For each repository you choose, it:

1. Backs the repository up to a folder you pick (you can turn this off).
2. Credits commits from you (any of your email addresses) and from AI coding agents (Claude Code, GitHub Copilot, Cursor, Aider, Jules, Gemini Code Assist, Devin) to your Git identity.
3. Removes `Co-authored-by` trailers that name an AI tool or you, and footers like "Generated with Claude Code". Removes `.DS_Store` files from history.
4. Verifies the result, then force-pushes every branch and tag.

Other people keep their authorship and credit. AI trailers, AI footers, and `.DS_Store` files are removed from every commit, theirs included, and commit hashes change.

## What else it does

- **Preview and test.** See every commit a clean would change, or run the whole clean on a temporary copy first.
- **Undo.** Every clean saves an undo point, besides the backup. Undo offers it for 7 days; an unpushed clean keeps its undo point file in the repository for up to 180 days.
- **Combine with Remote.** When your copy and the remote have both moved on, your commits are replayed on top of the remote's.
- **Keep it clean.** A commit hook, or a schedule that cleans only unpushed commits, so history doesn't need rewriting again.
- **Secrets and large files.** Finds credential files anywhere in history, and keys in text files up to 1 MB, and removes the ones you choose, and strips files too large for GitHub.
- **GitHub.** Removes AI footers from your pull request, issue, and comment text, and lifts branch protection for a push, then puts it back.
- **No force-push option.** Add a `.mailmap` instead, when other people share the repository.

## Languages

English and 30 others, picked from your Mac's language settings. The translations are machine-made; where one is unclear, the English applies.

## Download

1. Download `RepoZest-<version>.zip` from the [latest release](https://github.com/amgray19/repozest/releases/latest).
2. Unzip it and drag RepoZest to your Applications folder.
3. Open it. It's signed by Leftward Labs and notarized by Apple, so macOS opens it without a warning.

RepoZest checks for new versions once a day and installs them when you agree. To use the `repozest` command-line tool, open Settings > General and choose Install under Command-line tool.

Prefer to build it yourself? See [Build](#build).

## Before you use it

Rewriting history changes every commit hash. Anyone else with a clone has to re-clone, and open pull requests may break. Use it on repositories you own. Check whether your employer or the project you contribute to requires disclosing AI assistance before you remove it.

By default RepoZest refuses to rewrite a repository with uncommitted changes, unless you choose, in that repository's Next Run card, to set the changes aside or commit them first. It refuses to force-push over remote commits you haven't pulled, and never rewrites without a verified local undo point. By default it also makes a checked backup to a folder first; you can turn that off in Settings (the command line tool's `--no-backup` does the same).

## Requirements

macOS 26 and Apple's Command Line Tools (`xcode-select --install`), which provide Git and Python 3. [git-filter-repo](https://github.com/newren/git-filter-repo) is bundled. Pushing uses the Git credentials you already have (an SSH key, or a login saved by `gh auth login` or Git Credential Manager).

## Build

```
swift test                 # engine tests, using real throwaway repositories
scripts/build.sh           # test, build, assemble, and install to /Applications
```

## License

MIT. Bundled git-filter-repo is MIT licensed; see `Resources/Licenses`.
