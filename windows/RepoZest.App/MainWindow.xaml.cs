using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using RepoZest.Engine;
using RepoZest.Engine.ViewModels;
using Windows.Storage.Pickers;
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
        Closed += (_, _) => _ = Vm.DisposeAsync().AsTask();
        _ = Vm.InitializeAsync();
    }

    // MARK: file and list

    async void OnAdd(object sender, RoutedEventArgs e)
    {
        var folder = await PickFolderAsync();
        if (folder is not null) await Vm.AddAsync([folder]);
    }

    async void OnChooseBackupFolder(object sender, RoutedEventArgs e)
    {
        var folder = await PickFolderAsync();
        if (folder is not null) await Vm.SetBackupFolderAsync(folder);
    }

    async void OnScan(object sender, RoutedEventArgs e)
    {
        var folder = await PickFolderAsync();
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

    async void OnAbout(object sender, RoutedEventArgs e) =>
        await ShowMessageAsync("About RepoZest",
            $"RepoZest for Windows. Free and open source (MIT), from Leftward Labs.\nEngine version: {(Vm.EngineVersion.Length == 0 ? "unknown" : Vm.EngineVersion)}");

    void OnErrorClosed(InfoBar sender, InfoBarClosedEventArgs args) => Vm.DismissError();

    // MARK: dialogs and pickers

    async Task<string?> PickFolderAsync()
    {
        var picker = new FolderPicker();
        picker.FileTypeFilter.Add("*");
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        var folder = await picker.PickSingleFolderAsync();
        return folder?.Path;
    }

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
