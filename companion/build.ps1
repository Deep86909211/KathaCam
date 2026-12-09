$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot 'KathaCamUSB.cs'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) {
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
}
if (-not (Test-Path -LiteralPath $compiler)) {
    throw 'Install or enable .NET Framework 4.x to obtain csc.exe.'
}
$output = Join-Path $PSScriptRoot 'KathaCamUSB.exe'
& $compiler /nologo /target:exe /platform:anycpu /optimize+ /codepage:65001 "/out:$output" $source
if ($LASTEXITCODE -ne 0) { throw "csc exited with code $LASTEXITCODE." }
Get-Item -LiteralPath $output
