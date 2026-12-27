# Verify the files users install, including the contents of the OTA package.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Version,
    [switch]$Preview
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Get-VerifiedPublisher([string]$Path) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignatureType -ne 'Authenticode' -or
        $null -eq $signature.TimeStamperCertificate) {
        throw "Expected valid, timestamped Authenticode signature on $Path ($($signature.Status))"
    }
    return $signature.SignerCertificate.Subject
}

$installer = Get-Item -LiteralPath 'dist/MovieStream-win-Setup.exe'
$package = Get-Item -LiteralPath "dist/MovieStream-$Version-full.nupkg"
$feed = Get-Content -Raw -LiteralPath 'dist/releases.win.json' | ConvertFrom-Json
$assets = @($feed.Assets | Where-Object { $_.Type -eq 'Full' -and $_.Version -eq $Version })
if ($assets.Count -ne 1 -or $assets[0].FileName -cne $package.Name -or
    $assets[0].Size -ne $package.Length -or
    $assets[0].SHA256 -ne (Get-FileHash -LiteralPath $package.FullName -Algorithm SHA256).Hash) {
    throw 'Velopack feed does not match the final package'
}

$destination = Join-Path $env:RUNNER_TEMP ([guid]::NewGuid().ToString())
try {
    [System.IO.Compression.ZipFile]::ExtractToDirectory($package.FullName, $destination)
    foreach ($notice in 'COPYING.GPLv2', 'media-tools.txt') {
        Get-Item -LiteralPath (Join-Path $destination "lib/app/$notice") | Out-Null
    }
    $files = @($installer)
    foreach ($name in 'MovieStream.exe', 'MovieStream.dll', 'moviestream-server.exe', 'ffmpeg.exe', 'ffprobe.exe', 'MovieStream_ExecutionStub.exe', 'Squirrel.exe') {
        $files += Get-Item -LiteralPath (Join-Path $destination "lib/app/$name")
    }
    if ($Preview) {
        Write-Host 'Preview installer, application files and update feed verified.'
        return
    }

    $publisher = Get-VerifiedPublisher $installer.FullName
    foreach ($file in $files[1..($files.Count - 1)]) {
        $subject = Get-VerifiedPublisher $file.FullName
        # The updater may already be signed by Velopack.
        if ($file.Name -ne 'Squirrel.exe' -and $subject -ne $publisher) {
            throw "Publisher mismatch for $($file.Name)"
        }
    }
    Write-Host "Verified Windows installer and update signatures for $publisher"
} finally {
    if (Test-Path -LiteralPath $destination) {
        Remove-Item -LiteralPath $destination -Recurse -Force
    }
}
