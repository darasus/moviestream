using Velopack;
using Windows.ApplicationModel.DataTransfer;

namespace MovieStream;

internal sealed partial class MovieWindow
{
    private readonly DispatcherTimer updateTimer = new();
    private UpdateManager? updater;
    private VelopackAsset? pending;
    private bool checking;
    private string updateMessage = "Checks for new releases every six hours.";
    private TextBlock? updateLabel;

    private static string Bytes(long bytes) => bytes >= 1L << 30 ? $"{bytes / (double)(1L << 30):0.##} GB" :
        bytes >= 1L << 20 ? $"{bytes / (double)(1L << 20):0.#} MB" : $"{bytes / 1024} KB";

    private static Border Section(UIElement child) => new()
    {
        Background = ThemeBrush("CardBackgroundFillColorDefaultBrush", Card),
        BorderBrush = ThemeBrush("CardStrokeColorDefaultBrush", 0x424242),
        BorderThickness = new Thickness(1), Padding = new Thickness(18), CornerRadius = new CornerRadius(8), Child = child
    };

    private static void Copy(string value)
    {
        var data = new DataPackage();
        data.SetText(value);
        Clipboard.SetContent(data);
        Clipboard.Flush();
    }

    private void Settings()
    {
        if (playing != null) return;
        var panel = Panel(990);
        panel.Children.Add(Text("Settings", 32, bold: true));
        StackPanel Group(string title)
        {
            var group = Stack();
            group.Children.Add(Text(title, 18, bold: true));
            panel.Children.Add(Section(group));
            return group;
        }

        var share = Group("Sharing");
        var address = host.Running ? host.Addresses : library?.Base.AbsoluteUri;
        share.Children.Add(Text(address is { Length: > 0 } ? address : "No network address available.", 15, Muted));
        var buttons = Stack(true);
        if (library != null)
        {
            buttons.Children.Add(ActionButton(host.Running ? "Stop sharing" : "Disconnect", StopSharing));
            buttons.Children.Add(Button("Open in browser", Browser, "\uE774"));
            if (!string.IsNullOrEmpty(address)) buttons.Children.Add(Button("Copy address", () => Copy(address), "\uE8C8"));
        }
        else if (prefs.Folder is string saved) buttons.Children.Add(ActionButton("Start sharing", () => Share(saved), "\uE768"));
        share.Children.Add(buttons);
        if (host.Running && tray != null)
            share.Children.Add(Text("Closing the window keeps sharing active. Use the system tray to reopen or quit.", 13, Muted));
        share.Children.Add(Text("Anyone on this network can watch without a password. Only share on trusted networks.", 13, Muted));
        if (host.Running)
        {
            var resume = new ToggleSwitch { Header = "Resume sharing when MovieStream opens", IsOn = prefs.ResumeSharing };
            resume.Toggled += (_, _) => { prefs.ResumeSharing = resume.IsOn; SavePreferences(); };
            share.Children.Add(resume);
        }
        if (host.Running && library != null && library.Base.IsLoopback)
        {
            var license = Group("Library license");
            var manage = new Uri(library.Base, "/license");
            license.Children.Add(Text("14-day trial · US$9.99 once for up to five devices, including this PC.", 13, Muted));
            license.Children.Add(Button("Manage license", () => Shell(manage.AbsoluteUri)));
        }
        var folder = Group("Movies folder");
        folder.Children.Add(Text(prefs.Folder ?? "No folder selected", 14, Muted));
        var choices = Stack(true);
        choices.Children.Add(ActionButton("Choose folder", Pick, "\uE8B7"));
        if (prefs.Folder is string path) choices.Children.Add(Button("Open in Explorer", () => Shell(path)));
        folder.Children.Add(choices);

        var copies = Group("Converted copies");
        var usage = Text("Checking storage…", 14, Muted);
        copies.Children.Add(usage);
        Func<Task>? refreshStorage = null;
        if (host.Running && library is { } api)
        {
            var automatic = new ToggleSwitch { Header = "Prepare automatically", IsEnabled = false };
            var changing = false;
            async Task Storage(string? action = null)
            {
                if (changing || api != library || !host.Running) return;
                changing = true;
                try
                {
                    var current = await api.Storage(action);
                    automatic.IsOn = current.Automatic;
                    automatic.IsEnabled = true;
                    usage.Text = $"{Bytes(current.Bytes)} in {current.Copies} converted copies across all folders";
                }
                catch (Exception e)
                {
                    usage.Text = e.Message;
                    automatic.IsEnabled = false;
                }
                finally { changing = false; }
            }
            automatic.Toggled += async (_, _) =>
            {
                if (!changing) await Storage(automatic.IsOn ? "automatic" : "on-demand");
            };
            var clear = ActionButton("Clear unused copies", async () =>
            {
                var confirm = Dialog("Clear unused copies?",
                    "Removes idle conversions across all folders and switches this folder to on-demand preparation. Originals, active streams and history are kept.", "Clear copies");
                if (await confirm.ShowAsync() == ContentDialogResult.Primary) await Storage("clear");
            }, "\uE74D");
            copies.Children.Add(Row(automatic, clear));
            copies.Children.Add(Text("Turn off automatic preparation to convert videos only when requested.", 13, Muted));
            refreshStorage = () => Storage();
        }
        else usage.Text = "Share a folder on this PC to manage converted copies.";

        var updates = Group("Updates");
        var version = typeof(Program).Assembly.GetName().Version!.ToString(3);
        updates.Children.Add(Text("MovieStream " + version));
        updates.Children.Add(updateLabel = Text(updateMessage, 14, Muted));
        var toggle = new ToggleSwitch { Header = "Check automatically", IsOn = prefs.AutoUpdate };
        toggle.Toggled += (_, _) =>
        {
            prefs.AutoUpdate = toggle.IsOn;
            SavePreferences();
            ScheduleUpdates();
        };
        var check = pending != null ? ActionButton("Restart to update", Restart) :
            ActionButton("Check for updates", CheckUpdates, "\uE72C");
        updates.Children.Add(Row(toggle, check));
        var diagnostics = Group("Server log");
        var log = Text(host.Log.Length == 0 ? "No server activity yet." : host.Log, 13, Muted);
        log.FontFamily = new FontFamily("Consolas");
        log.IsTextSelectionEnabled = true;
        var logView = Scroll(log);
        logView.MaxHeight = 170;
        diagnostics.Children.Add(logView);
        diagnostics.Children.Add(Button("Copy log", () => Copy(host.Log), "\uE8C8"));
        panel.Children.Add(ActionButton("Quit MovieStream", Quit));
        Show(Scroll(panel), Home, true);
        int ticks = 0;
        if (refreshStorage != null) _ = refreshStorage();
        refresh = () =>
        {
            if (host.Log.Length > 0) log.Text = host.Log;
            if (++ticks % 5 == 0 && refreshStorage != null) _ = refreshStorage();
        };
    }

    private void ScheduleUpdates()
    {
        updateTimer.Stop();
        updateTimer.Tick -= AutoCheck;
        if (!prefs.AutoUpdate) return;
        updateTimer.Interval = TimeSpan.FromSeconds(10);
        updateTimer.Tick += AutoCheck;
        updateTimer.Start();
    }

    private async void AutoCheck(object? sender, object args)
    {
        updateTimer.Interval = TimeSpan.FromHours(6);
        await Run(CheckUpdates);
    }

    private void UpdateStatus(string message)
    {
        updateMessage = message;
        if (updateLabel != null) updateLabel.Text = message;
    }

    private async Task CheckUpdates()
    {
        if (checking || pending != null || quitting) return;
        checking = true;
        try
        {
            updater ??= new UpdateManager("https://github.com/darasus/moviestream/releases/latest/download/");
            if (!updater.IsInstalled) { UpdateStatus("Updates are available in installed builds."); return; }
            pending = updater.UpdatePendingRestart;
            if (pending == null)
            {
                UpdateStatus("Checking for updates…");
                var release = await updater.CheckForUpdatesAsync();
                if (release == null) { UpdateStatus("You’re up to date."); return; }
                UpdateStatus("Downloading MovieStream " + release.TargetFullRelease.Version + "…");
                await updater.DownloadUpdatesAsync(release);
                pending = release.TargetFullRelease;
            }
            UpdateStatus($"MovieStream {pending.Version} will install on quit.");
            Header();
            if (inSettings) Settings();
        }
        catch (Exception e) { UpdateStatus("Update unavailable. " + e.Message); }
        finally { checking = false; }
    }

    private async Task Restart()
    {
        if (pending == null || updater == null || playing != null) return;
        if (host.Running && await Dialog("Restart MovieStream?", "Sharing will briefly stop during installation.",
            "Restart").ShowAsync() != ContentDialogResult.Primary) return;
        await history;
        updater.WaitExitThenApplyUpdates(pending, restart: true);
        pending = null;
        await Quit();
    }
}
