using Makaretu.Dns;
using System.Text.Json;
using Windows.System;

namespace MovieStream;

internal sealed class Preferences
{
    private static readonly string Root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MovieStream");
    private static readonly string FileName = Path.Combine(Root, "settings.json");
    public string? Folder { get; set; }
    public string? LastServer { get; set; }
    public string? Address { get; set; }
    public bool ResumeSharing { get; set; }
    public bool AutoUpdate { get; set; } = true;

    public static Preferences Read()
    {
        try
        {
            if (File.Exists(FileName)) return JsonSerializer.Deserialize<Preferences>(File.ReadAllText(FileName)) ?? new();
            var legacy = Path.Combine(Root, "server.txt");
            if (File.Exists(legacy)) return new() { Address = File.ReadAllText(legacy).Trim() };
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { }
        return new();
    }

    public void Write()
    {
        Directory.CreateDirectory(Root);
        File.WriteAllText(FileName + ".tmp", JsonSerializer.Serialize(this));
        File.Move(FileName + ".tmp", FileName, true);
    }
}

internal sealed partial class MovieWindow
{
    private ServiceDiscovery? discovery;

    private void Welcome()
    {
        var scene = Artwork(new Uri(Path.Combine(AppContext.BaseDirectory, "horizon.jpg")), double.NaN, true, 0);
        var form = Stack(false, 16);
        form.Width = 442;
        form.Margin = new Thickness(66, 42, 0, 42);
        form.HorizontalAlignment = HorizontalAlignment.Left;
        form.VerticalAlignment = VerticalAlignment.Center;
        var icon = Icon("\uE8B2", 32);
        icon.HorizontalAlignment = HorizontalAlignment.Left;
        icon.Foreground = ThemeBrush("AccentTextFillColorPrimaryBrush", Accent);
        form.Children.Add(icon);
        form.Children.Add(Text("Your home cinema", 40, bold: true));
        form.Children.Add(Text("Play on this PC or share your movie collection with phones, TVs and tablets on your home network.", 17, 0xD5DFEF));
        var actions = Stack(true);
        if (prefs.Folder is string folder)
            actions.Children.Add(ActionButton("Start sharing", () => Share(folder), "\uE768", true));
        actions.Children.Add(ActionButton("Choose folder", Pick, "\uE8B7", prefs.Folder == null));
        form.Children.Add(actions);
        form.Children.Add(Text("Anyone on this network can watch while sharing is on. Use a trusted network. Closing the window keeps sharing active. Hosting needs FFmpeg and ffprobe on PATH.", 13, Muted));
        var heading = Text("Connect to a library", 20, bold: true);
        heading.Margin = new Thickness(0, 16, 0, 0);
        form.Children.Add(heading);
        var address = new TextBox { PlaceholderText = "Server address or IP", Text = prefs.Address ?? "", VerticalAlignment = VerticalAlignment.Center };
        address.KeyDown += (sender, e) => { if (e.Key == VirtualKey.Enter) _ = Run(() => Connect(address.Text)); };
        form.Children.Add(Row(address, ActionButton("Connect", () => Connect(address.Text), "\uE72A")));
        var nearby = Stack(false, 6);
        form.Children.Add(nearby);
        var viewport = Scroll(form);
        viewport.VerticalContentAlignment = VerticalAlignment.Center;
        scene.Children.Add(viewport);
        Show(scene);
        Discover(nearby);
    }

    private void StopDiscovery()
    {
        discovery?.Dispose();
        discovery = null;
    }

    private void Discover(StackPanel nearby)
    {
        const string service = "_moviestream._tcp";
        var found = new Dictionary<string, Button>();
        var label = Text("Looking for nearby servers…", 13, Muted);
        nearby.Children.Add(label);
        try
        {
            var browser = discovery = new ServiceDiscovery();
            // Peers can send the SRV answer separately from the service PTR.
            browser.Mdns.AnswerReceived += (_, e) =>
            {
                foreach (var srv in e.Message.Answers.Concat(e.Message.AdditionalRecords).OfType<SRVRecord>())
                {
                    var name = srv.Name.ToString().TrimEnd('.');
                    const string suffix = "." + service + ".local";
                    if (!name.EndsWith(suffix, StringComparison.OrdinalIgnoreCase) || srv.Port == 0) continue;
                    var ip = e.RemoteEndPoint.Address;
                    if (ip.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork) continue;
                    var address = $"{ip}:{srv.Port}";
                    DispatcherQueue.TryEnqueue(() =>
                    {
                        if (discovery != browser) return;
                        if (srv.TTL == TimeSpan.Zero)
                        {
                            if (found.Remove(address, out var old)) nearby.Children.Remove(old);
                        }
                        else if (found.Count < 10 && !found.ContainsKey(address))
                        {
                            var button = ActionButton(name[..^suffix.Length] + "   ·   " + address, () => Connect(address), "\uE7F4");
                            found[address] = button;
                            nearby.Children.Add(button);
                        }
                        label.Text = found.Count > 0 ? "Nearby servers" : "Looking for nearby servers…";
                    });
                }
            };
            browser.ServiceInstanceDiscovered += (_, e) =>
            {
                if (e.ServiceInstanceName.ToString().TrimEnd('.').EndsWith("." + service + ".local", StringComparison.OrdinalIgnoreCase))
                    browser.Mdns.SendQuery(e.ServiceInstanceName, type: DnsType.SRV);
            };
            browser.QueryServiceInstances(service);
            int ticks = 0;
            refresh = () =>
            {
                if (++ticks % 5 == 0) _ = Run(() => { browser.QueryServiceInstances(service); return Task.CompletedTask; });
            };
        }
        catch (Exception) { label.Text = "Discovery unavailable. Enter a server address to connect."; }
    }
}
