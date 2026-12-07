function Invoke-Script {
    <#
    .SYNOPSIS
        Run a PowerShell script from a local or remote path.
    .DESCRIPTION
        Runs a local .ps1 file, or downloads one and runs it.

        A remote script is downloaded to a new, private directory with an unguessable name, so that no other user
        can plant or swap the file before it runs. The directory is removed afterwards.

        Running a remote script means running whatever that address returns at that moment. Pass -Sha256 so that
        only the exact script you reviewed can run. A warning is logged when a remote script runs without it.
    .EXAMPLE
        Invoke-Script -Uri 'C:\Users\User\Restart-MyComputer.ps1'
        Runs the PowerShell script 'C:\Users\User\Restart-MyComputer.ps1'.
    .EXAMPLE
        Invoke-Script -Uri 'https://file.contoso.com/scripts/Set-UserWallpaper.ps1' -Parameters @{
            User = 'Joe.Smith'
            Wallpaper = 'https://static.wikia.nocookie.net/vocaloid/images/5/57/Miku_v4_bundle_art.png'
        }
        Downloads and runs the PowerShell script 'Set-UserWallpaper.ps1', passing the given parameters to it.
    .EXAMPLE
        Invoke-Script -Uri 'https://file.contoso.com/scripts/Set-UserWallpaper.ps1' -Sha256 '9F86D081884C7D659A2FEAA0C55AD015A3BF4F1B2B0B822CD15D6C15B0F00A08'
        Downloads 'Set-UserWallpaper.ps1' and runs it only if its SHA-256 hash matches.
    .PARAMETER Uri
        The local path or URL of the target PowerShell script.
    .PARAMETER Parameters
        A hashtable of parameters to pass to the target PowerShell script.
    .PARAMETER Sha256
        The expected SHA-256 hash of the script, as 64 hexadecimal characters. The script is not run if it differs.
    .PARAMETER AllowInsecure
        Allow a script to be downloaded over plain HTTP without a hash to verify it against.
    .OUTPUTS
        This function will have varying output based on the called PowerShell script.
    #>
    #requires -Version 5
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][System.Uri]$Uri,
        [Parameter()][hashtable]$Parameters = @{},
        [Parameter()][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$Sha256,
        [Parameter()][switch]$AllowInsecure
    )
    $targetScriptPath = $uri.LocalPath
    $stagingPath = $null
    # Set to a message when the script must not run. The script is only run when this is still empty, so the
    # checks below hold even if the caller's error preference swallows the error that reports them.
    $refusal = $null
    try {
        if (!($Uri.IsFile)) {
            if ($Uri.Scheme -ne 'https' -and !$Sha256 -and !$AllowInsecure) {
                $refusal = "Refusing to run '$Uri' without a hash because '$($Uri.Scheme)' downloads can be altered in transit. Use an https URI, pass -Sha256, or pass -AllowInsecure."
            } else {
                # Retrieve the base file name of the target file. This is required to account for redirection.
                $response = ([System.Net.WebRequest]::Create($Uri)).GetResponse()
                try {
                    $baseFileName = [System.IO.Path]::GetFileName([System.Uri]::UnescapeDataString($response.ResponseUri.Segments[-1]))
                } finally {
                    $response.Dispose()
                }

                if ($baseFileName -notmatch '\.ps1$' -or $baseFileName.IndexOfAny([System.IO.Path]::GetInvalidFileNameChars()) -ge 0) {
                    $refusal = 'This function only supports invoking .ps1 files.'
                } else {
                    if (!$Sha256) {
                        Write-Log -Level Warning -Text "Running '$Uri' without verifying its content. Pass -Sha256 so that only the script you reviewed can run."
                    }

                    # Download the file from the URI into a directory no other user can write to.
                    $stagingPath = New-StrapperStagingDirectory
                    $downloadedFile = $null
                    if ($stagingPath) {
                        $webFileParameters = @{
                            Uri = $Uri
                            Path = Join-Path -Path $stagingPath -ChildPath $baseFileName
                            PassThru = $true
                            AllowInsecure = $AllowInsecure
                        }
                        if ($Sha256) { $webFileParameters.Sha256 = $Sha256 }
                        [System.IO.FileInfo]$downloadedFile = Get-WebFile @webFileParameters
                    }
                    if ($downloadedFile) {
                        $targetScriptPath = $downloadedFile.FullName
                    } else {
                        $refusal = "Failed to download file from '$Uri'"
                    }
                }
            }
        } else {
            if ($uri.Segments[-1] -notmatch '\.ps1$') {
                $refusal = 'This function only supports invoking .ps1 files.'
            } elseif ($Sha256) {
                $actualHash = (Get-FileHash -LiteralPath $targetScriptPath -Algorithm SHA256).Hash
                if ($actualHash -ne $Sha256) {
                    $refusal = "'$targetScriptPath' was not run because its SHA-256 hash '$actualHash' does not match the expected hash '$Sha256'."
                }
            }
        }
        if ($refusal) {
            Write-Log -Level Error -Text $refusal
            throw $refusal
        } else {
            . $targetScriptPath @Parameters
        }
    } finally {
        if ($stagingPath) {
            Remove-Item -LiteralPath $stagingPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

