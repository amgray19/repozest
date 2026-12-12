using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using RepoZest.Engine;

namespace RepoZest.App;

/// Settings > Profiles: the Mac's fields and wording. Edits stay here until the dialog's Save.
sealed class ProfilesEditor
{
    sealed class Draft
    {
        public string Id = Guid.NewGuid().ToString().ToUpperInvariant();
        public string Label = "Personal", Name = "", Email = "", Aliases = "", Folders = "";
        public bool SetRepoEmail, Sign;
    }

    readonly List<Draft> _drafts;
    readonly ComboBox _which = new() { Header = "Profile", MinWidth = 220 };
    readonly TextBox _label = new() { Header = "Label", PlaceholderText = "Personal, Work, Client..." };
    readonly TextBox _name = new() { Header = "Name" };
    readonly TextBox _email = new() { Header = "Email" };
    readonly TextBox _aliases = new() { Header = "Other Email Addresses (one per line)", AcceptsReturn = true, Height = 90 };
    readonly TextBox _folders = new() { Header = "Folders (one per line)", AcceptsReturn = true, Height = 70 };
    readonly CheckBox _setRepo = new() { Content = "Set this identity in each repository it cleans" };
    readonly CheckBox _sign = new() { Content = "Sign cleaned commits with my Git signing key" };
    readonly TextBlock _isDefault = new() { Opacity = 0.7, FontSize = 12 };
    Draft? _shown;
    string _defaultId;
    readonly string _original;
    readonly List<Draft> _saved;
    readonly string _savedDefault;

    public ScrollViewer View { get; }

    public ProfilesEditor(ProfilesResult? stored, Func<string?> pickFolder, (string Name, string Email) git)
    {
        _drafts = stored?.Profiles.Select(p => new Draft
        {
            Id = p.Id, Label = p.Label, Name = p.Identity.Name, Email = p.Identity.Email,
            Aliases = string.Join("\r", p.Aliases), Folders = string.Join("\r", p.Folders),
            SetRepoEmail = p.SetRepoEmail, Sign = p.Sign == true,
        }).ToList() ?? [];
        if (_drafts.Count == 0) _drafts.Add(new Draft { Name = git.Name, Email = git.Email });
        _defaultId = stored?.DefaultID ?? _drafts[0].Id;

        _saved = _drafts.Select(Copy).ToList();
        _savedDefault = _defaultId;

        var revert = new Button { Content = "Revert" };
        revert.Click += (_, _) =>
        {
            _shown = null;
            _drafts.Clear();
            _drafts.AddRange(_saved.Select(Copy));
            _defaultId = _savedDefault;
            Fill(Math.Max(0, _drafts.FindIndex(d => d.Id == _defaultId)));
        };
        var add = new Button { Content = "Add Profile" };
        var delete = new Button { Content = "Delete" };
        var makeDefault = new Button { Content = "Make Default" };
        var addFolder = new Button { Content = "Add Folder..." };
        add.Click += (_, _) => { Keep(); _drafts.Add(new Draft { Label = "New Profile" }); Fill(_drafts.Count - 1); };
        delete.Click += (_, _) =>
        {
            if (_drafts.Count < 2 || _shown is null) return;
            _drafts.Remove(_shown);
            if (_defaultId == _shown.Id) _defaultId = _drafts[0].Id;
            _shown = null;
            Fill(0);
        };
        makeDefault.Click += (_, _) => { if (_shown is { } d) { _defaultId = d.Id; ShowDefault(); } };
        addFolder.Click += (_, _) => { if (pickFolder() is { } f) _folders.Text = string.Join("\r", Lines(_folders.Text).Append(f)); };
        _which.SelectionChanged += (_, _) =>
        {
            if (_which.SelectedIndex < 0 || _drafts[_which.SelectedIndex] == _shown) return;
            Keep();
            Show(_drafts[_which.SelectedIndex]);
        };

        var panel = new StackPanel { Spacing = 10, Padding = new Thickness(0, 8, 16, 0) };
        foreach (var child in new UIElement[]
        {
            new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { _which, add, delete } },
            _label, _name, _email, _aliases,
            Note("Commits from these addresses become this identity. Other profiles' addresses are left alone."),
            _folders, addFolder,
            Note("Repositories inside these folders use this profile. The closest folder wins, and you can pick a profile for any one repository."),
            _setRepo, _sign,
            Note("Setting the identity means new commits in those repositories carry it even when your global Git setting is different. Signing uses the GPG or SSH key in git config user.signingkey and signs only commits you both wrote and committed, so GitHub shows them as Verified again."),
            new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { makeDefault, _isDefault, revert } },
        }) panel.Children.Add(child);
        View = new ScrollViewer { Content = panel, MaxHeight = 420 };
        Fill(Math.Max(0, _drafts.FindIndex(d => d.Id == _defaultId)));
        _original = Snapshot();
    }

    static Draft Copy(Draft d) => new()
    {
        Id = d.Id, Label = d.Label, Name = d.Name, Email = d.Email, Aliases = d.Aliases, Folders = d.Folders, SetRepoEmail = d.SetRepoEmail, Sign = d.Sign,
    };

    static TextBlock Note(string text) => new() { Text = text, TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7, FontSize = 12 };

    static IEnumerable<string> Lines(string text) =>
        text.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

    void Fill(int select)
    {
        _which.Items.Clear();
        foreach (var d in _drafts) _which.Items.Add(d.Label);
        Show(_drafts[select]);
        _which.SelectedIndex = select;
    }

    void Show(Draft d)
    {
        _shown = d;
        (_label.Text, _name.Text, _email.Text, _aliases.Text, _folders.Text) = (d.Label, d.Name, d.Email, d.Aliases, d.Folders);
        (_setRepo.IsChecked, _sign.IsChecked) = (d.SetRepoEmail, d.Sign);
        ShowDefault();
    }

    void ShowDefault() => _isDefault.Text = _shown?.Id == _defaultId ? "Default" : "";

    void Keep()
    {
        if (_shown is not { } d) return;
        (d.Label, d.Name, d.Email, d.Aliases, d.Folders) = (_label.Text.Trim(), _name.Text.Trim(), _email.Text.Trim(), _aliases.Text, _folders.Text);
        (d.SetRepoEmail, d.Sign) = (_setRepo.IsChecked == true, _sign.IsChecked == true);
    }

    string Snapshot()
    {
        Keep();
        return _defaultId + string.Join("|", _drafts.Select(d => $"{d.Id};{d.Label};{d.Name};{d.Email};{string.Join(",", Lines(d.Aliases))};{string.Join(",", Lines(d.Folders))};{d.SetRepoEmail};{d.Sign}"));
    }

    /// The list to save, or null when nothing was edited.
    public (IReadOnlyList<Profile> Profiles, string DefaultId)? Result() =>
        Snapshot() == _original ? null
        : (_drafts.Select(d => new Profile(Lines(d.Aliases).ToList(), Lines(d.Folders).ToList(), d.Id,
            new ProfileIdentity(d.Name, d.Email), d.Label, d.SetRepoEmail, d.Sign)).ToList(), _defaultId);
}
