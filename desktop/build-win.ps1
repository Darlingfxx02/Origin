# MSVC needs a VS Developer PowerShell (x64) with the Windows SDK on PATH.
param(
    [ValidateSet('x86_64-pc-windows-msvc','x86_64-pc-windows-gnullvm')]
    [string]$Target = 'x86_64-pc-windows-msvc'
)
$ErrorActionPreference = 'Stop'
if ($env:VITE_SPOTIFY_CLIENT_ID -cnotmatch '^[A-Za-z0-9]{32}$') { throw 'Set the public VITE_SPOTIFY_CLIENT_ID.' }
Push-Location $PSScriptRoot
try {
    New-Item -ItemType Directory -Force -Path generated,dist | Out-Null
    $work = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        Copy-Item ..\windows\Queue.cs,..\windows\MusicLibrary.cs,..\windows\Spotify.cs,..\windows\LocalMusic.cs,..\windows\YandexLikes.cs,platform\Windows.cs,..\catalog\replacements.json -Destination $work
        [IO.File]::WriteAllText((Join-Path $work 'client.txt'),$env:VITE_SPOTIFY_CLIENT_ID,[Text.Encoding]::ASCII)
        Push-Location $work
        try { & "$PSScriptRoot\platform\windows.ps1" -Test } finally { Pop-Location }
        Copy-Item "$work\OriginKit.exe" generated\ -Force
    } finally { Remove-Item -LiteralPath $work -Recurse -Force }
    cargo test --release --locked --target $Target
    if ($LASTEXITCODE) {throw 'Rust tests failed'}
    cargo build --release --locked --target $Target
    if ($LASTEXITCODE) {throw 'Rust build failed'}
    Copy-Item "target\$Target\release\Origin.exe" dist\Origin-Windows.exe -Force
    $version = (Get-Item dist\Origin-Windows.exe).VersionInfo.ProductVersion
    if ($version -notmatch '^\d+\.\d+\.\d+$') {throw 'Expected a stable version'}
    & makensis.exe /V2 /INPUTCHARSET UTF8 "/DVERSION=$version" installer\Origin.nsi
    if ($LASTEXITCODE) {throw 'Installer build failed'}
    Get-FileHash dist\Origin-Setup.exe,dist\Origin-Windows.exe
} finally { Pop-Location }
