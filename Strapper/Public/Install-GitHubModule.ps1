function Install-GitHubModule {
    <#
    .SYNOPSIS
        Install a PowerShell module from a GitHub repository.
    .DESCRIPTION
        Install a PowerShell module from a GitHub repository via Microsoft.PowerShell.PSResourceGet.

        This script requires a separate Azure function that returns a GitHub Personal Access Token based on two Base64 encoded scripts passed to it.

        The function key is sent in the 'x-functions-key' request header, not in the URL, so it is not written to
        proxy or web server logs. Neither the key nor the token is written to the debug stream.
    .PARAMETER Name
        The name of the Github module to install.
    .PARAMETER Username
        The username of the Github user to authenticate with.
    .PARAMETER GithubPackageUri
        The URI to the Github Nuget package repository.
    .PARAMETER AzureGithubPATUri
        The URI to the Azure function that will return the PAT. Must be an https URI.
    .PARAMETER AzureGithubPATFunctionKey
        The function key for the Azure function.
    .PARAMETER Version
        The exact version of the module to install. If omitted, the newest version in the repository is installed.
        Pass this so that a new release of the module cannot change what your script runs.
    .EXAMPLE
        Install-GitHubModule `
            -Name MyGithubModule `
            -Username GithubUser `
            -GitHubPackageUri 'https://nuget.pkg.github.com/GithubUser/index.json' `
            -AzureGithubPATUri 'https://pat-function-subdomain.azurewebsites.net/api/FunctionName' `
            -AzureGithubPATFunctionKey 'MyFunctionKey' `
            -Version '1.2.0'
        Import-Module -Name MyGithubModule
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Username,
        [Parameter(Mandatory)][string]$GithubPackageUri,
        [Parameter(Mandatory)][string]$AzureGithubPATUri,
        [Parameter(Mandatory)][string]$AzureGithubPATFunctionKey,
        [Parameter()][string]$Version
    )
    Write-Debug -Message "--- Parameters ---"
    Write-Debug -Message "Name: $Name"
    Write-Debug -Message "Version: $Version"
    Write-Debug -Message "GitHub Username: $Username"
    Write-Debug -Message "GitHub Package Uri: $GithubPackageUri"
    Write-Debug -Message "Azure Function Uri: $AzureGithubPATUri"

    if (([System.Uri]$AzureGithubPATUri).Scheme -ne 'https') {
        Write-Error -Message 'AzureGithubPATUri must be an https URI because the response contains a credential.' -ErrorAction Stop
        return
    }

    # Install PSResourceGet if the *-PSResource commands are not already available.
    Write-Debug -Message "Checking for the PSResource commands"
    Initialize-StrapperPSResourceGet

    # Get 'Strapper.psm1' path and encode to Base64
    $moduleMemberPath = (Get-ChildItem (Get-Item (Get-Module -name Strapper).Path).Directory -Recurse -Filter "Strapper.psm1" -File).FullName
    Write-Debug -Message "Encoding '$moduleMemberPath' content as Base64 string."
    $base64EncodedModuleMember = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes((Get-Content -LiteralPath $moduleMemberPath -Raw)))

    # Encode the calling script to Base64
    Write-Debug -Message "Encoding $($MyInvocation.PSCommandPath) as Base64 string."
    $base64EncodedScript = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes((Get-Content -LiteralPath $($MyInvocation.PSCommandPath) -Raw)))

    $repositoryName = 'TempGithub'
    if (Get-PSResourceRepository -Name $repositoryName -ErrorAction SilentlyContinue) {
        # Left behind by a run that was interrupted.
        Unregister-PSResourceRepository -Name $repositoryName
    }
    Write-Debug -Message "Registering '$GithubPackageUri' as temporary repo."
    Register-PSResourceRepository -Name $repositoryName -Uri $GithubPackageUri -Trusted
    try {
        Write-Debug -Message "Acquiring GitHub PAT"
        $githubPAT = (
            Invoke-RestMethod `
                -Uri $AzureGithubPATUri `
                -Method Post `
                -Headers @{ 'x-functions-key' = $AzureGithubPATFunctionKey } `
                -Body $(
                    @{
                        Script = $base64EncodedScript
                        ScriptExtension = [System.IO.FileInfo]::new($($MyInvocation.PSCommandPath)).Extension
                        ModuleMember = $base64EncodedModuleMember
                        ModuleMemberExtension = [System.IO.FileInfo]::new($moduleMemberPath).Extension
                    } | ConvertTo-Json
                ) `
                -ContentType 'application/json'
        ) | ConvertTo-SecureString -AsPlainText -Force

        Write-Debug -Message "Installing module '$Name'."
        $installParameters = @{
            Name = $Name
            Repository = $repositoryName
            Credential = New-Object System.Management.Automation.PSCredential($Username, $githubPAT)
        }
        if ($Version) { $installParameters.Version = $Version }
        Install-PSResource @installParameters
    } finally {
        Write-Debug -Message "Unregistering '$GithubPackageUri'."
        Unregister-PSResourceRepository -Name $repositoryName
    }
}

