using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Input;
using RepoZest.Engine;
using RepoZest.Engine.ViewModels;
using WinRT.Interop;

namespace RepoZest.App;

/// Thin: every handler hands off to <see cref="MainViewModel"/>. Dialogs and pickers are the only UI work here.
public sealed partial class MainWindow : Window
{
    public MainViewModel Vm { get; }

    public MainWindow(IReadOnlyList<string>? folders = null)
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
        HelpWindow.KeepAtLeast(AppWindow, (int)(900 * scale), (int)(620 * scale));
        Closed += (_, _) => _ = Vm.DisposeAsync().AsTask();
        Vm.PropertyChanged += (_, e) =>
        {
            // The detail-only answers go stale after any action, so read them again when one ends.
            if (e.PropertyName == nameof(MainViewModel.SelectedRepo) || (e.PropertyName == nameof(MainViewModel.IsBusy) && Vm.IsIdle))
                _ = Vm.LoadDetailsAsync();
        };
        if (AppFile(Path.Combine("logs", "repozest.log")) is { } logFile) Vm.DiskLog = new RotatingLog(logFile);
        _started = Start(folders ?? []);
#if DEBUG
        // For screenshots: the scan results without driving the system folder picker.
        if (Environment.GetEnvironmentVariable("REPOZEST_SCAN") is { Length: > 0 } scanFolder) Root.Loaded += async (_, _) => { await _started; await ScanIn(scanFolder); };
#endif
        AppWindow.SetIcon(IconPath);
        // Comma and period have no VirtualKey names, so these three are wired here.
        AddShortcut((Windows.System.VirtualKey)188, Windows.System.VirtualKeyModifiers.Control, () => OnSettings(this, new RoutedEventArgs()));
        AddShortcut((Windows.System.VirtualKey)190, Windows.System.VirtualKeyModifiers.Control, Vm.Stop);
        AddShortcut(Windows.System.VirtualKey.R, Windows.System.VirtualKeyModifiers.Control | Windows.System.VirtualKeyModifiers.Shift, () => OnCheckAll(this, new RoutedEventArgs()));
        ((FrameworkElement)Content).Loaded += (_, _) => ShowHelpOnFirstLaunch();
        _recheck.Tick += async (_, _) =>
        {
            // A scheduled job under an open dialog would keep what the dialog approves from starting.
            if (!Vm.IsIdle || DialogOpen) return;
            if (await Vm.AutoCleanAsync() is { } done && _notify) _tray?.Notify("RepoZest", done);
            if (Vm.IsIdle && !DialogOpen) OnCheckAll(this, new RoutedEventArgs());
        };
        SetRecheck(LoadRecheckHours());
        _notify = ReadChoice("notify") == "1";
        AutoPushItem.IsChecked = ReadChoice("auto-push") == "1";
        Vm.SetRecycle(ReadChoice("recycle-after-push").Split('\n', StringSplitOptions.RemoveEmptyEntries));
        Vm.PropertyChanged += (_, args) =>
        {
            if (args.PropertyName == nameof(Vm.RecycleAfterPush)) WriteChoice("recycle-after-push", string.Join("\n", Vm.RecycleAfterPush));
        };
        SetTray(ReadChoice("tray") == "1");
        AppWindow.Closing += OnClosingWindow;
        Closed += (_, _) => _tray?.Dispose();
        var busy = false;
        Vm.PropertyChanged += (_, args) =>
        {
            if (args.PropertyName is nameof(Vm.Subtitle) or nameof(Vm.IsBusy)) UpdateTray();
            if (args.PropertyName != nameof(Vm.IsBusy)) return;
            if (!Vm.IsBusy) _lastChecked = DateTime.Now;
            if (!Vm.IsBusy) _ = RecyclePushedClones();
            if (busy && !Vm.IsBusy && _notify && Vm.TookRun()) _tray?.Notify("RepoZest", "The run finished.");
            busy = Vm.IsBusy;
        };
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
        Item("Push Only", OnPushOnly, Vm.IsIdle && repo.HasRemote);
        menu.Items.Add(new MenuFlyoutSeparator());
        Item("Show in File Explorer", OnReveal);
        Item("Open in Terminal", (_, _) => OpenTerminal(repo.DisplayPath));
        Item("Copy Path", (_, _) => Copy(repo.DisplayPath));
        Item("Copy Status", (_, _) => Copy($"{repo.Name}: {repo.StatusText}. {repo.StatusDetail}"));
        menu.Items.Add(new MenuFlyoutSeparator());
        Item("Remove from List", OnRemove, Vm.IsIdle);
        menu.ShowAt((FrameworkElement)sender, e.GetPosition((UIElement)sender));
    }

    async void OnPushOnly(object sender, RoutedEventArgs e)
    {
        var repo = Vm.SelectedRepo;
        if (repo is null) return;
        if (await ConfirmAsync($"Push {repo.Name}?", Vm.DescribePush(repo), "Push"))
            await Vm.PushSelectedAsync(repo);
    }

    async void OnPushAgain(object sender, RoutedEventArgs e) => await Vm.PushSelectedAsync();

    async void OnHookToggled(object sender, RoutedEventArgs e) => await Vm.SetHookAsync(((ToggleSwitch)sender).IsOn);

    void OnRecycleToggled(object sender, RoutedEventArgs e) => Vm.SetRecycleSelected(((ToggleSwitch)sender).IsOn);

    async void OnScanSecrets(object sender, RoutedEventArgs e) => await Vm.ScanSecretsAsync();

    async void OnTrial(object sender, RoutedEventArgs e) => await Vm.TryInACopyAsync();

    void OnBackupsOpening(object? sender, object e)
    {
        var menu = (MenuFlyout)sender!;
        menu.Items.Clear();
        if (Vm.SelectedRepo is not { } repo) return;
        foreach (var backup in Vm.Backups)
        {
            var item = new MenuFlyoutItem { Text = backup.Title, IsEnabled = Vm.IsIdle };
            item.Click += async (_, _) =>
            {
                if (await ConfirmAsync($"Replace {repo.Name} with the backup from {backup.Title}?",
                    "The current folder, including any uncommitted work, moves to the Recycle Bin, and the backup takes its place.", "Restore"))
                    await Vm.RestoreAsync(backup, repo);
                await Vm.LoadDetailsAsync();
            };
            menu.Items.Add(item);
        }
    }

    void OnProfilesOpening(object? sender, object e)
    {
        var menu = (MenuFlyout)sender!;
        menu.Items.Clear();
        void Choice(string text, string id, bool on)
        {
            var item = new RadioMenuFlyoutItem { Text = text, IsChecked = on, IsEnabled = Vm.IsIdle };
            item.Click += async (_, _) => await Vm.SetProfileAsync(id);
            menu.Items.Add(item);
        }
        Choice("Automatic (by folder)", "", Vm.ProfileChoice is null);
        menu.Items.Add(new MenuFlyoutSeparator());
        foreach (var p in Vm.ProfileList)
            Choice($"{p.Label}: {p.Identity.Email}", p.Id, string.Equals(p.Id, Vm.ProfileChoice, StringComparison.OrdinalIgnoreCase));
    }

    void OnBranchesOpening(object? sender, object e)
    {
        var menu = (MenuFlyout)sender!;
        menu.Items.Clear();
        void Choice(string text, string? branch, bool on)
        {
            var item = new RadioMenuFlyoutItem { Text = text, IsChecked = on, IsEnabled = Vm.IsIdle };
            item.Click += async (_, _) => await Vm.SetBranchAsync(branch);
            menu.Items.Add(item);
        }
        Choice("All branches", null, Vm.Branches is null);
        menu.Items.Add(new MenuFlyoutSeparator());
        foreach (var b in Vm.LocalBranches) Choice(b, b, Vm.Branches is [var only] && only == b);
    }

    /// "Before You Start": what the engine found, with the Mac's wording.
    async void OnSetupCheck(object sender, RoutedEventArgs e)
    {
        while (await Vm.CheckSetupAsync())
        {
            var panel = new StackPanel { Spacing = 12, Width = 460 };
            panel.Children.Add(new TextBlock { Text = "RepoZest works with tools already on your PC. Here's what it found.", TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.75 });
            foreach (var item in Vm.SetupItems)
            {
                var mark = new FontIcon { Glyph = item.Ok ? "\uE73E" : "\uE7BA", Foreground = (Brush)Application.Current.Resources[item.Ok ? "GreenBrush" : "OrangeBrush"], VerticalAlignment = VerticalAlignment.Top };
                Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(mark, item.Ok ? "Ready" : "Needs attention");
                panel.Children.Add(new StackPanel
                {
                    Orientation = Orientation.Horizontal, Spacing = 12,
                    Children =
                    {
                        mark,
                        new StackPanel { Width = 420, Children =
                        {
                            new TextBlock { Text = item.Title, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold },
                            new TextBlock { Text = item.Detail, TextWrapping = TextWrapping.Wrap, Opacity = 0.75, FontSize = 13, IsTextSelectionEnabled = true },
                        } },
                    },
                });
            }
            var dialog = new ContentDialog
            {
                XamlRoot = Content.XamlRoot, Title = "Before You Start", Content = new ScrollViewer { Content = panel },
                PrimaryButtonText = "Check Again", CloseButtonText = "Done", DefaultButton = ContentDialogButton.Close,
            };
            if (await ShowAsync(dialog) != ContentDialogResult.Primary) return;
        }
    }

    // MARK: check the list again

    static readonly (string Text, int Hours)[] RecheckChoices = [("Never", 0), ("Every hour", 1), ("Every 6 hours", 6), ("Every day", 24)];
    readonly DispatcherTimer _recheck = new();
    int _recheckHours;

    readonly Task _started = Task.CompletedTask;

    async Task Start(IReadOnlyList<string> folders)
    {
        await Vm.InitializeAsync();
        if (folders.Count > 0) await Vm.AddAsync(folders);
        await StartGitHub();
    }

    /// A later launch, such as a second "Clean with RepoZest": show this window and add its folders.
    public async void Open(IReadOnlyList<string> folders)
    {
        ShowFromTray();
        if (folders.Count == 0) return;
        await _started;
        for (var i = 0; i < 120 && !Vm.IsIdle; i++) await Task.Delay(500);
        await Vm.AddAsync(folders);
    }

    static string? AppFile(string name) =>
        Environment.GetEnvironmentVariable("APPDATA") is { Length: > 0 } appData ? Path.Combine(appData, "RepoZest", name) : null;

    static string ReadChoice(string name)
    {
        try { return AppFile(name) is { } f && File.Exists(f) ? File.ReadAllText(f).Trim() : ""; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return ""; }
    }

    static void WriteChoice(string name, string value)
    {
        if (AppFile(name) is not { } f) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(f)!);
            File.WriteAllText(f, value);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    static int LoadRecheckHours() => int.TryParse(ReadChoice("recheck-hours"), out var h) && RecheckChoices.Any(c => c.Hours == h) ? h : 0;

    void SetRecheck(int hours)
    {
        _recheckHours = hours;
        _recheck.Stop();
        if (hours == 0) return;
        _recheck.Interval = TimeSpan.FromHours(hours);
        _recheck.Start();
    }

    void SaveRecheck(int hours)
    {
        SetRecheck(hours);
        WriteChoice("recheck-hours", hours.ToString());
    }

    // MARK: notification area

    TrayIcon? _tray;
    bool _quitting, _notify;
    int _needed;

    void SetTray(bool on)
    {
        if (on && _tray is null)
        {
            _tray = new TrayIcon(WindowNative.GetWindowHandle(this), IconPath, ShowFromTray, TrayMenu);
            UpdateTray();
        }
        else if (!on && _tray is not null)
        {
            _tray.Dispose();
            _tray = null;
        }
    }

    DateTime _lastChecked = DateTime.Now;

    IReadOnlyList<(string Text, Action? Run)> TrayMenu()
    {
        var needing = Vm.NeedingNames();
        var items = new List<(string, Action?)>
        {
            (needing.Count == 0 ? "Everything is clean" : needing.Count == 1 ? "1 repository needs cleaning" : $"{needing.Count} repositories need cleaning", null),
        };
        items.AddRange(needing.Take(10).Select(n => ("    " + n, (Action?)ShowFromTray)));
        if (needing.Count > 10) items.Add(($"    and {needing.Count - 10} more", null));
        items.Add(($"Last checked {_lastChecked:t}", null));
        items.Add(("", null));
        items.Add(("Check Now", () => OnCheckAll(this, new RoutedEventArgs())));
        items.Add(("Open RepoZest", ShowFromTray));
        items.Add(("Quit RepoZest", Quit));
        return items;
    }

    void ShowFromTray()
    {
        AppWindow.Show();
        Activate();
    }

    void Quit()
    {
        // Close() skips AppWindow.Closing, so the same refusal is made here.
        if (Vm.IsBusy)
        {
            RefuseQuit();
            return;
        }
        _quitting = true;
        Close();
    }

    void UpdateTray()
    {
        var needed = Vm.NeedingCleaning;
        _tray?.SetTip(needed == 0 ? "RepoZest: everything is clean" : needed == 1 ? "RepoZest: 1 repository needs cleaning" : $"RepoZest: {needed} repositories need cleaning");
        if (needed > _needed && _notify && Vm.IsIdle)
            _tray?.Notify("RepoZest", needed == 1 ? "1 repository needs cleaning." : $"{needed} repositories need cleaning.");
        _needed = needed;
    }

    /// With the icon on, closing the window keeps RepoZest running; Exit and Quit end it.
    void OnClosingWindow(Microsoft.UI.Windowing.AppWindow sender, Microsoft.UI.Windowing.AppWindowClosingEventArgs args)
    {
        if (_tray is not null && !_quitting)
        {
            args.Cancel = true;
            sender.Hide();
        }
        // Quitting mid-run could leave a rewrite half done, so it is refused.
        else if (Vm.IsBusy)
        {
            args.Cancel = true;
            _quitting = false;
            RefuseQuit();
        }
    }

    void RefuseQuit()
    {
        ShowFromTray();
        _ = ShowMessageAsync("RepoZest is busy", "Wait for the current task to finish, or choose Stop After This Repository, then quit.");
    }

    /// Ethernet or Wi-Fi, whichever is up, for the backup estimate.
    static string? NetworkLink()
    {
        var up = System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == System.Net.NetworkInformation.OperationalStatus.Up && n.GetIPProperties().GatewayAddresses.Count > 0)
            .Select(n => n.NetworkInterfaceType).ToList();
        return up.Contains(System.Net.NetworkInformation.NetworkInterfaceType.Ethernet) ? "Ethernet"
            : up.Contains(System.Net.NetworkInformation.NetworkInterfaceType.Wireless80211) ? "Wi-Fi" : null;
    }

    static void OpenTerminal(string folder)
    {
        try
        {
            var terminal = new System.Diagnostics.ProcessStartInfo("wt.exe") { UseShellExecute = true };
            terminal.ArgumentList.Add("-d");
            terminal.ArgumentList.Add(PathText.ForTerminal(folder));
            System.Diagnostics.Process.Start(terminal);
        }
        catch (System.ComponentModel.Win32Exception)
        {
            // No Windows Terminal: PowerShell, started in the folder.
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("powershell.exe") { UseShellExecute = true, WorkingDirectory = folder });
        }
    }

    void OnIncluded(object sender, RoutedEventArgs e) => Vm.SetIncluded(((CheckBox)sender).IsChecked == true);

    async void OnRunResults(object sender, RoutedEventArgs e)
    {
        var list = new ListView { SelectionMode = ListViewSelectionMode.None, MaxHeight = 360, ItemsSource = Vm.RunResults.Select(r => r.Line).ToList() };
        AutomationProperties.SetName(list, "Run results");
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot, Title = "Last Run Results", Content = list,
            PrimaryButtonText = "Export Run Report...", SecondaryButtonText = Vm.RunPushedRewrite ? "Copy Note for Collaborators" : "",
            CloseButtonText = "Done", DefaultButton = ContentDialogButton.Close,
        };
        // Wide enough that "Copy Note for Collaborators" is not cut off.
        list.Width = 560;
        dialog.Resources["ContentDialogMaxWidth"] = 720.0;
        var answer = await ShowAsync(dialog);
        if (answer == ContentDialogResult.Secondary) Copy(Vm.CollaboratorNote);
        if (answer != ContentDialogResult.Primary) return;
        var folder = Win32FolderPicker.Pick(WindowNative.GetWindowHandle(this), "Save the Report In");
        if (folder is null) return;
        try
        {
            File.WriteAllText(Path.Combine(folder, $"RepoZest run report {DateTime.Now:yyyy-MM-dd HHmmss}.txt"), Vm.RunReport());
        }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException)
        {
            await ShowMessageAsync("Couldn't save the report", x.Message);
        }
    }

    async void OnFindAddresses(object sender, RoutedEventArgs e)
    {
        var found = await Vm.FindAddressesAsync();
        if (found is null) return;
        if (found.Count == 0)
        {
            await ShowMessageAsync("Find My Other Addresses", "No other addresses in your repositories look like yours.");
            return;
        }
        // Nothing is ticked for you: claiming an address rewrites its commits as yours.
        var panel = new StackPanel { Spacing = 4 };
        panel.Children.Add(new TextBlock { Text = "Mark the ones that are yours. Their commits become yours too, in every repository.", TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.75 });
        var boxes = found.Select(a => (Row: a, Box: new CheckBox { Content = a.Line })).ToList();
        foreach (var b in boxes) panel.Children.Add(b.Box);
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot, Title = "Find My Other Addresses", Content = new ScrollViewer { Content = panel, MaxHeight = 360 },
            PrimaryButtonText = "Claim", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close,
        };
        if (await ShowAsync(dialog) != ContentDialogResult.Primary) return;
        var picks = boxes.Where(b => b.Box.IsChecked == true).Select(b => b.Row).ToList();
        if (picks.Count > 0) await Vm.ClaimAllAsync(picks);
    }

    async void OnStripLarge(object sender, RoutedEventArgs e)
    {
        var repo = Vm.SelectedRepo;
        if (repo is null) return;
        if (await ConfirmAsync($"Strip large files from {repo.Name}?", "RepoZest backs it up first, then removes every file over 95 MB from its entire history and pushes again. Only the backup can bring those files back.", "Strip and Push"))
            await Vm.StripLargeFilesAsync(repo);
    }

    async void OnSignInHelp(object sender, RoutedEventArgs e) =>
        await Windows.System.Launcher.LaunchUriAsync(new Uri("https://docs.github.com/en/get-started/getting-started-with-git/caching-your-github-credentials-in-git"));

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

    async void OnWorktrees(object sender, RoutedEventArgs e)
    {
        var repo = Vm.SelectedRepo;
        if (repo is null || await Vm.ListWorktreesAsync(repo) is not { } found) return;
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
        if (await ConfirmAsync(title, body, "Move to Recycle Bin")) await Vm.RemoveWorktreesAsync(repo);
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

    /// WinUI throws on a second open dialog, so they take turns.
    readonly SemaphoreSlim _dialogTurn = new(1, 1);
    bool DialogOpen => _dialogTurn.CurrentCount == 0;

    async Task<ContentDialogResult> ShowAsync(ContentDialog dialog)
    {
        await _dialogTurn.WaitAsync();
        try { return await Themed(dialog).ShowAsync(); }
        finally { _dialogTurn.Release(); }
    }

    /// A dialog is a popup, so it takes the window's theme only when told to.
    ContentDialog Themed(ContentDialog dialog)
    {
        dialog.RequestedTheme = Root.ActualTheme;
        // The backdrop is behind every window, dialog, and page (windows-ui.md). The window's own brush is already
        // loaded; a new image is not, and a dialog that opens by itself after a run showed see-through.
        dialog.Background = Root.Background;
        // One image behind the whole dialog: the template's content and button layers stay clear.
        var clear = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        dialog.Resources["ContentDialogTopOverlay"] = clear;
        dialog.Opened += (_, _) =>
        {
            if (Part(dialog, "CommandSpace") is Grid buttons) buttons.Background = clear;
        };
        return dialog;
    }

    static FrameworkElement? Part(DependencyObject root, string name)
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is FrameworkElement element && element.Name == name) return element;
            if (Part(child, name) is { } found) return found;
        }
        return null;
    }

    async void OnScan(object sender, RoutedEventArgs e)
    {
        if (await PickFolderAsync("Find Repositories In") is { } folder) await ScanIn(folder);
    }

    async Task ScanIn(string folder)
    {
        var found = await Vm.ScanAsync(folder);
        if (found is null) return;
        if (found.Count == 0)
        {
            await ShowMessageAsync("No new repositories", "Every repository under that folder is already in your list, or none was found.");
            return;
        }
        var list = new ListView { SelectionMode = ListViewSelectionMode.Multiple, MaxHeight = 360 };
        AutomationProperties.SetName(list, "Repositories found");
        var picked = new List<ListViewItem>();
        foreach (var path in found)
        {
            var c = Vm.ScanCandidates.FirstOrDefault(x => x.Path == path);
            var text = new StackPanel { Spacing = 2, Padding = new Thickness(0, 4, 0, 4) };
            text.Children.Add(new TextBlock { Text = PathText.NameOf(path), FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
            if (c?.Pills is { Length: > 0 } pills) text.Children.Add(new TextBlock { Text = pills, FontSize = 12, Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["SystemFillColorCautionBrush"] });
            text.Children.Add(new TextBlock { Text = path.Replace('/', '\\'), FontSize = 12, Opacity = 0.7, TextTrimming = TextTrimming.CharacterEllipsis });
            if (c is not null) text.Children.Add(new TextBlock { Text = c.Counts, FontSize = 12, Opacity = 0.7 });
            var item = new ListViewItem { Content = text, Tag = path };
            AutomationProperties.SetName(item, $"{PathText.NameOf(path)}. {c?.Pills}. {path}. {c?.Counts}");
            if (c?.OlderThan is { } live) ToolTipService.SetToolTip(item, $"{live} has the same remote and is up to date. Clean that one instead.");
            list.Items.Add(item);
            // An older copy starts unticked.
            if (c?.OlderThan is null) picked.Add(item);
        }
        var all = new Button { Content = "Select None" };
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot,
            Title = found.Count == 1 ? "Found 1 repository" : $"Found {found.Count} repositories",
            Content = new StackPanel { Spacing = 10, Width = 460, Children = { list, all } },
            PrimaryButtonText = "Add",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
        };
        void Label()
        {
            dialog.IsPrimaryButtonEnabled = list.SelectedItems.Count > 0;
            dialog.PrimaryButtonText = $"Add {list.SelectedItems.Count}";
            all.Content = list.SelectedItems.Count == list.Items.Count ? "Select None" : "Select All";
        }
        all.Click += (_, _) =>
        {
            if (list.SelectedItems.Count == list.Items.Count) list.SelectedItems.Clear();
            else foreach (var i in list.Items) if (!list.SelectedItems.Contains(i)) list.SelectedItems.Add(i);
        };
        list.SelectionChanged += (_, _) => Label();
        list.Loaded += (_, _) =>
        {
            foreach (var i in picked) if (!list.SelectedItems.Contains(i)) list.SelectedItems.Add(i);
            Label();
        };
        if (await ShowAsync(dialog) == ContentDialogResult.Primary)
            await Vm.AddAsync(list.SelectedItems.Cast<ListViewItem>().Select(i => (string)i.Tag).ToList());
    }

    void OnExit(object sender, RoutedEventArgs e) => Quit();

    async void OnRemove(object sender, RoutedEventArgs e) => await Vm.RemoveSelectedAsync();

    async void OnRemoveAccelerator(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args)
    {
        args.Handled = true;
        await Vm.RemoveSelectedAsync();
    }

    // MARK: run and stop

    async void OnCheckAll(object sender, RoutedEventArgs e) => await Vm.CheckAllAsync();

    bool _preparingRun;

    async void OnRun(object sender, RoutedEventArgs e)
    {
        // The backup estimate takes a while before the dialog opens, and Ctrl+R can be pressed again meanwhile.
        if (_preparingRun || !Vm.IsIdle) return;
        _preparingRun = true;
        try { await ConfirmRunAsync(); }
        finally { _preparingRun = false; }
    }

    async Task ConfirmRunAsync()
    {
        var targets = Vm.RunTargets();
        var text = Vm.DescribeRun();
        if (text is null)
        {
            await ShowMessageAsync("Nothing to clean", "No repository in your list needs cleaning. Use Check All to look again.");
            return;
        }
        var push = Vm.RunCanPush;
        if (AutoPushItem.IsChecked && Vm.RunNeedsNoQuestion)
        {
            await Vm.RunAsync(true, targets);
            ShowResultsOfSeveral();
            return;
        }
        var title = Vm.RunTitle;
        var warnings = Vm.CloneWarnings();
        if (push && warnings.Length > 0) text += "\n\n" + warnings;
        var backups = await Vm.DescribeBackupsAsync(NetworkLink());
        if (backups.Length > 0) text += "\n\n" + backups;
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot,
            Title = title,
            Content = new TextBlock { Text = text, TextWrapping = TextWrapping.WrapWholeWords, MinWidth = push ? 540 : 0 },
            PrimaryButtonText = push ? "Clean and Push" : "Run",
            SecondaryButtonText = push ? "Clean Without Pushing" : "",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
        };
        // Three equal buttons share the width; a usual dialog cuts off "Clean Without Pushing".
        dialog.Resources["ContentDialogMaxWidth"] = 640.0;
        var answer = await ShowAsync(dialog);
        if (answer == ContentDialogResult.None || !await StillIdleAsync()) return;
        await Vm.RunAsync(push && answer == ContentDialogResult.Primary, targets);
        ShowResultsOfSeveral();
    }

    /// As on the Mac, a run of more than one repository ends on its results.
    void ShowResultsOfSeveral()
    {
        if (Vm.RunResults.Count > 1) OnRunResults(this, new RoutedEventArgs());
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
            await Vm.CleanSelectedAsync(push, repo);
    }

    async void OnPreview(object sender, RoutedEventArgs e) => await Vm.ShowPreviewAsync();

    void OnBack(object sender, RoutedEventArgs e) => Vm.ClosePreview();

    async void OnUndo(object sender, RoutedEventArgs e)
    {
        if (Vm.SelectedRepo is not { } repo || Vm.UndoPoint is not { } point) return;
        if (await ConfirmAsync($"Undo the clean of {repo.Name}?", Vm.DescribeUndo(point), "Undo Clean"))
            await Vm.UndoSelectedAsync(repo);
    }

    async void OnCombine(object sender, RoutedEventArgs e)
    {
        var repo = Vm.SelectedRepo;
        if (repo is null) return;
        if (await ConfirmAsync($"Combine {repo.Name} with the remote?", Vm.DescribeCombine(repo), "Combine"))
            await Vm.CombineSelectedAsync(repo);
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
        var measure = new Button { Content = "Measure Space Used" };
        var used = new TextBlock { TextWrapping = TextWrapping.WrapWholeWords, IsTextSelectionEnabled = true };
        measure.Click += async (_, _) =>
        {
            measure.IsEnabled = false;
            used.Text = "Measuring…";
            used.Text = await Vm.MeasureBackupsAsync() ?? "";
            measure.Content = "Measure Again";
            measure.IsEnabled = true;
        };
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
                measure,
                used,
            },
        };
        var extraAI = new TextBox { Header = "Also Treat as AI (one per line)", AcceptsReturn = true, Height = 90, Text = string.Join("\r", current.ExtraAI ?? []) };
        var published = new ToggleSwitch { Header = "Use RepoZest's list of new AI tools", IsOn = current.UseRemoteAI };
        var listed = string.Join("\n", (current.RemoteAI ?? []).Select(a => a.Trim('<', '>')));
        var autoAll = new ToggleSwitch { Header = "Clean unpushed commits on a schedule", IsOn = current.AutoCleanAll };
        var hidden = new CheckBox { Content = "Include hidden folders when scanning", IsChecked = current.ScanHidden };
        var cleaning = new StackPanel
        {
            Spacing = 10, Padding = new Thickness(0, 8, 0, 0),
            Children =
            {
                autoAll,
                new TextBlock { Text = "When RepoZest rechecks your list (Settings > General), it cleans the commits you haven't pushed yet, here on this PC. Nothing is pushed.", TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7, MaxWidth = 440, FontSize = 12 },
                published,
                new TextBlock { Text = listed.Length == 0 ? "RepoZest checks its GitHub repository once a day for AI tools added since this version. Only exact bot addresses and GitHub [bot] names are used." : "Published List\n" + listed, TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7, MaxWidth = 440, IsTextSelectionEnabled = true },
                extraAI,
                new TextBlock { Text = "Any author or co-author containing this text, case ignored, is treated as an AI tool.", TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7, MaxWidth = 440 },
                hidden,
            },
        };
        var recheck = new ComboBox { Header = "Check the list again", ItemsSource = RecheckChoices.Select(c => c.Text).ToList(), MinWidth = 200 };
        recheck.SelectedIndex = Math.Max(0, Array.FindIndex(RecheckChoices, c => c.Hours == _recheckHours));
        var explorer = new ToggleSwitch { Header = "Show Clean with RepoZest in File Explorer", IsOn = ExplorerMenu.IsOn(), Visibility = ExplorerMenu.Available ? Visibility.Visible : Visibility.Collapsed };
        var inTray = new ToggleSwitch { Header = "Show RepoZest in the notification area", IsOn = _tray is not null };
        var notify = new ToggleSwitch { Header = "Notify me when a run finishes or a repository needs cleaning again", IsOn = _notify };
        var general = new StackPanel { Spacing = 10, Padding = new Thickness(0, 8, 0, 0), Children = { inTray, explorer, recheck, notify, new TextBlock { Text = "Notifications come from the notification area icon.", Opacity = 0.7, FontSize = 12 } } };
        var stored = await Vm.GetProfilesAsync();
        if (stored is null) return;
        var profiles = new ProfilesEditor(stored, () => Win32FolderPicker.Pick(WindowNative.GetWindowHandle(this), "Choose a Folder"),
            Vm.IdentityDetail.Contains('@') ? (Vm.IdentityName, Vm.IdentityDetail) : ("", ""));
        var (gitHubView, closeGitHub) = GitHubTab();
        var tabs = new Pivot { Width = 520, Items = { new PivotItem { Header = "Profiles", Content = profiles.View }, new PivotItem { Header = "Backups", Content = backups }, new PivotItem { Header = "Cleaning", Content = cleaning }, new PivotItem { Header = "GitHub", Content = gitHubView }, new PivotItem { Header = "General", Content = general } } };
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot, Title = "Settings", Content = tabs,
            PrimaryButtonText = "Save", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary,
        };
        // Five tabs need more than a dialog's usual width, and smaller headers than a page's.
        dialog.Resources["ContentDialogMaxWidth"] = 640.0;
        tabs.Resources["PivotHeaderItemFontSize"] = 16.0;
        var chosen = await ShowAsync(dialog);
        // Something started behind the dialog (Check Now in the notification area): keep the edits and ask again.
        while (chosen == ContentDialogResult.Primary && !Vm.IsIdle)
        {
            await ShowMessageAsync("RepoZest is busy", "Another task is running, so your changes aren't saved yet. Choose Save again when it finishes.");
            chosen = await ShowAsync(dialog);
        }
        closeGitHub();
        if (chosen != ContentDialogResult.Primary) return;
        var edited = profiles.Result();
        SaveRecheck(RecheckChoices[Math.Max(0, recheck.SelectedIndex)].Hours);
        _notify = notify.IsOn;
        WriteChoice("notify", _notify ? "1" : "0");
        WriteChoice("tray", inTray.IsOn ? "1" : "0");
        SetTray(inTray.IsOn);
        if (explorer.IsOn != ExplorerMenu.IsOn() && Environment.ProcessPath is { } exe)
        {
            try { ExplorerMenu.Set(explorer.IsOn, exe); }
            catch (Exception x) when (x is UnauthorizedAccessException or System.Security.SecurityException) { await ShowMessageAsync("Couldn't change File Explorer's menu", x.Message); }
        }
        var saved = await Vm.SaveSettingsAsync(new BackupSettings(folder.Text.Length == 0 ? null : folder.Text, (string)mode.SelectedItem, enabled.IsOn, (int)(double.IsNaN(keep.Value) ? 0 : keep.Value)));
        var patterns = extraAI.Text.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (saved && (!patterns.SequenceEqual(current.ExtraAI ?? []) || (hidden.IsChecked == true) != current.ScanHidden || published.IsOn != current.UseRemoteAI))
            saved = await Vm.SaveCleaningAsync(patterns, hidden.IsChecked == true, published.IsOn);
        if (saved && autoAll.IsOn != current.AutoCleanAll) await Vm.SetAutoCleanAllAsync(autoAll.IsOn);
        if (saved && edited is { } list) await Vm.SaveProfilesAsync(list.Profiles, list.DefaultId);
    }

    async void OnClaim(object sender, RoutedEventArgs e)
    {
        var email = (string)((FrameworkElement)sender).Tag;
        var repo = Vm.SelectedRepo;
        if (await ConfirmAsync($"Is {email} you?", "Commits from this address become yours, in every repository this profile covers.", "This Is Me"))
            await Vm.ClaimAsync(email, repo);
    }

    void AddShortcut(Windows.System.VirtualKey key, Windows.System.VirtualKeyModifiers modifiers, Action run)
    {
        var accelerator = new Microsoft.UI.Xaml.Input.KeyboardAccelerator { Key = key, Modifiers = modifiers };
        accelerator.Invoked += (_, args) => { args.Handled = true; run(); };
        var root = (UIElement)Content;
        root.KeyboardAccelerators.Add(accelerator);
        root.KeyboardAcceleratorPlacementMode = Microsoft.UI.Xaml.Input.KeyboardAcceleratorPlacementMode.Hidden;
    }

    HelpWindow? _help;

    void OnHelp(object sender, RoutedEventArgs e) => ShowHelp();

    void ShowHelp()
    {
        if (_help is null)
        {
            _help = new HelpWindow(((FrameworkElement)Content).ActualTheme);
            _help.AppWindow.SetIcon(IconPath);
            _help.Closed += (_, _) => _help = null;
            Closed += (_, _) => _help?.Close();
        }
        _help.Activate();
    }

    static string IconPath => Path.Combine(AppContext.BaseDirectory, "Assets", "RepoZest.ico");

    /// Help opens by itself once, on the first launch.
    void ShowHelpOnFirstLaunch()
    {
        var folder = Environment.GetEnvironmentVariable("APPDATA") is { Length: > 0 } appData ? Path.Combine(appData, "RepoZest") : null;
        if (folder is null) return;
        var mark = Path.Combine(folder, "help-shown");
        try
        {
            if (File.Exists(mark)) return;
            Directory.CreateDirectory(folder);
            File.WriteAllText(mark, "");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return; }
        ShowHelp();
    }

    async void OnAbout(object sender, RoutedEventArgs e)
    {
        static Image Brand(string name, double height) => new()
        {
            Source = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage(new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "Brand", name + ".png"))),
            Height = height, Stretch = Stretch.Uniform,
        };
        static TextBlock Line(string text, double size = 14, double opacity = 0.75) => new()
        {
            Text = text, FontSize = size, Opacity = opacity, TextWrapping = TextWrapping.WrapWholeWords,
            TextAlignment = TextAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, IsTextSelectionEnabled = true,
        };
        var dark = ((FrameworkElement)Content).ActualTheme == ElementTheme.Dark;
        var wordmark = Brand(dark ? "leftwardlabs" : "leftwardlabs-light", 18);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(wordmark, "Leftward Labs");
        var name = Line("RepoZest", 28, 1);
        name.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
        var version = typeof(MainWindow).Assembly.GetName().Version?.ToString(3) ?? "dev";
        var panel = new StackPanel
        {
            Spacing = 12, Width = 324,
            Children =
            {
                Brand("repozest-glyph", 96),
                name,
                Line($"Version {version} (engine {(Vm.EngineVersion.Length == 0 ? "unknown" : Vm.EngineVersion)})"),
                Line("Your commits, credited to you. AI co-author lines removed, everyone else's credit kept."),
                new Border { Height = 1, Background = (Brush)Application.Current.Resources["CardStrokeBrush"], Margin = new Thickness(0, 4, 0, 4) },
                Brand("ll-mark", 64),
                wordmark,
                Line("Free and open source (MIT). \u00a9 2026 Leftward Labs LLC", 12),
                new HyperlinkButton { Content = "leftwardlabs.com", NavigateUri = new Uri("https://leftwardlabs.com"), TabIndex = 1, HorizontalAlignment = HorizontalAlignment.Center, FontSize = 12 },
            },
        };
        // A dialog puts a lone button in its right half, so About centers its own. Escape still closes it.
        var dialog = new ContentDialog { XamlRoot = Content.XamlRoot, Content = panel };
        var close = new Button { Content = "Close", TabIndex = 0, MinWidth = 140, HorizontalAlignment = HorizontalAlignment.Center, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
        close.Click += (_, _) => dialog.Hide();
        // Close takes the focus, so Enter does not open the link above it.
        dialog.Opened += (_, _) => close.Focus(FocusState.Programmatic);
        panel.Children.Add(close);
        await ShowAsync(dialog);
    }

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
        return await ShowAsync(dialog) == ContentDialogResult.Primary && await StillIdleAsync();
    }

    /// A job can start while a dialog is open (Check Now in the notification area); say so, not drop what was approved.
    async Task<bool> StillIdleAsync()
    {
        if (Vm.IsIdle) return true;
        await ShowMessageAsync("RepoZest is busy", "Another task is running. Try again when it finishes.");
        return false;
    }

    async Task ShowMessageAsync(string title, string body)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot,
            Title = title,
            Content = new TextBlock { Text = body, TextWrapping = TextWrapping.WrapWholeWords },
            CloseButtonText = "OK",
            SecondaryButtonText = "Copy Message",
            DefaultButton = ContentDialogButton.Close,
        };
        if (await ShowAsync(dialog) == ContentDialogResult.Secondary) CopyText($"{title}\n{body}");
    }
}
