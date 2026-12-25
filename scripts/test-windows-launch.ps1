# A successful WinUI build can still fail while loading resources. Run on a clean Windows CI desktop.
param([Parameter(Mandatory)][string]$Executable)
$ErrorActionPreference = 'Stop'
$path = Resolve-Path -LiteralPath $Executable
$app = Start-Process -FilePath $path -WorkingDirectory (Split-Path $path) -PassThru
try {
    if ($app.WaitForExit(10000)) { throw "MovieStream exited at startup ($($app.ExitCode))" }
    $app.Refresh()
    if (!$app.Responding -or !$app.MainWindowHandle -or $app.MainWindowTitle -ne 'MovieStream') {
        throw 'MovieStream failed to show a responsive library window'
    }
    Write-Host "MovieStream opened and is responding."
    if (!$app.CloseMainWindow() -or !$app.WaitForExit(10000)) { throw 'MovieStream did not close normally.' }
    if ($app.ExitCode -ne 0) { throw "MovieStream exited with $($app.ExitCode)" }
} finally {
    if (!$app.HasExited) { $app.Kill($true) }
    $app.Dispose()
}
