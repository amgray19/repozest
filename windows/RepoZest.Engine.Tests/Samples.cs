namespace RepoZest.Engine.Tests;

/// Shapes copied from docs/design/serve-protocol.md (Sam Owner, sam@example.com).
static class Samples
{
    public const string NeedsCleaning =
        """{"analysis":{"authors":[{"commits":1,"email":"noreply@anthropic.com","likelyYou":false,"line":"Claude <noreply@anthropic.com>","role":"ai"},{"commits":1,"email":"pat@example.com","likelyYou":false,"line":"Pat Human <pat@example.com>","role":"kept"},{"commits":1,"email":"sam@example.com","likelyYou":false,"line":"Sam Owner <sam@example.com>","role":"you"}],"commits":3,"footers":1,"hasYours":true,"toClaim":1,"trailers":1},"dirty":false,"finderFiles":0,"isClean":false,"lastCommit":"2026-12-08T22:11:15Z","latestBackup":null,"origin":"/work/remote.git"}""";

    public const string Clean =
        """{"analysis":{"authors":[{"commits":2,"email":"sam@example.com","likelyYou":false,"line":"Sam Owner <sam@example.com>","role":"you"},{"commits":1,"email":"pat@example.com","likelyYou":false,"line":"Pat Human <pat@example.com>","role":"kept"}],"commits":3,"footers":0,"hasYours":true,"toClaim":0,"trailers":0},"dirty":false,"finderFiles":0,"isClean":true,"lastCommit":"2026-12-08T22:11:15Z","latestBackup":"backup-20261208221117Z.tar","origin":"/work/remote.git"}""";

    public const string Hello =
        """{"result":{"platform":"windows","protocol":1,"setup":[{"detail":"git version 2.50.1","id":"git","kind":"tools","ok":true,"title":"Git"},{"detail":"Python 3.13.16","id":"python","kind":"tools","ok":true,"title":"Python 3"},{"detail":"Bundled with RepoZest","id":"filter","kind":"tools","ok":true,"title":"git-filter-repo"},{"detail":"Sam Owner <sam@example.com>","id":"identity","kind":"identity","ok":true,"title":"Your Git identity"},{"detail":"No backup folder chosen","id":"backups","kind":"backups","ok":false,"title":"Backup folder"}],"version":"dev"}}""";

    public const string Profiles =
        """{"result":{"defaultID":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","profiles":[{"aliases":[],"folders":[],"id":"3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60","identity":{"email":"sam@example.com","name":"Sam Owner"},"label":"Personal","setRepoEmail":false}]}}""";

    public static string List(params (string Path, string Inspection)[] repos) =>
        """{"result":{"repos":[""" + string.Join(",", repos.Select(r =>
            "{\"error\":" + (r.Inspection == "null" ? "\"not available\"" : "null")
            + ",\"inspection\":" + r.Inspection + ",\"path\":\"" + r.Path + "\"}")) + "]}}";

    public static string Result(string path, string inspection, bool pushed = false) =>
        "{\"result\":{\"inspection\":" + inspection + ",\"path\":\"" + path + "\",\"pushed\":" + (pushed ? "true" : "false") + "}}";

    public static string Error(string message) => "{\"error\":{\"message\":\"" + message + "\"}}";
}
