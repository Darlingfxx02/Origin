param([switch]$Test)
$ErrorActionPreference='Stop'
$root = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$compiler = Join-Path $root 'csc.exe'
$flags = @('/nologo','/utf8output','/codepage:65001','/optimize+','/platform:x64','/warnaserror+',
 '/reference:System.Web.dll','/reference:System.Net.Http.dll','/reference:System.Web.Extensions.dll','/reference:System.Security.dll','/reference:Accessibility.dll',
 '/resource:client.txt,client.txt','/resource:replacements.json,replacements.json')
foreach ($lib in 'WindowsBase','PresentationCore','PresentationFramework','UIAutomationClient','UIAutomationTypes') {
  $flags += "/reference:$root\WPF\$lib.dll"
}
$sources = @('Windows.cs','Queue.cs','Spotify.cs','MusicLibrary.cs','LocalMusic.cs','YandexLikes.cs')
if ($Test) {
  & $compiler @flags /target:exe /out:WindowsTests.exe /main:Origin.WindowsTests @sources "$PSScriptRoot\..\..\tests\WindowsTests.cs"
  if ($LASTEXITCODE) {throw 'Windows test build failed'}
  & .\WindowsTests.exe
  if ($LASTEXITCODE) {throw 'Windows tests failed'}
}
& $compiler @flags /target:exe /out:OriginKit.exe @sources
if ($LASTEXITCODE -ne 0) {throw 'OriginKit build failed'}
(Get-FileHash -Algorithm SHA256 .\OriginKit.exe).Hash.ToLowerInvariant()
