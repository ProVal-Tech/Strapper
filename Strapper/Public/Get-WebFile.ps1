function Get-WebFile {
    <#
    .SYNOPSIS
        Download a file from the internet.
    .DESCRIPTION
        Downloads a file and, when -Sha256 is given, refuses to keep it unless its hash matches.

        The file is written beside the target under a temporary name and only moved into place once it has been
        downloaded and verified, so a partial or unverified file never appears at the target path.

        Downloads over plain HTTP or FTP can be altered in transit. They are refused unless -Sha256 is given,
        which makes the transport irrelevant, or -AllowInsecure is passed.
    .EXAMPLE
        Get-WebFile -Uri 'https://static.wikia.nocookie.net/vocaloid/images/5/57/Miku_v4_bundle_art.png' -Path 'C:\Temp\miku.png'
        Download the target PNG to 'C:\Temp\miku.png'.
    .EXAMPLE
        Get-WebFile -Uri 'https://static.wikia.nocookie.net/vocaloid/images/5/57/Miku_v4_bundle_art.png' -Path 'C:\Temp\miku.png' -Clobber
        Download the target PNG to 'C:\Temp\miku.png', overwriting it if it exists.
    .EXAMPLE
        $mikuPath = Get-WebFile -Uri 'https://static.wikia.nocookie.net/vocaloid/images/5/57/Miku_v4_bundle_art.png' -Path 'C:\Temp\miku.png' -Clobber -PassThru
        Download the target PNG to 'C:\Temp\miku.png', overwriting it if it exists, and returning the FileInfo object.
    .EXAMPLE
        Get-WebFile -Uri 'https://file.contoso.com/tools/agent.msi' -Path 'C:\Temp\agent.msi' -Sha256 '9F86D081884C7D659A2FEAA0C55AD015A3BF4F1B2B0B822CD15D6C15B0F00A08'
        Download the installer and keep it only if its SHA-256 hash matches.
    .PARAMETER Uri
        The URI to download the target file from.
    .PARAMETER Path
        The local path to save the file to.
    .PARAMETER Clobber
        Allow overwriting of an existing file.
    .PARAMETER Sha256
        The expected SHA-256 hash of the file, as 64 hexadecimal characters. If the downloaded file does not match,
        it is deleted and an error is raised. Always pass this for anything that will be executed.
    .PARAMETER AllowInsecure
        Allow a download over plain HTTP or FTP without a hash to verify it against.
    .PARAMETER PassThru
        Return a FileInfo object representing the downloaded file upon success.
    #>
    [CmdletBinding()]
    [OutputType([System.Void], ParameterSetName="NoPassThru")]
    [OutputType([System.IO.FileInfo], ParameterSetName="PassThru")]
    param (
        [Parameter(Mandatory, ParameterSetName='NoPassThru')]
        [Parameter(Mandatory, ParameterSetName='PassThru')]
        [System.Uri]$Uri,

        [Parameter(Mandatory, ParameterSetName='NoPassThru')]
        [Parameter(Mandatory, ParameterSetName='PassThru')]
        [System.IO.FileInfo]$Path,

        [Parameter(ParameterSetName='NoPassThru')]
        [Parameter(ParameterSetName='PassThru')]
        [switch]$Clobber,

        [Parameter(ParameterSetName='NoPassThru')]
        [Parameter(ParameterSetName='PassThru')]
        [ValidatePattern('^[0-9a-fA-F]{64}$')]
        [string]$Sha256,

        [Parameter(ParameterSetName='NoPassThru')]
        [Parameter(ParameterSetName='PassThru')]
        [switch]$AllowInsecure,

        [Parameter(Mandatory, ParameterSetName='PassThru')]
        [switch]$PassThru
    )
    Write-Debug -Message "URI: $Uri"
    Write-Debug -Message "Target file: $($Path.FullName)"
    if ($Path.Exists -and !$Clobber) {
        Write-Error -Message "The file '$($Path.FullName)' exists. To overwrite this file, pass the -Clobber switch." -ErrorAction Stop
    }
    if ($Uri.IsAbsoluteUri -and $Uri.Scheme -notin 'https', 'file' -and !$Sha256 -and !$AllowInsecure) {
        Write-Error -Message "Refusing to download '$Uri' because '$($Uri.Scheme)' downloads can be altered in transit. Use an https URI, pass -Sha256 to verify the file, or pass -AllowInsecure." -ErrorAction Stop
        # Reached only if the caller's error preference swallowed the error above. Never fall through to the download.
        return
    }
    if ($PSVersionTable.PSEdition -ne 'Core') {
        # Windows PowerShell does not offer TLS 1.2 by default on older systems.
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    }

    $partialPath = '{0}.{1}.partial' -f $Path.FullName, [guid]::NewGuid().ToString('N')
    $webClient = New-Object System.Net.WebClient
    $mismatchedHash = $null
    try {
        Write-Debug -Message 'Starting file download.'
        $webClient.DownloadFile($Uri, $partialPath)

        if ($Sha256) {
            Write-Debug -Message 'Verifying the SHA-256 hash of the downloaded file.'
            $actualHash = (Get-FileHash -LiteralPath $partialPath -Algorithm SHA256).Hash
            if ($actualHash -ne $Sha256) {
                $mismatchedHash = $actualHash
            }
        }
        # The move is inside this condition, and not after an error, so that no error preference can let an
        # unverified file reach the target path.
        if (-not $mismatchedHash) {
            # Replacing the file, instead of writing into an existing one, also replaces its owner and permissions.
            Move-Item -LiteralPath $partialPath -Destination $Path.FullName -Force -ErrorAction Stop
        }
    } finally {
        $webClient.Dispose()
        Remove-Item -LiteralPath $partialPath -Force -ErrorAction SilentlyContinue
    }
    if ($mismatchedHash) {
        Write-Error -Message "The file downloaded from '$Uri' was discarded because its SHA-256 hash '$mismatchedHash' does not match the expected hash '$Sha256'." -ErrorAction Stop
        return
    }

    Write-Debug -Message 'Refreshing FileInfo object.'
    $path.Refresh()

    Write-Debug -Message 'Validating that file was downloaded.'
    if ($path.Exists) {
        Write-Debug -Message "Successfully downloaded '$Uri' to '$($Path.FullName)'"
        Write-Information -MessageData "Successfully downloaded '$Uri' to '$($Path.FullName)'"
        Write-Debug -Message 'Checking if PassThru was set.'
        if ($PassThru) {
            Write-Debug -Message 'PassThru set. Returning object.'
            return $Path
        }
    } else {
        Write-Error -Message "An error occurred and '$Uri' was unable to be downloaded." -ErrorAction Stop
    }
}

