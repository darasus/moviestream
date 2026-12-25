using Microsoft.UI.Windowing;
using Windows.Media.Casting;
using Windows.Media.Core;
using WinRT.Interop;
using Windows.Media.Playback;

namespace MovieStream;

internal sealed partial class MovieWindow
{
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(5) };
    private MediaPlayer? player;
    private Movie? playing;
    private Task history = Task.CompletedTask;
    private bool compact;
    private CastingDevicePicker? castPicker;
    private CastingConnection? cast;

    private void PickDisplay(FrameworkElement button)
    {
        if (player is not { } media) return;
        var picker = castPicker = new CastingDevicePicker();
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        picker.Filter.SupportsVideo = true;
        picker.CastingDeviceSelected += (sender, e) =>
        {
            var device = e.SelectedCastingDevice;
            DispatcherQueue.TryEnqueue(() => _ = Run(async () =>
            {
                if (media != player || castPicker != picker) return;
                cast?.Dispose();
                var connection = cast = device.CreateCastingConnection();
                var status = await connection.RequestStartCastingAsync(media.GetAsCastingSource());
                if (connection == cast && status != CastingConnectionErrorStatus.Succeeded)
                {
                    StopCasting();
                    Warn("Couldn’t cast to this display. " + status);
                }
            }));
        };
        var origin = button.TransformToVisual(frame).TransformPoint(new(0, 0));
        picker.Show(new Windows.Foundation.Rect(origin.X, origin.Y, button.ActualWidth, button.ActualHeight));
    }

    private void StopCasting()
    {
        castPicker = null;
        cast?.Dispose();
        cast = null;
    }

    private void Tick(object? sender, object args)
    {
        if (history.IsCompleted && player?.PlaybackSession.PlaybackState == MediaPlaybackState.Playing)
            SavePosition(false);
    }

    private void ToggleMini()
    {
        if (fullscreen) Fullscreen();
        AppWindow.SetPresenter(compact ? AppWindowPresenterKind.Default : AppWindowPresenterKind.CompactOverlay);
        compact = !compact;
        frame.Children[0].Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Play(Movie movie)
    {
        var source = MediaSource.CreateFromUri(library!.Link(movie.StreamURL));
        var media = new MediaPlayer { AutoPlay = false };
        player = media;
        playing = movie;
        var layout = new Grid { Background = Ink(0) };
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition());
        var mini = Tool("\uE8A7", "Toggle mini player", ToggleMini);
        var tools = Stack(true, 6);
        tools.Children.Add(Tool("\uEC15", "Cast or disconnect", () =>
        {
            if (cast != null) StopCasting();
            else PickDisplay(tools);
        }));
        tools.Children.Add(mini);
        var controls = Row(ActionButton("Library", () => Finish(media, false), "\uE72B"), tools);
        controls.Padding = new Thickness(18, 6, 18, 6);
        controls.Background = Ink(Surface);
        timer.Tick -= Tick;
        timer.Tick += Tick;
        var element = new MediaPlayerElement { AreTransportControlsEnabled = false };
        element.SetMediaPlayer(media);
        Grid.SetRow(element, 1);
        layout.Children.Add(element);
        layout.Children.Add(controls);
        var item = new MediaPlaybackItem(source);
        var transport = Transport(layout, media, item, element, controls);
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Grid.SetRow(transport, 2);
        layout.Children.Add(transport);
        Show(layout, () =>
        {
            if (fullscreen) Fullscreen();
            else if (compact) ToggleMini();
            else _ = Run(() => Finish(media, false));
        });
        media.MediaOpened += (_, _) => DispatcherQueue.TryEnqueue(() =>
        {
            if (media != player) return;
            media.PlaybackSession.Position = TimeSpan.FromSeconds(movie.Position);
            media.Play();
            timer.Start();
        });
        media.MediaEnded += (_, _) => DispatcherQueue.TryEnqueue(() => _ = Run(() => Finish(media, true)));
        media.MediaFailed += (_, error) => DispatcherQueue.TryEnqueue(() =>
        {
            if (media == player) Warn("Playback failed. " + error.ErrorMessage);
        });
        media.Source = item;
    }

    private void SavePosition(bool watched)
    {
        if (player is null || playing is null || library is null) return;
        var seconds = player.PlaybackSession.Position.TotalSeconds;
        if (!watched && (!double.IsFinite(seconds) || seconds < 15)) return;
        double duration = player.PlaybackSession.NaturalDuration.TotalSeconds;
        var movie = duration > 0 ? playing with { Duration = duration } : playing;
        history = WriteAfter(history, library, movie, watched ? 0 : seconds, watched);
    }

    private async Task WriteAfter(Task previous, Library api, Movie movie, double seconds, bool watched)
    {
        await previous;
        try { await api.Save(movie, seconds, watched); }
        catch (Exception ex)
        {
            if (api == library && !quitting) Warn("Couldn’t save your watch position. " + ex.Message);
        }
    }

    private void StopPlayback(bool watched)
    {
        if (compact) ToggleMini();
        if (fullscreen) Fullscreen();
        transportTimer.Stop();
        updateTransport = null;
        timer.Stop();
        SavePosition(watched);
        StopCasting();
        player?.Dispose();
        player = null;
        playing = null;
    }

    private async Task Finish(MediaPlayer media, bool watched)
    {
        if (media != player) return;
        StopPlayback(watched);
        var api = library!;
        Catalog();
        var token = generation;
        await history;
        await Run(async () =>
        {
            var list = await api.List();
            if (generation == token) { movies = list; Catalog(); }
        });
    }
}
