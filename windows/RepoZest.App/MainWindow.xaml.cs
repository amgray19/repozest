using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using RepoZest.Engine;
using RepoZest.Engine.ViewModels;
using WinRT.Interop;

namespace RepoZest.App;

/// Thin: every handler hands off to <see cref="MainViewModel"/>. Dialogs and pickers are the only UI work here.
public sealed partial class MainWindow : Window
{
    public MainViewModel Vm { get; }

    public MainWindow()
    {
        Vm = new MainViewModel(() => ServeClient.Start(), action => DispatcherQueue.TryEnqueue(() => action()));
        InitializeComponent();
        Title = "RepoZest";
        // For screenshots of both themes without changing the PC's: REPOZEST_THEME=Light or Dark.
        if (Enum.TryParse<ElementTheme>(Environment.GetEnvironmentVariable("REPOZEST_THEME"), out var theme)) Root.RequestedTheme = theme;
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        AppWindow.TitleBar.ButtonBackgroundColor = Microsoft.UI.Colors.Transparent;
        AppWindow.TitleBar.ButtonInactiveBackgroundColor = Microsoft.UI.Colors.Transparent;
        var scale = GetDpiForWindow(WindowNative.GetWindowHandle(this)) / 96.0;
        AppWindow.Resize(new Windows.Graphics.SizeInt32((int)(1280 * scale), (int)(780 * scale)));
        Closed += (_, _) => _ = Vm.DisposeAsync().AsTask();
        Vm.PropertyChanged += (_, e) =>
        {
            // The detail-only answers go stale after any action, so read them again when one ends.
            if (e.PropertyName == nameof(MainViewModel.SelectedRepo) || (e.PropertyName == nameof(MainViewModel.IsBusy) && Vm.IsIdle))
                _ = Vm.LoadDetailsAsync();
        };
        _ = Vm.InitializeAsync();
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern uint GetDpiForWindow(nint window);

    // MARK: the Mac's extras

    void OnFilter(object sender, RoutedEventArgs e) => Vm.FilterIndex = int.Parse((string)((FrameworkElement)sender).Tag);

    void OnStatsSizeChanged(object sender, SizeChangedEventArgs e)
    {
        var across = e.NewSize.Width >= 690 ? 4 : 2;
        for (var i = 0; i < Stats.Children.Count; i++)
        {
            var card = (FrameworkElement)Stats.Children[i];
            Grid.SetRow(card, i / across);
            Grid.SetColumn(card, i % across);
        }
        for (var c = 2; c < 4; c++)
            Stats.ColumnDefinitions[c].Width = across == 4 ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
    }

    void OnReveal(object sender, RoutedEventArgs e)
    {
        if (Vm.SelectedRepo is { } repo && Directory.Exists(repo.DisplayPath))
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("explorer.exe") { ArgumentList = { repo.DisplayPath } })?.Dispose();
    }

    static void Copy(string text)
    {
        var data = new Windows.ApplicationModel.DataTransfer.DataPackage();
        data.SetText(text);
        Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(data);
    }

    void OnCopyError(object sender, RoutedEventArgs e) => Copy(Vm.ErrorMessage ?? "");

    void OnCopyLog(object sender, RoutedEventArgs e) => Copy(Vm.LogText);

    void OnClearLog(object sender, RoutedEventArgs e) => Vm.ClearLog();

    void OnLogChanged(object sender, TextChangedEventArgs e) => LogBox.Select(LogBox.Text.Length, 0);

    void OnRowRightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        if (((FrameworkElement)sender).DataContext is not RepoItemViewModel repo) return;
        Vm.SelectedRepo = repo;
        var menu = new MenuFlyout();
        void Item(string text, RoutedEventHandler click, bool enabled = true)
        {
            var item = new MenuFlyoutItem { Text = text, IsEnabled = enabled };
            item.Click += click;
            menu.Items.Add(item);
        }
        Item("Clean Now", OnClean, Vm.CanCleanSelected);
        menu.Items.Add(new MenuFlyoutSeparator());
        Item("Show in File Explorer", OnReveal);
        Item("Copy Path", (_, _) => Copy(repo.DisplayPath));
        Item("Copy Status", (_, _) => Copy($"{repo.Name}: {repo.StatusText}. {repo.StatusDetail}"));
        menu.Items.Add(new MenuFlyoutSeparator());
        Item("Remove from List", OnRemove, Vm.IsIdle);
        menu.ShowAt((FrameworkElement)sender, e.GetPosition((UIElement)sender));
    }

    void OnDragOver(object sender, DragEventArgs e)
    {
        if (Vm.IsIdle && e.DataView.Contains(Windows.ApplicationModel.DataTransfer.StandardDataFormats.StorageItems))
            e.AcceptedOperation = Windows.ApplicationModel.DataTransfer.DataPackageOperation.Link;
    }

    async void OnDrop(object sender, DragEventArgs e)
    {
        if (!Vm.IsIdle || !e.DataView.Contains(Windows.ApplicationModel.DataTransfer.StandardDataFormats.StorageItems)) return;
        var folders = (await e.DataView.GetStorageItemsAsync()).OfType<Windows.Storage.StorageFolder>().Select(f => f.Path).ToList();
        if (folders.Count > 0) await Vm.AddAsync(folders);
    }

    // MARK: how to clean and worktrees

    async void OnMethod(object sender, RoutedEventArgs e) => await Vm.SetMethodAsync((string)((FrameworkElement)sender).Tag, Vm.IncludeTags);

    async void OnTags(object sender, RoutedEventArgs e) => await Vm.SetMethodAsync(Vm.CleanMethod, ((CheckBox)sender).IsChecked == true);

    async void OnDirtyAction(object sender, RoutedEventArgs e) => await Vm.SetDirtyActionAsync((string)((FrameworkElement)sender).Tag);

    async void OnAllBranches(object sender, RoutedEventArgs e) => await Vm.SetMethodAsync(Vm.CleanMethod, Vm.IncludeTags, allBranches: true);

    async void OnWorktrees(object sender, RoutedEventArgs e)
    {
        var repo = Vm.SelectedRepo;
        if (repo is null || await Vm.ListWorktreesAsync() is not { } found) return;
        var going = found.Worktrees.Where(w => w.Keep is null).Select(w => w.Path).ToList();
        var staying = string.Join("\n", found.Worktrees.Where(w => w.Keep is not null).Select(w => $"{w.Path}: {w.Keep}"));
        if (going.Count == 0)
        {
            await ShowMessageAsync($"No worktree in {repo.Name} can be removed safely", staying);
            return;
        }
        var body = $"Branches and commits stay in {repo.Name}. Each folder goes to the Recycle Bin with everything in it, ignored files such as build output included.\n\n"
            + string.Join("\n", going.Take(8)) + (going.Count > 8 ? $"\n...and {going.Count - 8} more." : "")
            + (staying.Length == 0 ? "" : "\n\nThese stay, so the backup will still be refused until you deal with them:\n" + staying);
        var title = $"Move {(going.Count == 1 ? "1 extra worktree" : $"{going.Count} extra worktrees")} of {repo.Name} to the Recycle Bin?";
        if (await ConfirmAsync(title, body, "Move to Recycle Bin")) await Vm.RemoveWorktreesAsync();
    }

    // MARK: file and list

    async void OnAdd(object sender, RoutedEventArgs e)
    {
        var folder = await PickFolderAsync("Add a Repository");
        if (folder is not null) await Vm.AddAsync([folder]);
    }

    async void OnChooseBackupFolder(object sender, RoutedEventArgs e)
    {
        var folder = await PickFolderAsync("Choose a Backup Folder");
        if (folder is not null) await Vm.SetBackupFolderAsync(folder);
    }

    async void OnScan(object sender, RoutedEventArgs e)
    {
        var folder = await PickFolderAsync("Find Repositories In");
        if (folder is null) return;
        var found = await Vm.ScanAsync(folder);
        if (found is null) return;
        if (found.Count == 0)
        {
            await ShowMessageAsync("No new repositories", "Every repository under that folder is already in your list, or none was found.");
            return;
        }
        var list = new ListView { SelectionMode = ListViewSelectionMode.Multiple, ItemsSource = found, MaxHeight = 360 };
        AutomationProperties.SetName(list, "Repositories found");
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot,
            Title = found.Count == 1 ? "Found 1 repository" : $"Found {found.Count} repositories",
            Content = list,
            PrimaryButtonText = "Add Selected",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
        };
        list.Loaded += (_, _) => list.SelectAll();
        list.SelectionChanged += (_, _) => dialog.IsPrimaryButtonEnabled = list.SelectedItems.Count > 0;
        if (await dialog.ShowAsync() == ContentDialogResult.Primary)
            await Vm.AddAsync(list.SelectedItems.Cast<string>().ToList());
    }

    void OnExit(object sender, RoutedEventArgs e) => Close();

    async void OnRemove(object sender, RoutedEventArgs e) => await Vm.RemoveSelectedAsync();

    async void OnRemoveAccelerator(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        args.Handled = true;
        await Vm.RemoveSelectedAsync();
    }

    // MARK: run and stop

    async void OnCheckAll(object sender, RoutedEventArgs e) => await Vm.CheckAllAsync();

    async void OnRun(object sender, RoutedEventArgs e)
    {
        var text = Vm.DescribeRun();
        if (text is null)
        {
            await ShowMessageAsync("Nothing to clean", "No repository in your list needs cleaning. Use Check All to look again.");
            return;
        }
        if (await ConfirmAsync("Clean every repository that needs it?", text, "Run")) await Vm.RunAsync();
    }

    void OnStop(object sender, RoutedEventArgs e) => Vm.Stop();

    // MARK: the selected repository

    async void OnClean(object sender, RoutedEventArgs e) => await CleanAsync(push: false);

    async void OnCleanPush(object sender, RoutedEventArgs e) => await CleanAsync(push: true);

    async Task CleanAsync(bool push)
    {
        var repo = Vm.SelectedRepo;
        if (repo is null) return;
        var title = push ? $"Clean and push {repo.Name}?" : $"Clean {repo.Name}?";
        if (await ConfirmAsync(title, Vm.DescribeClean(repo, push), push ? "Clean and Push" : "Clean Now"))
            await Vm.CleanSelectedAsync(push);
    }

    async void OnPreview(object sender, RoutedEventArgs e) => await Vm.ShowPreviewAsync();

    void OnBack(object sender, RoutedEventArgs e) => Vm.ClosePreview();

    async void OnUndo(object sender, RoutedEventArgs e) => await Vm.UndoSelectedAsync();

    async void OnCombine(object sender, RoutedEventArgs e)
    {
        var repo = Vm.SelectedRepo;
        if (repo is null) return;
        if (await ConfirmAsync($"Combine {repo.Name} with the remote?", Vm.DescribeCombine(repo), "Combine"))
            await Vm.CombineSelectedAsync();
    }

    // MARK: view and help

    void OnSortName(object sender, RoutedEventArgs e) => Vm.SortIndex = 0;

    void OnSortStatus(object sender, RoutedEventArgs e) => Vm.SortIndex = 1;

    void OnToggleLog(object sender, RoutedEventArgs e) => Vm.LogExpanded = !Vm.LogExpanded;

    async void OnSettings(object sender, RoutedEventArgs e)
    {
        var current = await Vm.LoadSettingsAsync();
        if (current is null) return;
        var enabled = new ToggleSwitch { Header = "Back up before every clean", IsOn = current.BackupsEnabled, OnContent = "On", OffContent = "Off" };
        var folder = new TextBox { Text = current.BackupFolder ?? "", PlaceholderText = "Choose a folder outside your repositories", IsReadOnly = true, MinWidth = 300 };
        var browse = new Button { Content = "Browse..." };
        browse.Click += (_, _) => { if (Win32FolderPicker.Pick(WindowNative.GetWindowHandle(this), "Choose a Backup Folder") is { } f) folder.Text = f; };
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { folder, browse } };
        var mode = new ComboBox { Header = "Backup format", ItemsSource = new[] { "archive", "files" }, SelectedItem = current.BackupMode, MinWidth = 160 };
        var keep = new NumberBox { Header = "Backups to keep per repository (0 keeps all)", Minimum = 0, Value = current.KeepBackups, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact, MinWidth = 160 };
        var backups = new StackPanel
        {
            Spacing = 14,
            Padding = new Thickness(0, 8, 0, 0),
            Children =
            {
                enabled,
                new StackPanel { Spacing = 4, Children = { new TextBlock { Text = "Backup folder" }, row } },
                mode,
                keep,
                new TextBlock { Text = "Before rewriting a repository, RepoZest saves a dated copy here. An archive is a single .tar file, much faster over a network drive. File by file makes a folder you can browse, but copies slowly to a network drive.", TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7, MaxWidth = 440 },
            },
        };
        var stored = await Vm.GetProfilesAsync();
        if (stored is null) return;
        var profiles = new ProfilesEditor(stored, () => Win32FolderPicker.Pick(WindowNative.GetWindowHandle(this), "Choose a Folder"),
            Vm.IdentityDetail.Contains('@') ? (Vm.IdentityName, Vm.IdentityDetail) : ("", ""));
        var tabs = new Pivot { Width = 460, Items = { new PivotItem { Header = "Profiles", Content = profiles.View }, new PivotItem { Header = "Backups", Content = backups } } };
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot, Title = "Settings", Content = tabs,
            PrimaryButtonText = "Save", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        var edited = profiles.Result();
        var saved = await Vm.SaveSettingsAsync(new BackupSettings(folder.Text.Length == 0 ? null : folder.Text, (string)mode.SelectedItem, enabled.IsOn, (int)(double.IsNaN(keep.Value) ? 0 : keep.Value)));
        if (saved && edited is { } list) await Vm.SaveProfilesAsync(list.Profiles, list.DefaultId);
    }

    async void OnClaim(object sender, RoutedEventArgs e)
    {
        var email = (string)((FrameworkElement)sender).Tag;
        if (await ConfirmAsync($"Is {email} you?", "Commits from this address become yours, in every repository this profile covers.", "This Is Me"))
            await Vm.ClaimAsync(email);
    }

    async void OnHelp(object sender, RoutedEventArgs e)
    {
        var steps = new (string Head, string Body)[]
        {
            ("What it does", "RepoZest rewrites a repository's Git history so your commits, and the commits of AI agents working for you, are credited to you. AI co-author lines are removed. Other people keep their credit."),
            ("1. Add repositories", "File > Add Repository picks one repository. File > Scan Folder finds every repository under a folder."),
            ("2. Set a backup folder", "File > Settings. Choose a folder outside your repositories. Each clean saves a backup there first."),
            ("3. Preview, then clean", "Pick a repository and use Preview Changes to see what would change. Clean Now rewrites it locally. Clean and Push also pushes the result."),
            ("4. Undo", "Every clean saves an undo point. Repository > Undo Last Clean puts the old history back."),
            ("Safe by design", "RepoZest refuses to rewrite a repository with uncommitted changes, never force-pushes over commits you don't have, and never touches a repository whose remote isn't yours."),
        };
        var panel = new StackPanel { Spacing = 10 };
        foreach (var (head, body) in steps)
        {
            panel.Children.Add(new TextBlock { Text = head, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
            panel.Children.Add(new TextBlock { Text = body, TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.85 });
        }
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot, Title = "How RepoZest works", CloseButtonText = "Close",
            Content = new ScrollViewer { Content = panel, MaxHeight = 460, Width = 460 },
        };
        await dialog.ShowAsync();
    }

    async void OnAbout(object sender, RoutedEventArgs e) =>
        await ShowMessageAsync("About RepoZest",
            $"RepoZest for Windows. Free and open source (MIT), from Leftward Labs.\nEngine version: {(Vm.EngineVersion.Length == 0 ? "unknown" : Vm.EngineVersion)}");

    void OnErrorClosed(InfoBar sender, InfoBarClosedEventArgs args) => Vm.DismissError();

    // MARK: dialogs and pickers

    Task<string?> PickFolderAsync(string title = "Choose a folder") =>
        Task.FromResult(Win32FolderPicker.Pick(WindowNative.GetWindowHandle(this), title));

    async Task<bool> ConfirmAsync(string title, string body, string primary)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot,
            Title = title,
            Content = new TextBlock { Text = body, TextWrapping = TextWrapping.WrapWholeWords },
            PrimaryButtonText = primary,
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        return await dialog.ShowAsync() == ContentDialogResult.Primary;
    }

    async Task ShowMessageAsync(string title, string body)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot,
            Title = title,
            Content = new TextBlock { Text = body, TextWrapping = TextWrapping.WrapWholeWords },
            CloseButtonText = "OK",
            DefaultButton = ContentDialogButton.Close,
        };
        await dialog.ShowAsync();
    }
}
