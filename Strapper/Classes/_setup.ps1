$StrapperSession = [pscustomobject]@{
    LogPath = $null
    ErrorPath = $null
    WorkingPath = $null
    ScriptTitle = $null
    IsLoaded = $true
    IsElevated = $false
    LogsToDB = $true
    LogTable = $null
    DBPath = $null
    Platform = [System.Environment]::OSVersion.Platform
}

if ($MyInvocation.PSCommandPath) {
    $scriptObject = Get-Item -Path $MyInvocation.PSCommandPath
    $StrapperSession.WorkingPath = $($scriptObject.DirectoryName)
    $StrapperSession.LogPath = Join-Path $StrapperSession.WorkingPath "$($scriptObject.BaseName)-log.txt"
    $StrapperSession.ErrorPath = Join-Path $StrapperSession.WorkingPath "$($scriptObject.BaseName)-error.txt"
    $StrapperSession.ScriptTitle = $scriptObject.BaseName
    $StrapperSession.LogTable = "$($scriptObject.BaseName)_log"
} else {
    $StrapperSession.WorkingPath = (Get-Location).Path
    $currentDate = (Get-Date).ToString('yyyyMMdd')
    $StrapperSession.LogPath = Join-Path $StrapperSession.WorkingPath "$currentDate-log.txt"
    $StrapperSession.ErrorPath = Join-Path $StrapperSession.WorkingPath "$currentDate-error.txt"
    $StrapperSession.ScriptTitle = $currentDate
    $StrapperSession.LogTable = "$($currentDate)_log"
}

if ($StrapperSession.Platform -eq 'Win32NT') {
    $StrapperSession.IsElevated = (
        New-Object `
            -TypeName Security.Principal.WindowsPrincipal `
            -ArgumentList ([Security.Principal.WindowsIdentity]::GetCurrent())
    ).IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)
} else {
    $StrapperSession.IsElevated = $(id -u) -eq 0
}

#region Security helpers
# These functions are private to the module. They are defined in this file, and not in files of their own,
# because the initialization code at the bottom of this file runs during import, before any function from
# another file exists.

# Principals that already control the machine. Only these may own or write to the elevated data directory.
$script:StrapperTrustedSids = @(
    'S-1-5-18'                                                       # NT AUTHORITY\SYSTEM
    'S-1-5-32-544'                                                   # BUILTIN\Administrators
    'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464' # NT SERVICE\TrustedInstaller
)

# Broad groups that Strapper 1.5.0 - 1.7.2.3 granted write access to.
$script:StrapperBroadGroupSids = @(
    'S-1-1-0'      # Everyone
    'S-1-5-32-545' # BUILTIN\Users
    'S-1-5-11'     # NT AUTHORITY\Authenticated Users
)

# Any right that lets a principal change, replace or re-permission an item.
# The last two values are GENERIC_ALL and GENERIC_WRITE, which appear in inherit-only entries.
$script:StrapperWriteRights = [int][System.Security.AccessControl.FileSystemRights](
    'WriteData, AppendData, WriteExtendedAttributes, DeleteSubdirectoriesAndFiles, ' +
    'WriteAttributes, Delete, ChangePermissions, TakeOwnership'
) -bor 0x10000000 -bor 0x40000000

function Get-StrapperItemSecurity {
    <#
    .SYNOPSIS
        Reads the owner and access rules of a file or directory. Works on Windows PowerShell and PowerShell 7.
    #>
    [CmdletBinding()]
    [OutputType([System.Security.AccessControl.FileSystemSecurity])]
    param ([Parameter(Mandatory)][string]$Path)
    $sections = [System.Security.AccessControl.AccessControlSections]'Access, Owner'
    if ([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::Directory) {
        return [System.Security.AccessControl.DirectorySecurity]::new($Path, $sections)
    }
    return [System.Security.AccessControl.FileSecurity]::new($Path, $sections)
}

function Set-StrapperItemSecurity {
    <#
    .SYNOPSIS
        Writes the modified sections of a security descriptor back to a file or directory.
    #>
    [CmdletBinding()]
    [OutputType([System.Void])]
    param (
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][System.Security.AccessControl.FileSystemSecurity]$Security
    )
    if ($Security -is [System.Security.AccessControl.DirectorySecurity]) {
        $item = [System.IO.DirectoryInfo]::new($Path)
    } else {
        $item = [System.IO.FileInfo]::new($Path)
    }
    if ($item.PSObject.Methods['SetAccessControl']) {
        # .NET Framework
        $item.SetAccessControl($Security)
    } else {
        # .NET (Core)
        [System.IO.FileSystemAclExtensions]::SetAccessControl($item, $Security)
    }
}

function Get-StrapperUntrustedWriteRule {
    <#
    .SYNOPSIS
        Returns the allow rules on an item that give write-type access to a principal outside the trusted list.
    #>
    [CmdletBinding()]
    [OutputType([System.Security.AccessControl.FileSystemAccessRule])]
    param (
        [Parameter(Mandatory)][System.Security.AccessControl.FileSystemSecurity]$Security,
        [Parameter(Mandatory)][string[]]$TrustedSid,
        [Parameter()][switch]$ExplicitOnly
    )
    $rules = $Security.GetAccessRules($true, (-not $ExplicitOnly), [System.Security.Principal.SecurityIdentifier])
    foreach ($rule in $rules) {
        if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
        if ($TrustedSid -contains $rule.IdentityReference.Value) { continue }
        if (([int]$rule.FileSystemRights -band $script:StrapperWriteRights) -eq 0) { continue }
        $rule
    }
}

function Test-StrapperDirectoryTrusted {
    <#
    .SYNOPSIS
        Tests that a path is a real directory that only trusted principals own and can write to.
    #>
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param (
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$TrustedSid
    )
    try {
        $attributes = [System.IO.File]::GetAttributes($Path)
        if (-not ($attributes -band [System.IO.FileAttributes]::Directory)) { return $false }
        if ($attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
        $security = Get-StrapperItemSecurity -Path $Path
        $owner = $security.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
        if ($TrustedSid -notcontains $owner) { return $false }
        return @(Get-StrapperUntrustedWriteRule -Security $security -TrustedSid $TrustedSid).Count -eq 0
    } catch {
        return $false
    }
}

function New-StrapperProtectedDirectory {
    <#
    .SYNOPSIS
        Creates a directory whose access list is applied at creation and does not inherit from its parent.
    .DESCRIPTION
        The access list is passed to the create call itself, so there is no moment at which the directory exists
        with the looser permissions of its parent.
    #>
    [CmdletBinding()]
    [OutputType([System.Void])]
    param (
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$FullControlSid
    )
    $security = [System.Security.AccessControl.DirectorySecurity]::new()
    $security.SetAccessRuleProtection($true, $false)
    $inheritance = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    foreach ($sid in ($FullControlSid | Select-Object -Unique)) {
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            [System.Security.Principal.SecurityIdentifier]::new($sid),
            [System.Security.AccessControl.FileSystemRights]::FullControl,
            $inheritance,
            [System.Security.AccessControl.PropagationFlags]::None,
            [System.Security.AccessControl.AccessControlType]::Allow
        )
        $security.AddAccessRule($rule)
    }
    if ($StrapperSession.IsElevated) {
        $security.SetOwner([System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
    }
    $aclExtensions = 'System.IO.FileSystemAclExtensions' -as [type]
    if ($aclExtensions -and $aclExtensions.GetMethod('CreateDirectory')) {
        # .NET (Core)
        $aclExtensions::CreateDirectory($security, $Path) | Out-Null
    } else {
        # .NET Framework
        [System.IO.Directory]::CreateDirectory($Path, $security) | Out-Null
    }
}

function Initialize-StrapperProtectedDirectory {
    <#
    .SYNOPSIS
        Makes sure a directory exists that only SYSTEM and Administrators can write to. Returns $false if it cannot.
    .DESCRIPTION
        Standard users are allowed to create folders under %ProgramData%, so a folder that is already there may
        have been planted. A folder that is a link, has an untrusted owner, or lets an untrusted principal write is
        never adopted: a link is removed, anything else is renamed aside, and a fresh folder is created.
    #>
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param (
        [Parameter(Mandatory)][string]$Path,
        [Parameter()][string[]]$TrustedSid = $script:StrapperTrustedSids,
        [Parameter()][string[]]$FullControlSid = @('S-1-5-18', 'S-1-5-32-544')
    )
    try {
        foreach ($attempt in 1..2) {
            if (-not (Test-Path -LiteralPath $Path)) {
                New-StrapperProtectedDirectory -Path $Path -FullControlSid $FullControlSid
            }
            if (Test-StrapperDirectoryTrusted -Path $Path -TrustedSid $TrustedSid) {
                return $true
            }
            $attributes = [System.IO.File]::GetAttributes($Path)
            $isDirectory = [bool]($attributes -band [System.IO.FileAttributes]::Directory)
            if ($isDirectory -and ($attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                # Removes the link itself. The link target is not touched.
                [System.IO.Directory]::Delete($Path)
            } else {
                # A single rename. Never delete recursively inside a folder an untrusted user controls.
                $quarantineName = '{0}.untrusted-{1}' -f (Split-Path -Path $Path -Leaf), [guid]::NewGuid().ToString('N')
                Rename-Item -LiteralPath $Path -NewName $quarantineName -ErrorAction Stop
                Write-Warning -Message "Strapper found '$Path' with unsafe ownership or permissions and renamed it to '$quarantineName'."
            }
        }
        return $false
    } catch {
        Write-Verbose -Message "Failed to prepare protected directory '$Path': $($_.Exception.Message)"
        return $false
    }
}

function Get-StrapperDataPath {
    <#
    .SYNOPSIS
        Returns the directory Strapper keeps its database in for the current security context.
    .DESCRIPTION
        Elevated sessions share one machine-wide directory that standard users cannot write to.
        Every other session uses a directory inside that user's own profile.
        The database is never kept in the module directory.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param ()
    if ($StrapperSession.Platform -eq 'Win32NT') {
        if ($StrapperSession.IsElevated) {
            return Join-Path -Path ([System.Environment]::GetFolderPath('CommonApplicationData')) -ChildPath 'Strapper'
        }
        $basePath = [System.Environment]::GetFolderPath('LocalApplicationData')
        if (-not $basePath) { $basePath = [System.IO.Path]::GetTempPath() }
        return Join-Path -Path $basePath -ChildPath 'Strapper'
    }
    if ($StrapperSession.IsElevated) {
        if ($IsMacOS) { return '/Library/Application Support/Strapper' }
        return '/var/lib/strapper'
    }
    $basePath = [System.Environment]::GetFolderPath('LocalApplicationData')
    if (-not $basePath) { $basePath = [System.IO.Path]::GetTempPath() }
    if ($IsMacOS) { return Join-Path -Path $basePath -ChildPath 'Strapper' }
    return Join-Path -Path $basePath -ChildPath 'strapper'
}

function Initialize-StrapperDataPath {
    <#
    .SYNOPSIS
        Creates the data directory with permissions suited to the current context. Returns $false if it cannot.
    #>
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param ([Parameter(Mandatory)][string]$Path)
    if ($StrapperSession.Platform -eq 'Win32NT') {
        if ($StrapperSession.IsElevated) {
            return Initialize-StrapperProtectedDirectory -Path $Path
        }
        # A user's own profile is already private to that user.
        New-Item -Path $Path -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
        return Test-Path -LiteralPath $Path -PathType Container
    }
    New-Item -Path $Path -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $false }
    chmod 700 $Path
    return $true
}

function New-StrapperStagingDirectory {
    <#
    .SYNOPSIS
        Creates a private, randomly named directory for files that will be verified and then run.
    .DESCRIPTION
        When running as SYSTEM the temp directory is C:\Windows\Temp, which standard users can create files in.
        Downloading to a predictable name there lets another user plant or swap the file before it runs.
        This directory has an unguessable name and, on Windows, an access list applied at creation that admits
        only SYSTEM, Administrators and the current user.
    .OUTPUTS
        [string] - The full path of the new directory.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param ()
    $path = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('Strapper-{0}' -f [guid]::NewGuid().ToString('N'))
    if ($StrapperSession.Platform -eq 'Win32NT') {
        $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $allowedSids = @('S-1-5-18', 'S-1-5-32-544', $currentUserSid)
        New-StrapperProtectedDirectory -Path $path -FullControlSid $allowedSids
        if (-not (Test-StrapperDirectoryTrusted -Path $path -TrustedSid ($script:StrapperTrustedSids + $currentUserSid))) {
            throw "Failed to create a private staging directory at '$path'."
            # Reached only if the caller's error preference swallowed the throw. Never hand back an unverified path.
            return
        }
    } else {
        New-Item -Path $path -ItemType Directory -ErrorAction Stop | Out-Null
        chmod 700 $path
    }
    return $path
}

function Initialize-StrapperPSResourceGet {
    <#
    .SYNOPSIS
        Makes sure the *-PSResource commands are available, installing one exact, known version if they are not.
    .DESCRIPTION
        Earlier versions installed whatever prerelease of PowerShellGet was newest that day. Installing a fixed
        version means a new release of that module cannot change what runs here until this number is changed.
    #>
    [CmdletBinding()]
    [OutputType([System.Void])]
    param ([Parameter()][string]$RequiredVersion = '1.3.1')
    if (Get-Command -Name Install-PSResource -ErrorAction SilentlyContinue) {
        return
    }
    Write-Debug -Message "Installing Microsoft.PowerShell.PSResourceGet $RequiredVersion"
    Install-Module -Name Microsoft.PowerShell.PSResourceGet -RequiredVersion $RequiredVersion -Force -ErrorAction Stop
    Import-Module -Name Microsoft.PowerShell.PSResourceGet -RequiredVersion $RequiredVersion -ErrorAction Stop
}

function Get-StrapperTreeItem {
    <#
    .SYNOPSIS
        Returns a directory and everything beneath it, without ever following a link or junction.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param ([Parameter(Mandatory)][string]$Path)
    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push($Path)
    while ($pending.Count -gt 0) {
        $current = $pending.Pop()
        $current
        try {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($current)) {
                $attributes = [System.IO.File]::GetAttributes($entry)
                if ($attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
                if ($attributes -band [System.IO.FileAttributes]::Directory) {
                    $pending.Push($entry)
                } else {
                    $entry
                }
            }
        } catch {
            Write-Verbose -Message "Failed to enumerate '$current': $($_.Exception.Message)"
        }
    }
}

function Remove-StrapperBroadWriteAccess {
    <#
    .SYNOPSIS
        Removes explicit write grants to Everyone, Users and Authenticated Users from one item.
    .OUTPUTS
        [bool] - $true if a grant was removed.
    #>
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param ([Parameter(Mandatory)][string]$Path)
    $security = Get-StrapperItemSecurity -Path $Path
    $removed = $false
    foreach ($rule in @(Get-StrapperUntrustedWriteRule -Security $security -TrustedSid $script:StrapperTrustedSids -ExplicitOnly)) {
        if ($script:StrapperBroadGroupSids -notcontains $rule.IdentityReference.Value) { continue }
        $security.RemoveAccessRuleSpecific($rule)
        $removed = $true
    }
    if ($removed) {
        Set-StrapperItemSecurity -Path $Path -Security $security
    }
    return $removed
}

function Get-StrapperInstalledModulePath {
    <#
    .SYNOPSIS
        Returns every Strapper module directory installed for all users, plus the siblings of the loaded one.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param ()
    $roots = [System.Collections.Generic.List[string]]::new()
    if ($StrapperSession.Platform -eq 'Win32NT') {
        foreach ($programFiles in $env:ProgramFiles, ${env:ProgramFiles(x86)}) {
            if (-not $programFiles) { continue }
            $roots.Add((Join-Path -Path $programFiles -ChildPath 'WindowsPowerShell\Modules\Strapper'))
            $roots.Add((Join-Path -Path $programFiles -ChildPath 'PowerShell\Modules\Strapper'))
        }
    } else {
        $roots.Add('/usr/local/share/powershell/Modules/Strapper')
    }
    if ($PSScriptRoot) {
        $parent = Split-Path -Path $PSScriptRoot -Parent
        if ((Split-Path -Path $PSScriptRoot -Leaf) -eq 'Strapper') {
            $roots.Add($PSScriptRoot)
        } elseif ($parent -and (Split-Path -Path $parent -Leaf) -eq 'Strapper') {
            $roots.Add($parent)
        }
    }
    $modulePaths = foreach ($root in ($roots | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        if (Test-Path -LiteralPath (Join-Path -Path $root -ChildPath 'Strapper.psd1')) { $root }
        foreach ($child in [System.IO.Directory]::GetDirectories($root)) {
            if ([System.IO.File]::GetAttributes($child) -band [System.IO.FileAttributes]::ReparsePoint) { continue }
            if ((Split-Path -Path $child -Leaf) -as [version]) { $child }
        }
    }
    $modulePaths | Select-Object -Unique
}

function Repair-StrapperModulePath {
    <#
    .SYNOPSIS
        Undoes what Strapper 1.5.0 - 1.7.2.3 left in a module directory: the old database and the open permissions.
    .DESCRIPTION
        Deletes the old database files, which any user could write to and which are therefore not migrated.
        On Windows, removes explicit write grants to Everyone, Users and Authenticated Users from the directory tree.

        This closes the hole. It cannot tell whether a file was changed while the hole was open, so a warning
        is written when a grant is removed from a directory.
    .OUTPUTS
        [bool] - $true if anything was changed.
    #>
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param ([Parameter(Mandatory)][string]$Path)
    $changed = $false
    $directoryWasOpen = $false
    if ($StrapperSession.Platform -eq 'Win32NT') {
        # Permissions first, so nothing can be put back while the database files are being removed.
        foreach ($item in @(Get-StrapperTreeItem -Path $Path)) {
            try {
                if (Remove-StrapperBroadWriteAccess -Path $item) {
                    $changed = $true
                    if ([System.IO.File]::GetAttributes($item) -band [System.IO.FileAttributes]::Directory) {
                        $directoryWasOpen = $true
                    }
                }
            } catch {
                Write-Verbose -Message "Failed to repair permissions on '$item': $($_.Exception.Message)"
            }
        }
    }
    foreach ($name in 'Strapper.db', 'Strapper.db-journal', 'Strapper.db-wal', 'Strapper.db-shm') {
        $legacyFile = Join-Path -Path $Path -ChildPath $name
        if (-not (Test-Path -LiteralPath $legacyFile -PathType Leaf)) { continue }
        try {
            [System.IO.File]::Delete($legacyFile)
            $changed = $true
        } catch {
            Write-Verbose -Message "Failed to remove '$legacyFile': $($_.Exception.Message)"
        }
    }
    if ($directoryWasOpen) {
        Write-Warning -Message (
            "Strapper removed write access for non-administrators from '$Path', which an earlier version had granted. " +
            'Files in that directory could have been changed by any user while it was open. Remove that directory.'
        )
    }
    return $changed
}
#endregion

#region Initialization
try {
    $strapperDataPath = Get-StrapperDataPath
    if (Initialize-StrapperDataPath -Path $strapperDataPath) {
        $StrapperSession.DBPath = Join-Path -Path $strapperDataPath -ChildPath 'Strapper.db'
        if (!(Test-Path -LiteralPath $StrapperSession.DBPath)) {
            [System.Data.SQLite.SQLiteConnection]::CreateFile($StrapperSession.DBPath)
        }
        if ($StrapperSession.Platform -ne 'Win32NT') {
            chmod 600 $StrapperSession.DBPath
        }
    } else {
        throw "'$strapperDataPath' could not be created with safe ownership and permissions."
    }
} catch {
    $StrapperSession.DBPath = $null
    $StrapperSession.LogsToDB = $false
    Write-Warning -Message "Strapper database logging is disabled for this session: $($_.Exception.Message)"
}

if ($StrapperSession.IsElevated) {
    try {
        foreach ($strapperModulePath in @(Get-StrapperInstalledModulePath)) {
            Repair-StrapperModulePath -Path $strapperModulePath | Out-Null
        }
    } catch {
        Write-Verbose -Message "Failed to repair earlier Strapper installations: $($_.Exception.Message)"
    }
}
#endregion

Export-ModuleMember -Variable StrapperSession
