$ErrorActionPreference='Stop'
$root = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$compiler = Join-Path $root 'csc.exe'
$flags = @('/nologo','/utf8output','/codepage:65001','/optimize+','/platform:x64','/warnaserror+',
 '/reference:System.Web.dll','/reference:System.Net.Http.dll','/reference:System.Web.Extensions.dll','/reference:System.Security.dll',
 '/resource:client.txt,client.txt','/resource:replacements.json,replacements.json')
foreach ($lib in 'WindowsBase','PresentationCore','PresentationFramework','UIAutomationClient','UIAutomationTypes') {
  $flags += "/reference:$root\WPF\$lib.dll"
}
& $compiler @flags /target:exe /out:OriginKit.exe Windows.cs Queue.cs Spotify.cs MusicLibrary.cs LocalMusic.cs
if ($LASTEXITCODE -ne 0) {throw 'OriginKit build failed'}
(Get-FileHash -Algorithm SHA256 .\OriginKit.exe).Hash.ToLowerInvariant()
