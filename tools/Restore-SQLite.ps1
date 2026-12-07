<#
.SYNOPSIS
    Downloads the pinned SQLite libraries from nuget.org, verifies them, and places them in the module source tree.
.DESCRIPTION
    The SQLite binaries are not committed to this repository. This script fetches exact package versions from
    nuget.org and refuses to use a package whose SHA-256 hash differs from the value recorded below.

    To move to a newer SQLite:
      1. Change Version for the package below.
      2. Download that package yourself, confirm it is the release you expect, and record its SHA-256 here.
      3. Run the tests on Windows PowerShell 5.1 and PowerShell 7.

    Packages:
      System.Data.SQLite  - the ADO.NET provider (managed, netstandard2.0).
      SourceGear.sqlite3  - the native SQLite engine, 'e_sqlite3'. The first three parts of its version are the
                            SQLite engine version.
.PARAMETER Destination
    The directory to place the libraries in.
.PARAMETER RuntimeIdentifier
    The platforms to include the native SQLite engine for. Only the Windows platforms are tested.
.PARAMETER Force
    Restore even if the libraries already present match the pinned versions.
.EXAMPLE
    PS C:\> .\tools\Restore-SQLite.ps1
#>
[CmdletBinding()]
param (
    [Parameter()][string]$Destination = (Join-Path -Path $PSScriptRoot -ChildPath '..\Strapper\Libraries\SQLite'),
    [Parameter()][string[]]$RuntimeIdentifier = @('win-x64', 'win-x86', 'win-arm64'),
    [Parameter()][switch]$Force
)
$ErrorActionPreference = 'Stop'

#region pinned packages
$packages = @(
    @{
        Id = 'System.Data.SQLite'
        Version = '2.0.4'
        Sha256 = '5D5AA9ACF03599C0EDFCE25DE9B4D10B3C40A1F2D551F4A91DDDBCCCE58A2F59'
    }
    @{
        Id = 'SourceGear.sqlite3'
        Version = '3.53.4'
        Sha256 = '3EB2B0FC0901FBE09B783968B1C1B002EAC7878053FE47D309E77D2268010D9A'
    }
)
#endregion

function Get-NativeLibraryName {
    param ([Parameter(Mandatory)][string]$RuntimeIdentifier)
    switch -Regex ($RuntimeIdentifier) {
        '^win-' { return 'e_sqlite3.dll' }
        '^osx-' { return 'libe_sqlite3.dylib' }
        '^linux-' { return 'libe_sqlite3.so' }
        default { throw "Unsupported runtime identifier '$RuntimeIdentifier'." }
    }
}

# Maps each file wanted from a package to its place under the destination.
$wantedFiles = @{
    'System.Data.SQLite' = @{ 'lib/netstandard2.0/System.Data.SQLite.dll' = 'System.Data.SQLite.dll' }
    'SourceGear.sqlite3' = @{}
}
foreach ($rid in $RuntimeIdentifier) {
    $entry = 'runtimes/{0}/native/{1}' -f $rid, (Get-NativeLibraryName -RuntimeIdentifier $rid)
    $wantedFiles['SourceGear.sqlite3'][$entry] = $entry
}

$Destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$markerPath = Join-Path -Path $Destination -ChildPath 'restore.json'
$expectedMarker = [ordered]@{
    packages = @($packages | ForEach-Object { '{0} {1} {2}' -f $_.Id, $_.Version, $_.Sha256 })
    files = @($wantedFiles.Values | ForEach-Object { $_.Values } | Sort-Object)
} | ConvertTo-Json -Compress

if (-not $Force -and (Test-Path -LiteralPath $markerPath)) {
    $marker = (Get-Content -LiteralPath $markerPath -Raw).Trim()
    $missing = @($wantedFiles.Values | ForEach-Object { $_.Values } | Where-Object { -not (Test-Path -LiteralPath (Join-Path $Destination $_)) })
    if ($marker -eq $expectedMarker -and $missing.Count -eq 0) {
        Write-Verbose -Message "SQLite libraries in '$Destination' already match the pinned versions."
        return
    }
}

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.IO.Compression.FileSystem

$workPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('strapper-sqlite-{0}' -f [guid]::NewGuid().ToString('N'))
New-Item -Path $workPath -ItemType Directory | Out-Null
try {
    # Download and verify everything before touching the destination.
    foreach ($package in $packages) {
        $id = $package.Id.ToLowerInvariant()
        $uri = 'https://api.nuget.org/v3-flatcontainer/{0}/{1}/{0}.{1}.nupkg' -f $id, $package.Version
        $package.File = Join-Path -Path $workPath -ChildPath ('{0}.{1}.nupkg' -f $id, $package.Version)
        Write-Verbose -Message "Downloading $uri"
        $previousProgress = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'
        try {
            Invoke-WebRequest -Uri $uri -OutFile $package.File -UseBasicParsing
        } finally {
            $ProgressPreference = $previousProgress
        }
        $actualHash = (Get-FileHash -LiteralPath $package.File -Algorithm SHA256).Hash
        if ($actualHash -ne $package.Sha256) {
            throw "Hash mismatch for $($package.Id) $($package.Version). Expected $($package.Sha256) but downloaded $actualHash. Nothing was restored."
        }
    }

    if (Test-Path -LiteralPath $Destination) {
        Remove-Item -LiteralPath $Destination -Recurse -Force
    }
    New-Item -Path $Destination -ItemType Directory -Force | Out-Null

    foreach ($package in $packages) {
        $archive = [System.IO.Compression.ZipFile]::OpenRead($package.File)
        try {
            foreach ($wanted in $wantedFiles[$package.Id].GetEnumerator()) {
                $entry = $archive.GetEntry($wanted.Key)
                if (-not $entry) {
                    throw "$($package.Id) $($package.Version) does not contain '$($wanted.Key)'."
                }
                $target = Join-Path -Path $Destination -ChildPath $wanted.Value
                New-Item -Path (Split-Path -Path $target -Parent) -ItemType Directory -Force | Out-Null
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
            }
        } finally {
            $archive.Dispose()
        }
    }
    Set-Content -LiteralPath $markerPath -Value $expectedMarker -Encoding UTF8
    Write-Verbose -Message "Restored SQLite libraries to '$Destination'."
} finally {
    Remove-Item -LiteralPath $workPath -Recurse -Force -ErrorAction SilentlyContinue
}
