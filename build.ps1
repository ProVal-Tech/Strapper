<#
.SYNOPSIS
    Builds the Strapper module, and optionally signs it, ready to test or publish.
.DESCRIPTION
    1. Restores the pinned, hash-verified SQLite libraries (tools/Restore-SQLite.ps1).
    2. Builds the module with ModuleBuilder into ./Output/Strapper/<version>.
    3. Copies the SQLite libraries into the build.
    4. If a certificate is given, signs Strapper.psm1, Strapper.psd1 and every bundled DLL that is not already
       signed by its publisher.
    5. Writes a file catalog, Strapper.cat, covering every file in the module, and signs it if a certificate is
       given. Install-Module checks a signed catalog on install, and Test-FileCatalog can check an installed copy.

    A release must be built with -CertificateThumbprint. Without it the build is unsigned and is for testing only.
.PARAMETER CertificateThumbprint
    Thumbprint of a code signing certificate in the CurrentUser or LocalMachine 'My' store.
.PARAMETER TimestampServer
    The timestamp server to countersign with, so signatures stay valid after the certificate expires.
.PARAMETER OutputDirectory
    Where to place the build.
.EXAMPLE
    PS C:\> .\build.ps1
    Builds an unsigned module for testing.
.EXAMPLE
    PS C:\> .\build.ps1 -CertificateThumbprint 0123456789ABCDEF0123456789ABCDEF01234567
    Builds and signs a release.
.OUTPUTS
    [System.IO.DirectoryInfo] - The built module directory.
#>
#Requires -Modules ModuleBuilder
[CmdletBinding()]
param (
    [Parameter()][string]$CertificateThumbprint,
    [Parameter()][string]$TimestampServer = 'http://timestamp.digicert.com',
    [Parameter()][string]$OutputDirectory = (Join-Path -Path $PSScriptRoot -ChildPath 'Output')
)
$ErrorActionPreference = 'Stop'
$sourcePath = Join-Path -Path $PSScriptRoot -ChildPath 'Strapper'

#region signing certificate
$certificate = $null
if ($CertificateThumbprint) {
    $certificate = Get-ChildItem -Path Cert:\CurrentUser\My, Cert:\LocalMachine\My -CodeSigningCert |
        Where-Object { $_.Thumbprint -eq ($CertificateThumbprint -replace '\s') } |
        Select-Object -First 1
    if (-not $certificate) {
        throw "No code signing certificate with thumbprint '$CertificateThumbprint' was found."
    }
}

function Set-BuildSignature {
    param ([Parameter(Mandatory)][string]$Path)
    $signature = Set-AuthenticodeSignature `
        -FilePath $Path `
        -Certificate $certificate `
        -HashAlgorithm SHA256 `
        -TimestampServer $TimestampServer `
        -IncludeChain NotRoot
    if ($signature.Status -ne 'Valid') {
        throw "Failed to sign '$Path': $($signature.StatusMessage)"
    }
}
#endregion

#region build
& (Join-Path -Path $PSScriptRoot -ChildPath 'tools\Restore-SQLite.ps1')

$strapperOutput = Join-Path -Path $OutputDirectory -ChildPath 'Strapper'
if (Test-Path -LiteralPath $strapperOutput) {
    Remove-Item -LiteralPath $strapperOutput -Recurse -Force
}
$module = Build-Module -SourcePath $sourcePath -OutputDirectory $OutputDirectory -VersionedOutputDirectory -PassThru
$moduleBase = $module.ModuleBase

Copy-Item -Path (Join-Path -Path $sourcePath -ChildPath 'Libraries') -Destination $moduleBase -Recurse
# The restore marker is only meaningful in the source tree.
Remove-Item -LiteralPath (Join-Path -Path $moduleBase -ChildPath 'Libraries\SQLite\restore.json') -Force -ErrorAction SilentlyContinue
#endregion

#region sign
if ($certificate) {
    $filesToSign = Get-ChildItem -LiteralPath $moduleBase -Recurse -File |
        Where-Object { $_.Extension -in '.psm1', '.psd1', '.ps1', '.dll' }
    foreach ($file in $filesToSign) {
        # Keep a valid publisher signature on a third-party binary rather than replacing it.
        if ($file.Extension -eq '.dll' -and (Get-AuthenticodeSignature -LiteralPath $file.FullName).Status -eq 'Valid') {
            continue
        }
        Set-BuildSignature -Path $file.FullName
    }
} else {
    Write-Warning -Message 'No certificate was given. This build is unsigned and must not be published.'
}
#endregion

#region catalog
# The catalog is written last so that it records the hashes of the signed files.
if (Get-Command -Name New-FileCatalog -ErrorAction SilentlyContinue) {
    $catalogPath = Join-Path -Path $moduleBase -ChildPath 'Strapper.cat'
    $temporaryCatalog = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('Strapper-{0}.cat' -f [guid]::NewGuid().ToString('N'))
    try {
        New-FileCatalog -Path $moduleBase -CatalogFilePath $temporaryCatalog -CatalogVersion 2.0 | Out-Null
        Move-Item -LiteralPath $temporaryCatalog -Destination $catalogPath -Force
    } finally {
        Remove-Item -LiteralPath $temporaryCatalog -Force -ErrorAction SilentlyContinue
    }
    if ($certificate) {
        Set-BuildSignature -Path $catalogPath
    }
    $catalogCheck = Test-FileCatalog -Path $moduleBase -CatalogFilePath $catalogPath -FilesToSkip 'Strapper.cat'
    if ($catalogCheck -ne 'Valid') {
        throw "The catalog does not match the built module (Test-FileCatalog returned '$catalogCheck')."
    }
} else {
    Write-Warning -Message 'New-FileCatalog is not available on this platform. No catalog was written.'
}
#endregion

Get-Item -LiteralPath $moduleBase
