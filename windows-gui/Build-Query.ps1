# Build the bounded preview engine from this fork, leaving the download engine alone.
param([string]$Destination=(Join-Path $PSScriptRoot 'TG.Query.exe'))
$ErrorActionPreference='Stop'
$path=[IO.Path]::GetFullPath($Destination)
if ([IO.Path]::GetFileName($path) -ne 'TG.Query.exe') { throw 'Expected a path ending in TG.Query.exe.' }
Push-Location (Split-Path -Parent $PSScriptRoot)
try {
    & go build -mod=readonly -trimpath -buildvcs=false -ldflags '-s -w' -o $path .
    if ($LASTEXITCODE) { throw 'Unable to build the preview engine.' }
    Write-Output "Built $path"
} finally { Pop-Location }
