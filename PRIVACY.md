# RepoZest Privacy Policy

RepoZest is made by Leftward Labs LLC. It does not track how you use it, and it has no crash reporting, ads, or accounts of its own. Leftward Labs does not receive your repositories, your Git identity, or anything else from the app.

## What stays on your computer

Your profiles, your list of repositories, your settings, and your backups stay on your computer, or in the backup folder you choose. The names and email addresses in your profiles are also written into the commits RepoZest rewrites, so they go wherever you push those commits, and anyone who can read that repository can see them. A GitHub token you sign in with is kept in the Keychain on a Mac and in Credential Manager on Windows.

## What uses the network

- **Git:** fetch, push, and checks of your repositories' remotes, sent to the servers those repositories name.
- **GitHub:** if you sign in to GitHub in RepoZest, or the GitHub CLI is signed in, RepoZest uses that token with GitHub. When it starts, it asks GitHub about your account and about the GitHub repositories in your list (such as whether each is private or a fork). It also uses the token to show your other repositories and to do the GitHub actions you ask for.
- **AI list:** unless you turn it off, RepoZest downloads a public list of AI tool identities from GitHub. It tries until a download succeeds, then checks at most once a day. A GitHub token, if present, may be sent with that request.
- **Updates:** the Mac app checks GitHub for a new version once a day. That check, and the download of an update, send your GitHub token if one is present.

GitHub handles those requests under the GitHub Privacy Statement.

## Diagnostics

Export Diagnostics writes a file on your computer. It is sent only if you send it yourself.

## Questions

Open an issue at https://github.com/amgray19/repozest/issues. Do not include tokens or private repository contents.
