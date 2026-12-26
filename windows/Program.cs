using Microsoft.UI.Dispatching;

namespace MovieStream;

public sealed partial class Program : Application
{
    private Window? window;

    [STAThread]
    static void Main()
    {
        Velopack.VelopackApp.Build().Run();
        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(_ =>
        {
            SynchronizationContext.SetSynchronizationContext(
                new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            new Program();
        });
    }

    private Program()
    {
        RequestedTheme = ApplicationTheme.Dark;
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        try
        {
            window = new MovieWindow();
            window.Activate();
        }
        catch (Exception error)
        {
            // Preserve the managed exception for the packaged launch test before WinUI exits.
            Console.Error.WriteLine(error);
            throw;
        }
    }
}
