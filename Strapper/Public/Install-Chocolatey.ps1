function Install-Chocolatey {
    <#
    .SYNOPSIS
        Installs or updates the Chocolatey package manager.
    .DESCRIPTION
        Updates Chocolatey if it is installed. Otherwise downloads the official install script and runs it.

        The install script is downloaded to a private directory and is only run if it carries a valid Authenticode
        signature from Chocolatey Software, Inc. A script that is unsigned, altered, or signed by anyone else is
        not run and the function returns 1.
    .EXAMPLE
        PS C:\> Install-Chocolatey
    .OUTPUTS
        [int] - 0 if Chocolatey is installed, 1 if the installation failed.
    #>
    if($StrapperSession.Platform -ne 'Win32NT') {
        Write-Error 'Chocolatey is only supported on Windows-based platforms. Use your better package manager instead. ;)' -ErrorAction Stop
    }
    if ($env:path -split ';' -notcontains ";$($env:ALLUSERSPROFILE)\chocolatey\bin") {
        $env:Path = $env:Path + ";$($env:ALLUSERSPROFILE)\chocolatey\bin"
    }
    if (Test-Path -Path "$($env:ALLUSERSPROFILE)\chocolatey\bin") {
        Write-Log -Level Information -Text 'Chocolatey installation detected.'
        choco upgrade chocolatey -y | Out-Null
        choco feature enable -n=allowGlobalConfirmation -confirm | Out-Null
        choco feature disable -n=showNonElevatedWarnings -confirm | Out-Null
        return 0
    } else {
        [Net.ServicePointManager]::SecurityProtocol = [Enum]::ToObject([Net.SecurityProtocolType], 3072)
        $expectedSigners = 'Chocolatey Software, Inc', 'Chocolatey Software, Inc.'
        $stagingPath = New-StrapperStagingDirectory
        if (-not $stagingPath) {
            Write-Log -Level Error -Text 'The Chocolatey install script was not downloaded because a private staging directory could not be created.'
            return 1
        }
        try {
            $installScript = Get-WebFile `
                -Uri 'https://community.chocolatey.org/install.ps1' `
                -Path (Join-Path -Path $stagingPath -ChildPath 'install.ps1') `
                -PassThru
            if (-not $installScript) {
                Write-Log -Level Error -Text 'The Chocolatey install script could not be downloaded.'
                return 1
            }
            $signature = Get-AuthenticodeSignature -LiteralPath $installScript.FullName
            $signer = $null
            if ($signature.SignerCertificate) {
                $signer = $signature.SignerCertificate.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
            }
            if ($signature.Status -ne 'Valid' -or $signer -notin $expectedSigners) {
                Write-Log -Level Error -Text "The Chocolatey install script was not run. Signature status: '$($signature.Status)'. Signer: '$signer'."
                return 1
            }
            # The verified file sits in a directory only this account and administrators can write to.
            # It is run as a script block so the outcome does not depend on the execution policy.
            & ([scriptblock]::Create((Get-Content -LiteralPath $installScript.FullName -Raw)))
        } finally {
            Remove-Item -LiteralPath $stagingPath -Recurse -Force -ErrorAction SilentlyContinue
        }
        choco feature enable -n=allowGlobalConfirmation -confirm | Out-Null
        choco feature disable -n=showNonElevatedWarnings -confirm | Out-Null
    }

    if (!(Test-Path -Path "$($env:ALLUSERSPROFILE)\chocolatey\bin")) {
        Write-Log -Level Error -Text 'Chocolatey installation failed.'
        return 1
    }
    return 0
}

