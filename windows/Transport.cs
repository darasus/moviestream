using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Input;
using Windows.System;
using Windows.Media.Core;
using Windows.Media.Playback;

namespace MovieStream;

internal sealed partial class MovieWindow
{
    private readonly DispatcherTimer transportTimer = new() { Interval = TimeSpan.FromMilliseconds(500) };
    private Action? updateTransport;
    private bool fullscreen;

    private void Fullscreen()
    {
        if (compact) ToggleMini();
        AppWindow.SetPresenter(fullscreen ? AppWindowPresenterKind.Default : AppWindowPresenterKind.FullScreen);
        fullscreen = !fullscreen;
        frame.Children[0].Visibility = fullscreen ? Visibility.Collapsed : Visibility.Visible;
    }

    private FrameworkElement Transport(Grid layout, MediaPlayer media, MediaPlaybackItem item, MediaPlayerElement video, Grid toolbar)
    {
        var session = media.PlaybackSession;
        var bar = Stack(true, 8);
        void TogglePlayback()
        {
            if (session.PlaybackState == MediaPlaybackState.Playing) media.Pause();
            else media.Play();
        }
        var play = Tool("\uE768", "Play or pause (K)", TogglePlayback);
        var elapsed = Line("", 13, Muted);
        void Seek(int delta)
        {
            var seconds = Math.Clamp(session.Position.TotalSeconds + delta, 0, session.NaturalDuration.TotalSeconds);
            if (session.CanSeek) session.Position = TimeSpan.FromSeconds(seconds);
        }
        void Key(VirtualKey key, Action invoke)
        {
            var shortcut = new KeyboardAccelerator { Key = key };
            shortcut.Invoked += (sender, e) =>
            {
                if (player != media) return;
                e.Handled = true;
                _ = Run(() => { invoke(); return Task.CompletedTask; });
            };
            layout.KeyboardAccelerators.Add(shortcut);
        }
        Key(VirtualKey.J, () => Seek(-10));
        Key(VirtualKey.K, TogglePlayback);
        Key(VirtualKey.L, () => Seek(10));
        Key(VirtualKey.F, Fullscreen);
        Key(VirtualKey.M, () => media.IsMuted = !media.IsMuted);
        var rewind = Tool("\uE892", "Back 10 seconds (J)", () => Seek(-10));
        var forward = Tool("\uE893", "Forward 10 seconds (L)", () => Seek(10));
        var sound = Tool("\uE767", "Mute or unmute (M)", () => media.IsMuted = !media.IsMuted);
        var volume = new Slider { Width = 90, Minimum = 0, Maximum = 100, Value = media.Volume * 100 };
        AutomationProperties.SetName(volume, "Volume");
        volume.ValueChanged += (_, e) => { if (media == player) media.Volume = e.NewValue / 100; };
        var tracks = Tool("\uE7F0", "Audio and subtitles", () => ShowTracks(item, bar));
        var full = Tool("\uE740", "Toggle full screen (F)", Fullscreen);
        var extras = Stack(true, 8);
        extras.Children.Add(sound);
        extras.Children.Add(volume);
        extras.Children.Add(tracks);
        extras.Children.Add(full);
        bar.Children.Add(rewind);
        bar.Children.Add(play);
        bar.Children.Add(forward);
        bar.Children.Add(elapsed);
        var time = new Slider { Minimum = 0, Maximum = 1, StepFrequency = 1 };
        AutomationProperties.SetName(time, "Playback position");
        bool syncing = false, scrubbing = false;
        time.AddHandler(UIElement.PointerPressedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => scrubbing = true), true);
        time.AddHandler(UIElement.PointerCaptureLostEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => scrubbing = false), true);
        time.ValueChanged += (_, e) =>
        {
            if (!syncing && player == media && session.CanSeek) session.Position = TimeSpan.FromSeconds(e.NewValue);
        };
        var panel = Stack(false, 2);
        panel.Background = Ink(Surface);
        var overlay = new SolidColorBrush(Windows.UI.Color.FromArgb(190, 16, 21, 30));
        long lastAction = Environment.TickCount64;
        void Reveal()
        {
            lastAction = Environment.TickCount64;
            panel.Visibility = toolbar.Visibility = Visibility.Visible;
        }
        layout.PointerMoved += (_, _) => Reveal();
        layout.PointerPressed += (_, _) => Reveal();
        layout.PreviewKeyDown += (_, _) => Reveal();
        bool immersive = false;
        void UpdateControls()
        {
            if (immersive != (fullscreen || compact))
            {
                immersive = !immersive;
                Grid.SetRow(video, immersive ? 0 : 1);
                Grid.SetRowSpan(video, immersive ? 3 : 1);
                toolbar.Background = panel.Background = immersive ? overlay : Ink(Surface);
                Reveal();
            }
            if (!immersive) return;
            if (scrubbing || session.PlaybackState != MediaPlaybackState.Playing) Reveal();
            else if (Environment.TickCount64 - lastAction > 2500)
                panel.Visibility = toolbar.Visibility = Visibility.Collapsed;
        }
        panel.Padding = new Thickness(18, 0, 18, 12);
        panel.Children.Add(time);
        panel.Children.Add(Row(bar, extras));
        panel.SizeChanged += (_, e) =>
        {
            bool small = e.NewSize.Width < 580;
            elapsed.Visibility = volume.Visibility = small ? Visibility.Collapsed : Visibility.Visible;
            sound.Visibility = full.Visibility = e.NewSize.Width < 340 ? Visibility.Collapsed : Visibility.Visible;
        };
        static string Stamp(TimeSpan t) => $"{(int)t.TotalHours:D2}:{t.Minutes:D2}:{t.Seconds:D2}";
        updateTransport = () =>
        {
            if (player != media) return;
            UpdateControls();
            syncing = true;
            if (!scrubbing)
            {
                time.Maximum = Math.Max(1, session.NaturalDuration.TotalSeconds);
                time.Value = session.Position.TotalSeconds;
            }
            syncing = false;
            elapsed.Text = Stamp(session.Position) + " / " + Stamp(session.NaturalDuration);
            ((FontIcon)play.Content).Glyph = session.PlaybackState == MediaPlaybackState.Playing ? "\uE769" : "\uE768";
            ((FontIcon)sound.Content).Glyph = media.IsMuted ? "\uE74F" : "\uE767";
            ((FontIcon)full.Content).Glyph = fullscreen ? "\uE73F" : "\uE740";
        };
        transportTimer.Start();
        return panel;
    }

    private static void ShowTracks(MediaPlaybackItem item, FrameworkElement target)
    {
        var menu = new MenuFlyout();
        void Add(string name, bool check, Action select)
        {
            var option = new ToggleMenuFlyoutItem { Text = name, IsChecked = check };
            option.Click += (_, _) => select();
            menu.Items.Add(option);
        }
        for (int i = 0; i < item.AudioTracks.Count; i++)
        {
            int index = i;
            var track = item.AudioTracks[i];
            Add(Movie.Join("Audio " + (i + 1), track.Label, track.Language), item.AudioTracks.SelectedIndex == i,
                () => item.AudioTracks.SelectedIndex = index);
        }
        if (menu.Items.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
        var captions = item.TimedMetadataTracks;
        var ids = Enumerable.Range(0, captions.Count)
            .Where(i => captions[i].TimedMetadataKind is TimedMetadataKind.Subtitle or TimedMetadataKind.Caption).ToArray();
        void Select(int selected)
        {
            foreach (int i in ids) captions.SetPresentationMode((uint)i, i == selected
                ? TimedMetadataTrackPresentationMode.PlatformPresented : TimedMetadataTrackPresentationMode.Disabled);
        }
        bool Active(int i) => captions.GetPresentationMode((uint)i) == TimedMetadataTrackPresentationMode.PlatformPresented;
        Add("Subtitles off", !ids.Any(Active), () => Select(-1));
        foreach (int i in ids)
            Add(Movie.Join($"Subtitles {i + 1}", captions[i].Label, captions[i].Language), Active(i), () => Select(i));
        menu.ShowAt(target);
    }
}
