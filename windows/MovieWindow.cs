using System.Diagnostics;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml.Input;
using Windows.System;
using Windows.Storage.Pickers;
using Windows.UI;
using WinRT.Interop;
using Forms = System.Windows.Forms;

namespace MovieStream;

internal sealed partial class MovieWindow : Window
{
    private readonly LibraryHost host = new();
    private readonly Grid frame = new() { Background = Ink(Surface) };
    private readonly Grid page = new();
    private readonly StackPanel commands = Stack(true, 8);
    private readonly TextBlock location = Line("", 13, Muted);
    private readonly TextBlock problemText = Text("", 14, 0xFFE2BF);
    private readonly Border problem = new() { Visibility = Visibility.Collapsed, Background = Ink(0x392A20),
        Padding = new Thickness(28, 8, 24, 8) };
    private readonly Preferences prefs = Preferences.Read();
    private Library? library;
    private Movie[] movies = [];
    private int generation;
    private bool busy, hidden, quitting, inSettings;
    private Action? back;
    private Forms.NotifyIcon? tray;
    private Action? refresh;
    private readonly DispatcherTimer pulse = new() { Interval = TimeSpan.FromSeconds(2) };

    public MovieWindow()
    {
        Title = "MovieStream";
        if (Microsoft.UI.Composition.SystemBackdrops.MicaController.IsSupported())
        {
            SystemBackdrop = new MicaBackdrop();
            frame.Background = null;
        }
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "MovieStream.ico"));
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1160, 840));
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = 850;
            presenter.PreferredMinimumHeight = 600;
        }
        ExtendsContentIntoTitleBar = true;
        AppWindow.TitleBar.ButtonBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonInactiveBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonForegroundColor = Colors.White;
        var title = Stack(true, 12);
        title.VerticalAlignment = VerticalAlignment.Center;
        var mark = new Image
        {
            Width = 21, Height = 21,
            Source = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage(new Uri(Path.Combine(AppContext.BaseDirectory, "mark.png")))
        };
        title.Children.Add(mark);
        title.Children.Add(Text("MovieStream", 13, bold: true));
        title.Children.Add(location);
        var drag = new Grid { Background = new SolidColorBrush(Colors.Transparent) };
        drag.Children.Add(title);
        commands.VerticalAlignment = VerticalAlignment.Center;
        var header = Row(drag, commands);
        header.Height = 48;
        page.Background = (Brush)Application.Current.Resources["LayerFillColorDefaultBrush"];
        page.BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"];
        page.BorderThickness = new Thickness(1, 1, 1, 0);
        page.CornerRadius = new CornerRadius(8, 8, 0, 0);
        page.Margin = new Thickness(8, 0, 8, 0);
        void Insets() => header.Padding = new Thickness(18, 0,
            Math.Max(150, AppWindow.TitleBar.RightInset / (frame.XamlRoot?.RasterizationScale ?? 1) + 18), 0);
        Insets();
        frame.SizeChanged += (_, _) => Insets();
        frame.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        frame.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        frame.RowDefinitions.Add(new RowDefinition());
        problem.Child = Row(problemText, Tool("\uE711", "Dismiss message", () => problem.Visibility = Visibility.Collapsed));
        Grid.SetRow(problem, 1);
        Grid.SetRow(page, 2);
        frame.Children.Add(header);
        frame.Children.Add(problem);
        frame.Children.Add(page);
        Content = frame;
        SetTitleBar(drag);
        Shortcut(VirtualKey.Escape, false, () => back?.Invoke());
        Shortcut(VirtualKey.F, true, Find);
        Shortcut(VirtualKey.O, true, () => _ = Run(Pick));
        Shortcut(VirtualKey.F5, false, () => _ = Run(Reload));
        Shortcut(VirtualKey.Q, true, () => _ = Run(Quit));
        AppWindow.Closing += (sender, e) =>
        {
            if (quitting) return;
            e.Cancel = true;
            if (host.Running && tray != null) HideToTray();
            else DispatcherQueue.TryEnqueue(() => _ = Run(Quit));
        };
        Closed += (_, _) => { pulse.Stop(); updateTimer.Stop(); StopDiscovery(); tray?.Dispose(); host.Dispose(); };
        transportTimer.Tick += (_, _) => updateTransport?.Invoke();
        pulse.Tick += (_, _) =>
        {
            if (host.Folder != null && !host.Running)
            {
                if (hidden) Restore();
                StopPlayback(false);
                Disconnect();
                Warn("Sharing stopped unexpectedly. Check the server log in Settings.");
            }
            else if (!hidden && !busy) refresh?.Invoke();
        };
        pulse.Start();
        Welcome();
        frame.Loaded += Start;
    }

    private void Start(object sender, RoutedEventArgs args)
    {
        frame.Loaded -= Start;
        ScheduleUpdates();
        if (prefs.ResumeSharing && prefs.Folder != null) _ = Run(() => Share(prefs.Folder));
        else if (prefs.LastServer != null) _ = Run(() => Connect(prefs.LastServer));
    }

    private void Shortcut(VirtualKey key, bool control, Action action)
    {
        var command = new KeyboardAccelerator { Key = key, Modifiers = control ? VirtualKeyModifiers.Control : VirtualKeyModifiers.None };
        command.Invoked += (_, e) =>
        {
            if (busy || ContentDialogOpen) return;
            e.Handled = true;
            action();
        };
        frame.KeyboardAccelerators.Add(command);
    }

    private bool ContentDialogOpen => frame.XamlRoot != null &&
        VisualTreeHelper.GetOpenPopupsForXamlRoot(frame.XamlRoot).Any(p => p.Child is ContentDialog);

    private async Task Run(Func<Task> action)
    {
        try { await action(); }
        catch (Exception ex) { if (!quitting) Warn(ex.Message); }
    }

    private void Warn(string message)
    {
        host.Append(message);
        problemText.Text = message;
        problem.Visibility = Visibility.Visible;
    }

    private void Show(UIElement view, Action? previous = null, bool settings = false)
    {
        StopDiscovery();
        generation++;
        CancelAutoplay();
        back = previous;
        refresh = null;
        inSettings = settings;
        problem.Visibility = Visibility.Collapsed;
        page.Children.Clear();
        page.Children.Add(view);
        if (new Windows.UI.ViewManagement.UISettings().AnimationsEnabled)
        {
            var visual = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(view);
            var fade = visual.Compositor.CreateScalarKeyFrameAnimation();
            fade.InsertKeyFrame(0, .35f);
            fade.InsertKeyFrame(1, 1);
            fade.Duration = TimeSpan.FromMilliseconds(165);
            visual.StartAnimation("Opacity", fade);
        }
        Header();
    }

    private void Header()
    {
        commands.Children.Clear();
        location.Text = host.Running ? "  —  " + Path.GetFileName(host.Folder) : library?.Base.Authority ?? "";
        location.MaxWidth = 215;
        if (host.Running)
        {
            var sharing = Stack(true, 7);
            sharing.VerticalAlignment = VerticalAlignment.Center;
            var live = Icon("\uEC05", 14);
            live.Foreground = (Brush)Application.Current.Resources["SystemFillColorSuccessBrush"];
            sharing.Children.Add(live);
            sharing.Children.Add(Text("Sharing", 12));
            commands.Children.Add(sharing);
        }
        if (playing == null && !busy)
        {
            if (pending != null) commands.Children.Add(ActionButton("Restart to update", Restart));
            if (library != null) commands.Children.Add(Tool("\uE774", "Open in browser", Browser));
            if (inSettings) commands.Children.Add(Tool("\uE711", "Close settings", Home));
            else commands.Children.Add(Tool("\uE713", "Settings", Settings));
        }
    }

    private void Home()
    {
        if (library == null) Welcome();
        else Catalog();
    }

    private static void Shell(string path) => Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });

    private void Browser()
    {
        if (library != null) Shell(library.Base.AbsoluteUri);
    }

    private void SavePreferences()
    {
        try { prefs.Write(); }
        catch (Exception ex) { Warn(ex.Message); }
    }

    private async Task Open(Library api)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        var list = await api.List(timeout.Token);
        if (quitting) return;
        library = api;
        movies = list;
        search = "";
        filter = "All";
        feature = 0;
        scrollOffset = 0;
        limit = PageSize;
        Catalog();
    }

    private async Task Connect(string address)
    {
        if (busy || library != null) return;
        busy = true;
        try
        {
            var api = new Library(address);
            await Open(api);
            prefs.LastServer = api.Base.AbsoluteUri;
            prefs.Address = api.Base.AbsoluteUri;
            prefs.ResumeSharing = false;
            SavePreferences();
        }
        finally { busy = false; if (!quitting) Header(); }
    }

    private async Task Pick()
    {
        if (busy || playing != null) return;
        var picker = new FolderPicker();
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        picker.FileTypeFilter.Add("*");
        var folder = await picker.PickSingleFolderAsync();
        if (folder != null) await Share(folder.Path);
    }

    private async Task Share(string folder)
    {
        if (busy || playing != null) return;
        busy = true;
        try
        {
            StopDiscovery();
            tray?.Dispose();
            tray = null;
            host.Dispose();
            library = null;
            var scanning = Stack();
            scanning.VerticalAlignment = VerticalAlignment.Center;
            scanning.HorizontalAlignment = HorizontalAlignment.Center;
            scanning.Children.Add(Eyebrow("MOVIESTREAM"));
            scanning.Children.Add(Text("Opening library…", 20));
            Show(scanning);
            await Open(await host.Start(folder));
            prefs.Folder = folder;
            if (quitting) return;
            EnableTray();
            prefs.LastServer = null;
            SavePreferences();
        }
        catch
        {
            Disconnect();
            throw;
        }
        finally { busy = false; if (!quitting) Header(); }
    }

    private void Disconnect()
    {
        host.Dispose();
        library = null;
        prefs.ResumeSharing = false;
        prefs.LastServer = null;
        movies = [];
        tray?.Dispose();
        tray = null;
        Welcome();
        SavePreferences();
    }

    private void Restore()
    {
        hidden = false;
        AppWindow.Show();
        Activate();
    }

    private void HideToTray()
    {
        hidden = true;
        CancelAutoplay();
        if (playing != null) _ = Run(() => Finish(player!, false));
        AppWindow.Hide();
        tray?.ShowBalloonTip(2500, "MovieStream is sharing", "Open MovieStream from the system tray to manage sharing.", Forms.ToolTipIcon.Info);
    }

    private void EnableTray()
    {
        if (tray != null) return;
        try
        {
            Forms.WindowsFormsSynchronizationContext.AutoInstall = false;
            var menu = new Forms.ContextMenuStrip();
            void Item(string text, Action action) =>
                menu.Items.Add(text, null, (_, _) => DispatcherQueue.TryEnqueue(() => { if (!quitting && !busy) action(); }));
            Item("Show MovieStream", Restore);
            Item("Settings", () => { Restore(); if (playing == null) Settings(); });
            Item("Open in browser", Browser);
            Item("Stop sharing", () => { Restore(); _ = Run(StopSharing); });
            menu.Items.Add(new Forms.ToolStripSeparator());
            Item("Quit MovieStream", () => _ = Run(Quit));
            tray = new Forms.NotifyIcon
            {
                Text = "MovieStream", ContextMenuStrip = menu,
                Icon = System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!), Visible = true
            };
            tray.DoubleClick += (_, _) => DispatcherQueue.TryEnqueue(Restore);
        }
        catch (Exception e) { tray?.Dispose(); tray = null; Warn("System tray unavailable. " + e.Message); }
    }

    private async Task StopSharing()
    {
        if (playing != null) await Finish(player!, false);
        Disconnect();
    }

    private async Task Quit()
    {
        if (quitting) return;
        quitting = true;
        try
        {
            StopPlayback(false);
            await history;
            if (pending != null) updater?.WaitExitThenApplyUpdates(pending, restart: false);
        }
        finally { Close(); }
    }
}
