# Install the extracted self-contained preview for this Windows user only.
[CmdletBinding()]
param([switch]$NoLaunch)
$ErrorActionPreference = 'Stop'
if (![Environment]::Is64BitOperatingSystem -or [Environment]::OSVersion.Version.Build -lt 19041) {
    throw 'KoK requires 64-bit Windows 10 build 19041 or later.'
}
foreach ($required in 'KoK.exe','KoK.dll','KoK.runtimeconfig.json','coreclr.dll') {
    if (!(Test-Path -LiteralPath (Join-Path $PSScriptRoot $required) -PathType Leaf)) {
        throw "Extract the entire ZIP first. Missing $required"
    }
}
$instance = $null
if ([Threading.Mutex]::TryOpenExisting('Local\KoK.Windows.SingleInstance', [ref]$instance)) {
    $instance.Dispose()
    throw 'Please quit KoK using the tray icon, then run the installer again.'
}
$programs = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Programs'
$target = Join-Path $programs 'KoK ZIP Preview'
$marker = '.kok-zip-install-v1'
if ($PSScriptRoot -eq $target -or $PSScriptRoot.StartsWith($target + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Extract the new ZIP outside the existing installation.'
}
if (Test-Path -LiteralPath $target) {
    if (!(Test-Path -LiteralPath (Join-Path $target $marker) -PathType Leaf)) {
        throw 'Unrecognized destination. Existing files were left untouched.'
    }
}
$stage = Join-Path $programs ('KoK-stage-' + [guid]::NewGuid().ToString('N'))
$backup = Join-Path $programs ('KoK-prior-' + [guid]::NewGuid().ToString('N'))
$exe = Join-Path $target 'KoK.exe'
$null = New-Item -ItemType Directory -Path $stage -Force
try {
    foreach ($entry in Get-ChildItem -LiteralPath $PSScriptRoot -Force) {
        if ($entry.Name -notin 'install.cmd','install.ps1') {
            Copy-Item -LiteralPath $entry.FullName -Destination $stage -Recurse
        }
    }
    if ((Get-FileHash -LiteralPath (Join-Path $stage 'KoK.exe')).Hash -ne
        (Get-FileHash -LiteralPath (Join-Path $PSScriptRoot 'KoK.exe')).Hash) { throw 'Copy verification failed.' }
    'KoK ZIP preview' | Set-Content -Encoding Ascii -LiteralPath (Join-Path $stage $marker)
    if (Test-Path -LiteralPath $target) { [IO.Directory]::Move($target, $backup) }
    try { [IO.Directory]::Move($stage, $target) }
    catch {
        if (Test-Path -LiteralPath $backup) { [IO.Directory]::Move($backup, $target) }
        throw
    }
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
$link = Join-Path ([Environment]::GetFolderPath('Programs')) 'KoK ZIP Preview.lnk'
$shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
$shortcut.TargetPath = $exe
$shortcut.WorkingDirectory = $target
$shortcut.Save()
if (Test-Path -LiteralPath $backup) { Write-Output "Previous version retained at $backup" }
Write-Output "Installed at $target"
if (!$NoLaunch) { Start-Process -FilePath $exe -WorkingDirectory $target }
