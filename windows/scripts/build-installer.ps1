[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PublishDir,
    [Parameter(Mandatory)][string]$OutputDir,
    [string]$Compiler = ""
)
$ErrorActionPreference = 'Stop'
$source = (Resolve-Path -LiteralPath $PublishDir).Path
foreach ($required in 'KoK.exe','KoK.dll','KoK.runtimeconfig.json','coreclr.dll') {
    if (!(Test-Path -LiteralPath (Join-Path $source $required) -PathType Leaf)) {
        throw "Incomplete self-contained publish. Missing $required"
    }
}
$null = New-Item -Force -ItemType Directory -Path $OutputDir
$output = (Resolve-Path -LiteralPath $OutputDir).Path
if ($output -eq $source -or $output.StartsWith($source + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Place the installer outside the publish directory.'
}
if (!$Compiler) {
    $Compiler = (Get-Command ISCC.exe -ErrorAction SilentlyContinue).Source
    if (!$Compiler) { $Compiler = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Inno Setup 6\ISCC.exe' }
}
if (!(Test-Path -LiteralPath $Compiler)) { throw 'Install Inno Setup 6.3 or later and provide -Compiler.' }
& $Compiler "/DPublishDir=$source" "/DPackageDir=$output" (Join-Path $PSScriptRoot '..\installer\KoK.iss')
if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed ($LASTEXITCODE)." }
$exe = Join-Path $output 'KoK-7.0-Preview-Setup-x64.exe'
$hash = Get-FileHash -LiteralPath $exe -Algorithm SHA256
$hash.Hash.ToLowerInvariant() + '  ' + [IO.Path]::GetFileName($exe) | Set-Content -Encoding Ascii -LiteralPath ($exe + '.sha256')
Write-Output $exe
