using System.Text.Json;

namespace RepoZest.Engine;

// Typed results for docs/design/serve-protocol.md. Keys are lowerCamelCase in the protocol; the client's
// serializer options (Web defaults) match them case-insensitively.

public sealed record SetupItem(string Id, string Kind, string Title, string Detail, bool Ok);

public sealed record HelloResult(string Platform, int Protocol, string Version, IReadOnlyList<SetupItem> Setup);

public sealed record AuthorInfo(string Line, string Email, int Commits, bool LikelyYou, string Role);

public sealed record Analysis(int Commits, int Trailers, int Footers, int ToClaim, bool HasYours, IReadOnlyList<AuthorInfo> Authors);

public sealed record Inspection(
    Analysis Analysis, bool Dirty, int FinderFiles, bool IsClean, DateTimeOffset? LastCommit, string? LatestBackup, string Origin)
{
    /// AI co-author lines plus AI footer lines.
    public int AiLines => Analysis.Trailers + Analysis.Footers;

    /// People other than you whose commits keep their credit.
    public int KeptContributors => Analysis.Authors.Count(a => a.Role == "kept");
}

public sealed record RepoEntry(string Path, Inspection? Inspection, string? Error, RepoChoices? Choices = null, string? ProfileID = null);

public sealed record ListResult(IReadOnlyList<RepoEntry> Repos);

public sealed record PathsResult(IReadOnlyList<string> Paths, IReadOnlyList<string>? Needing = null, IReadOnlyList<ScanCandidate>? Candidates = null, IReadOnlyList<string>? Failed = null);

public sealed record ScanCandidate(string Path, int Kept, int Trailers, int ToClaim, bool BackedUp, string? OlderThan)
{
    public string Pills => string.Join("  ·  ", new[]
    {
        Kept == 0 ? null : Kept == 1 ? "1 other contributor" : $"{Kept} other contributors",
        BackedUp ? "Backed up before" : null,
        OlderThan is null ? null : "Older copy",
    }.Where(p => p is not null));

    public string Counts => $"{(Trailers == 1 ? "1 AI trailer" : $"{Trailers} AI trailers")}, {(ToClaim == 1 ? "1 commit" : $"{ToClaim} commits")} to claim";
}

public sealed record RepoScope(IReadOnlyList<string>? Branches, bool Tags);

/// What the user saved for a repository; `Method` is rewrite or mailmap.
public sealed record RepoChoices(string Method, string? Profile, RepoScope Scope, string DirtyAction = "skip", bool? AutoClean = null, bool? Include = null);

public sealed record InspectResult(Inspection Inspection, string Path, RepoChoices? Choices = null, DateTimeOffset? UndoPoint = null, string? Error = null, string? ProfileID = null);

/// `Keep` says why a checkout stays, or null when it can be removed.
public sealed record Worktree(string Path, string? Keep);

public sealed record WorktreesResult(string Path, IReadOnlyList<string>? Removed, IReadOnlyList<Worktree> Worktrees);

public sealed record Change(
    string Author, DateTimeOffset Date, string? NewAuthor, bool NewCommitter,
    IReadOnlyList<string> RemovedFooters, IReadOnlyList<string> RemovedTrailers, string Sha, string Subject, bool RemovesFinderFiles = false)
{
    public IReadOnlyList<RemovedLine> RemovedLines => RemovedTrailers.Concat(RemovedFooters).Select(t => new RemovedLine(t)).ToList();

    /// What Narrator reads for the row.
    public string AccessibleName => string.Join(". ", new[] { Subject, Day, ShortSha, Credit }.Concat(RemovedLines.Select(l => l.Name)).Where(t => t.Length > 0));
    public string Day => Date.ToLocalTime().ToString("MMM d, yyyy", System.Globalization.CultureInfo.GetCultureInfo("en-US"));

    /// The author change, the committer, and the Finder files: what happens besides the struck-through lines.
    public string Credit => string.Join("\n", new[]
    {
        NewAuthor is not null ? $"{Author} \u2192 {NewAuthor}" : NewCommitter ? "Committer becomes you" : null,
        RemovesFinderFiles ? "Removes .DS_Store files" : null,
    }.Where(l => l is not null));

    public string ShortSha => Sha.Length > 8 ? Sha[..8] : Sha;

    /// One line for the Preview page: who gets the credit and which lines go.
    public string Detail
    {
        get
        {
            var parts = new List<string>();
            if (NewAuthor is not null) parts.Add($"Author {Author} becomes {NewAuthor}");
            else if (NewCommitter) parts.Add("Committer becomes you");
            var removed = RemovedFooters.Count + RemovedTrailers.Count;
            if (removed > 0) parts.Add(removed == 1 ? "1 AI line removed" : $"{removed} AI lines removed");
            return string.Join(". ", parts);
        }
    }
}

public sealed record RemovedLine(string Text)
{
    public string Name => $"Removed: {Text}";
}

public sealed record PreviewResult(IReadOnlyList<Change> Changes, string Path, IReadOnlyList<string>? Mailmap = null);

public sealed record UndoLosses(string Path, DateTimeOffset? Date, IReadOnlyList<string> Losses);

public sealed record PlanJob(string Path, string Job, string Credit, bool Mailmap);

/// What a run would do, decided by the engine (`run.plan`).
public sealed record RunPlan(
    IReadOnlyList<PlanJob> Jobs, string Summary, int SafetyCopies, int Rewrites, int ForcePushes, int PlainPushes,
    int MailmapCleans, bool Cleans, bool BackupsEnabled);

public sealed record HooksResult(IReadOnlyList<string> Failed);

/// `Cleaned` is false only for "force-push as is".
public sealed record CleanResult(Inspection Inspection, string Path, bool Pushed, bool Cleaned = true);

public sealed record UndoResult(Inspection Inspection, string Path);

/// The protocol does not document the shape of a combined branch, so each entry stays raw JSON.
public sealed record CombineResult(IReadOnlyList<JsonElement> Branches, Inspection Inspection, string Path);

public sealed record ProfileIdentity(string Name, string Email);

/// `Aliases` and `Folders` are lists of text in the engine; the protocol does not show their items.
public sealed record Profile(
    IReadOnlyList<string> Aliases, IReadOnlyList<string> Folders, string Id, ProfileIdentity Identity,
    string Label, bool SetRepoEmail, bool? Sign);

public sealed record ProfilesResult(string? DefaultID, IReadOnlyList<Profile> Profiles);

public sealed record BackupSettings(string? BackupFolder, string BackupMode, bool BackupsEnabled, int KeepBackups, IReadOnlyList<string>? ExtraAI = null, bool ScanHidden = false, bool UseRemoteAI = true, IReadOnlyList<string>? RemoteAI = null, bool AutoCleanAll = false, bool HookAll = false, IReadOnlyList<string>? BuiltInAI = null);

/// Events the engine sends before a reply, tagged with the request they belong to.
public abstract record EngineEvent(int Id);

public sealed record LogEvent(int Id, string Text) : EngineEvent(Id);

public sealed record StatusEvent(int Id, string Text) : EngineEvent(Id);

/// `Total` is an estimate in bytes, or null when unknown.
public sealed record ProgressEvent(int Id, long Done, long? Total) : EngineEvent(Id);

/// The engine answered with `error.message`, which is user-facing text.
public class EngineException(string message, string? code = null) : Exception(message)
{
    /// Set for the few failures a client acts on by kind, such as "diverged" or "worktrees".
    public string? Code { get; } = code;
}

/// The engine process ended, or could not be reached, before the request was answered.
public sealed class EngineExitedException(string message) : EngineException(message);

public sealed record BackupEntry(string Name, string Path, DateTimeOffset? Date)
{
    public string Title => Date is { } d ? d.ToLocalTime().ToString("g") : Name;
}
public sealed record SafetyResult(string Path, string Hook, string? HookReason, IReadOnlyList<BackupEntry> Backups, IReadOnlyList<string> Branches, string? BackupProblem = null);
public sealed record ShareMonth(DateTimeOffset Month, string Tool, int Commits);
public sealed record ShareResult(int Commits, int AiCommits, int Percent, IReadOnlyDictionary<string, int> ByTool, IReadOnlyList<ShareMonth>? Months = null);
public sealed record RestoreResult(string Path, string? Replaced, Inspection Inspection);
public sealed record SecretItem(string Id, string Kind, string Label, string Path, string Preview);
public sealed record SecretsResult(string Path, IReadOnlyList<SecretItem> Findings);
public sealed record TrialOutcome(int Planned, bool Ok, IReadOnlyList<string> Mismatches, int AiLinesLeft, int ToClaimLeft);

public sealed record BackupEstimate(long Bytes, double? BytesPerSecond, bool Remote);

public sealed record GitHubAccount(bool SignedIn, string? Login, string? Source, bool Rejected);
public sealed record DeviceSignIn(string UserCode, string VerificationUri);
public sealed record GitHubInfo(string Path, string FullName, bool Private, int Forks, string? Parent, bool? CanPush, bool? Admin = null);
public sealed record GitHubInfoResult(IReadOnlyList<GitHubInfo> Repos);
public sealed record GitHubListed(string FullName, bool Private, bool Fork);
public sealed record GitHubListResult(IReadOnlyList<GitHubListed> Repos);
public sealed record GitHubTextChange(string Id, string Label, int? Number, string Title);
public sealed record GitHubTexts(int Total, IReadOnlyList<GitHubTextChange> Changes);
public sealed record CloneResult(IReadOnlyList<string> Paths, IReadOnlyList<string> Failed);
public sealed record CleanedTexts(int Cleaned);
public sealed record ProtectionWarnings(IReadOnlyList<string> Warnings);

/// `Reason` says what only this folder holds, or null when the remote has it all.
public sealed record RecycleCheck(string Path, string? Reason);

public sealed record AutoCleaned(string Path, int Commits);
public sealed record AutoCleanResult(IReadOnlyList<AutoCleaned> Cleaned, IReadOnlyList<string> Failed);

public sealed record GraphNote(bool Fork, int Yours, string Branch, string Email, bool? Verified, bool Known);
public sealed record BackupUse(string Name, int Count, long Bytes);
public sealed record BackupUsageResult(IReadOnlyList<BackupUse> Repos);

public sealed record LocalCopy(string FullName, IReadOnlyList<string> Paths);
public sealed record LocalCopies(IReadOnlyList<LocalCopy> Repos);

public sealed record AccessCheck(string Path, bool NotYours, bool Known);
public sealed record CopiesCheck(IReadOnlyDictionary<string, string> Older);
