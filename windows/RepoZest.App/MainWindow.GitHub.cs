using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using RepoZest.Engine;
using Windows.ApplicationModel.DataTransfer;
using WinRT.Interop;

namespace RepoZest.App;

/// GitHub screens, worded as the Mac's.
public sealed partial class MainWindow
{
    const string TokenUrl = "https://github.com/settings/tokens/new?scopes=repo&description=RepoZest";

    async Task StartGitHub()
    {
        await Vm.LoadGitHubAsync();
        var warnings = await Vm.RestoreProtectionAsync();
        if (warnings.Count > 0) await ShowMessageAsync("Branch protection may still be off", string.Join("\n\n", warnings));
        await Vm.CheckRemotesAsync();
    }

    async void OnLiftProtection(object sender, RoutedEventArgs e)
    {
        if (Vm.SelectedRepo is not { } repo) return;
        if (await ConfirmAsync($"Allow force pushes for {repo.Name} just for this push?", "RepoZest turns on \"Allow force pushes\" for its protected branches and lifts only the force-push rule from repository rulesets, pushes, then puts every setting back the way it was.", "Push"))
            await Vm.PushThroughProtectionAsync(repo);
    }

    async void OnCleanGitHub(object sender, RoutedEventArgs e)
    {
        if (Vm.SelectedRepo is not { } repo || await Vm.ReadGitHubTextAsync() is not { } texts) return;
        if (texts.Changes.Count == 0)
        {
            await ShowMessageAsync("Already clean on GitHub", $"None of your {texts.Total} descriptions and comments in {repo.Name} has an AI co-author line or footer.");
            return;
        }
        var list = string.Join("\n", texts.Changes.Take(8).Select(c => $"{c.Label}{(c.Number is { } n ? $" #{n}" : "")}: {c.Title}"));
        if (texts.Changes.Count > 8) list += $"\nand {texts.Changes.Count - 8} more";
        var title = texts.Changes.Count == 1 ? "Clean 1 description or comment on GitHub?" : $"Clean {texts.Changes.Count} descriptions and comments on GitHub?";
        if (await ConfirmAsync(title, $"AI co-author lines and \"Generated with\" footers are removed from:\n\n{list}\n\nGitHub keeps the old text in each one's edit history.", "Clean on GitHub"))
            await Vm.CleanGitHubTextAsync(repo);
    }

    async void OnAddFromGitHub(object sender, RoutedEventArgs e)
    {
        if (!Vm.GitHubSignedIn)
        {
            await ShowMessageAsync("Sign in to GitHub first", "Sign in under File > Settings > GitHub, then add your repositories from GitHub.");
            return;
        }
        if (await Vm.ListGitHubAsync() is not { } repos) return;
        var picked = new HashSet<string>();
        var onPC = new Dictionary<string, IReadOnlyList<string>>();
        var list = new ListView { SelectionMode = ListViewSelectionMode.Multiple, Height = 320 };
        // A short window has less room than the list asks for.
        list.Height = Math.Clamp(Root.ActualHeight - 420, 120, 320);
        var search = new TextBox { PlaceholderText = "Search" };
        var looking = new TextBlock { Text = "Looking for copies already on this PC…", Opacity = 0.7, FontSize = 12 };
        var keep = new RadioButtons { Header = "After cleaning", Items = { "Keep the local copies", "Move them to the Recycle Bin once they're cleaned and pushed" }, SelectedIndex = 0 };
        var filling = false;
        void Fill()
        {
            filling = true;
            list.Items.Clear();
            foreach (var r in repos.Where(r => r.FullName.Contains(search.Text, StringComparison.OrdinalIgnoreCase)))
            {
                var copies = onPC.GetValueOrDefault(r.FullName);
                var where = copies is null ? "" : copies.Count == 1 ? $"\nOn this PC at {copies[0]}"
                    : $"\n{copies.Count} copies on this PC: {string.Join(", ", copies)}. Add the one you mean with Add Repositories.";
                var item = new ListViewItem
                {
                    Content = new TextBlock { Text = $"{r.FullName}  ·  {(r.Private ? "Private" : "Public")}{(r.Fork ? "  ·  Fork" : "")}{where}", TextWrapping = TextWrapping.Wrap },
                    Tag = r.FullName,
                    // Which of several copies is the live one can't be guessed.
                    IsEnabled = copies is not { Count: > 1 },
                };
                AutomationProperties.SetName(item, $"{r.FullName}{where}");
                list.Items.Add(item);
                if (picked.Contains(r.FullName)) list.SelectedItems.Add(item);
            }
            filling = false;
        }
        var body = new StackPanel
        {
            Spacing = 10, Width = 440,
            Children =
            {
                new TextBlock { Text = repos.Count == 0 ? "Every GitHub repository is in your list." : "Your repositories that aren't in the list. Ones already on this PC are added from where they are; the rest are cloned.", TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7 },
                looking, search, list, keep,
            },
        };
        var dialog = new ContentDialog { XamlRoot = Content.XamlRoot, Title = "Add from GitHub", Content = body, PrimaryButtonText = "Add", CloseButtonText = "Cancel", IsPrimaryButtonEnabled = false };
        void Label()
        {
            var here = picked.Count(onPC.ContainsKey);
            var clone = picked.Count - here;
            // Not before the search for copies on this PC ends: a repository already here would be cloned again.
            dialog.IsPrimaryButtonEnabled = picked.Count > 0 && looking.Visibility == Visibility.Collapsed;
            dialog.PrimaryButtonText = picked.Count == 0 ? "Add" : clone == 0 ? $"Add {here}" : here == 0 ? $"Clone {clone}..." : $"Add {here}, Clone {clone}...";
        }
        // A repository stays ticked while a search hides it.
        list.SelectionChanged += (_, args) =>
        {
            if (filling) return;
            foreach (ListViewItem i in args.AddedItems) picked.Add((string)i.Tag);
            foreach (ListViewItem i in args.RemovedItems) picked.Remove((string)i.Tag);
            Label();
        };
        search.TextChanged += (_, _) => Fill();
        Fill();
        async void Look()
        {
            foreach (var copy in await Vm.FindLocalCopiesAsync())
            {
                onPC[copy.FullName] = copy.Paths;
                if (copy.Paths.Count > 1) picked.Remove(copy.FullName);
            }
            looking.Visibility = Visibility.Collapsed;
            Fill();
            Label();
        }
        Look();
        if (await ShowAsync(dialog) != ContentDialogResult.Primary || !await StillIdleAsync()) return;
        var existing = picked.Where(onPC.ContainsKey).Select(n => onPC[n][0]).ToList();
        var toClone = picked.Where(n => !onPC.ContainsKey(n)).ToList();
        string? folder = null;
        if (toClone.Count > 0 && (folder = await PickFolderAsync("Clone Here")) is null) return;
        await Vm.CloneAsync(toClone, folder, existing, recycle: keep.SelectedIndex == 1);
    }

    bool _recycling;

    async Task RecyclePushedClones()
    {
        if (_recycling) return;
        _recycling = true;
        try
        {
            await Vm.RecycleReadyAsync(path => RecycleBin.Send(WindowNative.GetWindowHandle(this), path));
        }
        finally { _recycling = false; }
    }

    /// The Settings > GitHub tab. Its buttons act at once; Save and Cancel don't apply to them.
    (FrameworkElement View, Action Close) GitHubTab()
    {
        var panel = new StackPanel { Spacing = 10, Padding = new Thickness(0, 8, 0, 0) };
        CancellationTokenSource? flow = null;
        var error = new TextBlock { TextWrapping = TextWrapping.WrapWholeWords };
        void Fill()
        {
            panel.Children.Clear();
            var account = Vm.GitHubAccount;
            if (account.SignedIn)
            {
                panel.Children.Add(new TextBlock { Text = account.Login is null ? "Signed in. GitHub can't be reached right now." : $"Signed in as {account.Login}" });
                panel.Children.Add(new TextBlock { Text = $"Token from {account.Source}", Opacity = 0.7 });
                var outButton = new Button { Content = "Sign Out" };
                ToolTipService.SetToolTip(outButton, account.Source == "GitHub CLI"
                    ? "Forgets it in RepoZest. The GitHub CLI stays signed in, so it's used again at the next launch."
                    : "Deletes the token from your Credential Manager");
                outButton.Click += async (_, _) => { await Vm.SignOutAsync(); Fill(); };
                panel.Children.Add(outButton);
            }
            else
            {
                var browser = new Button { Content = "Sign In with GitHub..." };
                var code = new TextBlock { FontSize = 24, FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Consolas"), IsTextSelectionEnabled = true, Visibility = Visibility.Collapsed };
                var open = new Button { Content = "Copy Code and Open GitHub", Visibility = Visibility.Collapsed };
                var token = new PasswordBox { Header = "Personal access token", PlaceholderText = "github_pat_… or ghp_…" };
                var signIn = new Button { Content = "Sign In" };
                // Wired once: a second try only replaces the code this button copies.
                DeviceSignIn? device = null;
                open.Click += async (_, _) =>
                {
                    if (device is null) return;
                    var data = new DataPackage();
                    data.SetText(device.UserCode);
                    Clipboard.SetContent(data);
                    if (Uri.TryCreate(device.VerificationUri, UriKind.Absolute, out var url) && url is { Scheme: "https", Host: "github.com" })
                        await Windows.System.Launcher.LaunchUriAsync(url);
                };
                browser.Click += async (_, _) =>
                {
                    browser.IsEnabled = false;
                    error.Text = "Asking GitHub for a code…";
                    var source = flow = new CancellationTokenSource();
                    try
                    {
                        device = await Vm.StartDeviceSignInAsync(source.Token);
                        code.Text = device.UserCode;
                        code.Visibility = open.Visibility = Visibility.Visible;
                        error.Text = "Copy the code, paste it on the GitHub page that opens, and approve RepoZest. This window signs you in on its own after that.";
                        await Vm.FinishDeviceSignInAsync(source.Token);
                        error.Text = "";
                        Fill();
                    }
                    catch (OperationCanceledException)
                    {
                        browser.IsEnabled = true;
                        code.Visibility = open.Visibility = Visibility.Collapsed;
                    }
                    catch (EngineException x) { error.Text = x.Message; browser.IsEnabled = true; code.Visibility = open.Visibility = Visibility.Collapsed; }
                };
                signIn.Click += async (_, _) =>
                {
                    if (token.Password.Trim().Length == 0) return;
                    flow?.Cancel();   // the browser sign-in's wait holds the engine
                    error.Text = "Checking…";
                    if (await Vm.SignInAsync(token.Password.Trim())) { error.Text = ""; Fill(); }
                    else error.Text = Vm.ErrorMessage ?? "";
                };
                foreach (var child in new UIElement[] { browser, code, open, token, signIn, new HyperlinkButton { Content = "Create a Token on GitHub", NavigateUri = new Uri(TokenUrl), Padding = new Thickness(0) } })
                    panel.Children.Add(child);
            }
            panel.Children.Add(error);
            panel.Children.Add(new TextBlock
            {
                Text = "If the GitHub CLI is signed in (gh auth login), RepoZest uses its sign-in. Otherwise, paste a token with the repo scope; it's kept in Windows Credential Manager. Signing in lets RepoZest show forks and visibility, clean your pull request descriptions, add your GitHub repositories, and turn branch protection off and back on around a push.",
                TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7, FontSize = 12,
            });
        }
        Fill();
        return (new ScrollViewer { Content = panel, MaxHeight = 420 }, () => flow?.Cancel());
    }
}
