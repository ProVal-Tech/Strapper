<#
.SYNOPSIS
    Removes Strapper installations that a standard user could have modified, and cleans up the rest.
.DESCRIPTION
    Strapper 1.7.2.0 through 1.7.2.3 granted the BUILTIN Users group modify access to the module directory.
    Strapper 1.5.0 through 1.7.2.3 granted Everyone full control of Strapper.db inside the module directory.
    Because scheduled automation imports the module as SYSTEM, a standard user could change the module and have
    that change run as SYSTEM.

    Upgrading closes the hole but cannot prove that a directory was not changed while it was open. This script is
    the remediation for machines that already have an affected version. It does not import Strapper, so it is safe
    to run on a machine where the installed module is not trusted.

    For every installed Strapper version it:
      1. Removes explicit write grants to Everyone, Users and Authenticated Users.
      2. Deletes the old Strapper.db files from the module directory. They are not migrated.
      3. Deletes the whole version directory when it cannot be trusted. A directory cannot be trusted when it is
         version 1.7.2.x, when it had an open permission, when it holds a file owned by a non-administrator, or
         when the signature on Strapper.psm1 no longer matches the file.

    Run this elevated, from your RMM, on every machine that has had Strapper installed.
.PARAMETER ModuleRoot
    One or more 'Strapper' module folders to process, each holding one folder per version.
    Defaults to the all-users module locations for Windows PowerShell and PowerShell 7.
.PARAMETER FixedVersion
    The first Strapper version that does not open these permissions.
.PARAMETER RemoveAllOlder
    Delete every version below FixedVersion, not only the ones that cannot be trusted.
.PARAMETER InstallVersion
    After cleaning up, install exactly this version of Strapper from the PowerShell Gallery for all users.
    Must be FixedVersion or later.
.EXAMPLE
    PS C:\> .\Repair-StrapperInstallation.ps1 -WhatIf
    Shows what would be removed or repaired without changing anything.
.EXAMPLE
    PS C:\> .\Repair-StrapperInstallation.ps1 -RemoveAllOlder -InstallVersion 1.8.0
    Removes every Strapper version below 1.8.0 and installs 1.8.0.
.OUTPUTS
    One object per Strapper version directory, describing what was found and what was done.
#>
[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter()][string[]]$ModuleRoot,
    [Parameter()][version]$FixedVersion = '1.8.0',
    [Parameter()][switch]$RemoveAllOlder,
    [Parameter()][version]$InstallVersion
)

#region constants
$AdministratorsSid = 'S-1-5-32-544'
$SystemSid = 'S-1-5-18'
$TrustedSids = @(
    $SystemSid
    $AdministratorsSid
    'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464' # NT SERVICE\TrustedInstaller
)
$BroadGroupSids = @(
    'S-1-1-0'      # Everyone
    'S-1-5-32-545' # BUILTIN\Users
    'S-1-5-11'     # NT AUTHORITY\Authenticated Users
)
# The last two values are GENERIC_ALL and GENERIC_WRITE, which appear in inherit-only entries.
$WriteRights = [int][System.Security.AccessControl.FileSystemRights](
    'WriteData, AppendData, WriteExtendedAttributes, DeleteSubdirectoriesAndFiles, ' +
    'WriteAttributes, Delete, ChangePermissions, TakeOwnership'
) -bor 0x10000000 -bor 0x40000000
$LegacyDatabaseNames = 'Strapper.db', 'Strapper.db-journal', 'Strapper.db-wal', 'Strapper.db-shm'
#endregion

#region functions
function Test-IsDirectory {
    param ([Parameter(Mandatory)][string]$Path)
    return [bool]([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::Directory)
}

function Test-IsReparsePoint {
    param ([Parameter(Mandatory)][string]$Path)
    return [bool]([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::ReparsePoint)
}

function Get-ItemSecurity {
    param ([Parameter(Mandatory)][string]$Path)
    $sections = [System.Security.AccessControl.AccessControlSections]'Access, Owner'
    if (Test-IsDirectory -Path $Path) {
        return [System.Security.AccessControl.DirectorySecurity]::new($Path, $sections)
    }
    return [System.Security.AccessControl.FileSecurity]::new($Path, $sections)
}

function Set-ItemSecurity {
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
        $item.SetAccessControl($Security)
    } else {
        [System.IO.FileSystemAclExtensions]::SetAccessControl($item, $Security)
    }
}

function Get-TreeItem {
    <#
    .SYNOPSIS
        Returns a directory and everything beneath it, without ever following a link or junction.
    #>
    param ([Parameter(Mandatory)][string]$Path)
    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push($Path)
    while ($pending.Count -gt 0) {
        $current = $pending.Pop()
        $current
        try {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($current)) {
                if (Test-IsReparsePoint -Path $entry) { continue }
                if (Test-IsDirectory -Path $entry) { $pending.Push($entry) } else { $entry }
            }
        } catch {
            Write-Verbose -Message "Failed to enumerate '$current': $($_.Exception.Message)"
        }
    }
}

function Get-BroadWriteRule {
    <#
    .SYNOPSIS
        Returns the explicit allow rules that give Everyone, Users or Authenticated Users write-type access.
    #>
    param ([Parameter(Mandatory)][System.Security.AccessControl.FileSystemSecurity]$Security)
    foreach ($rule in $Security.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
        if ($BroadGroupSids -notcontains $rule.IdentityReference.Value) { continue }
        if (([int]$rule.FileSystemRights -band $WriteRights) -eq 0) { continue }
        $rule
    }
}

function Remove-BroadWriteAccess {
    <#
    .SYNOPSIS
        Removes explicit write grants to Everyone, Users and Authenticated Users from one item.
    .OUTPUTS
        [bool] - $true if a grant was found.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param ([Parameter(Mandatory)][string]$Path)
    $security = Get-ItemSecurity -Path $Path
    $rules = @(Get-BroadWriteRule -Security $security)
    if ($rules.Count -eq 0) { return $false }
    if ($PSCmdlet.ShouldProcess($Path, 'Remove write access for Everyone, Users and Authenticated Users')) {
        foreach ($rule in $rules) { $security.RemoveAccessRuleSpecific($rule) }
        Set-ItemSecurity -Path $Path -Security $security
    }
    return $true
}

function Lock-Directory {
    <#
    .SYNOPSIS
        Gives a directory to its new owner and replaces its access list so only the named principals have access.
    .DESCRIPTION
        Only call this on a directory whose parent is already locked and which has been checked, after that lock,
        to not be a link. Under those conditions the directory cannot be swapped for a link to somewhere else.
    #>
    param (
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$OwnerSid,
        [Parameter(Mandatory)][string[]]$FullControlSid
    )
    $owner = [System.Security.Principal.SecurityIdentifier]::new($OwnerSid)
    try {
        $ownerOnly = [System.Security.AccessControl.DirectorySecurity]::new()
        $ownerOnly.SetOwner($owner)
        Set-ItemSecurity -Path $Path -Security $ownerOnly
    } catch {
        # The access list may not let Administrators change the owner. takeown.exe uses the take-ownership privilege.
        $takeown = Join-Path -Path $env:SystemRoot -ChildPath 'System32\takeown.exe'
        & $takeown /F $Path /A 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw }
    }
    $security = [System.Security.AccessControl.DirectorySecurity]::new()
    $security.SetAccessRuleProtection($true, $false)
    foreach ($sid in ($FullControlSid | Select-Object -Unique)) {
        $security.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
                [System.Security.Principal.SecurityIdentifier]::new($sid),
                [System.Security.AccessControl.FileSystemRights]::FullControl,
                [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit',
                [System.Security.AccessControl.PropagationFlags]::None,
                [System.Security.AccessControl.AccessControlType]::Allow
            ))
    }
    Set-ItemSecurity -Path $Path -Security $security
}

function Remove-TreeSafely {
    <#
    .SYNOPSIS
        Deletes a directory tree that an untrusted user may control, without following links out of it.
    .DESCRIPTION
        A plain recursive delete run as SYSTEM can be steered into deleting other files by swapping a folder for a
        junction part-way through. To prevent that, each directory is locked to administrators before its children
        are looked at. Once a directory is locked its entries can no longer be swapped, so a child that is seen to
        be a real directory stays one. Links are removed without being followed.

        The caller must make sure the parent of Path is not writable by untrusted users.
    #>
    param (
        [Parameter(Mandatory)][string]$Path,
        [Parameter()][string]$OwnerSid = $AdministratorsSid,
        [Parameter()][string[]]$FullControlSid = @($SystemSid, $AdministratorsSid)
    )
    if (Test-IsReparsePoint -Path $Path) {
        [System.IO.Directory]::Delete($Path)
        return
    }
    Lock-Directory -Path $Path -OwnerSid $OwnerSid -FullControlSid $FullControlSid
    foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($Path)) {
        if (Test-IsDirectory -Path $entry) {
            Remove-TreeSafely -Path $entry -OwnerSid $OwnerSid -FullControlSid $FullControlSid
        } else {
            $attributes = [System.IO.File]::GetAttributes($entry)
            if ($attributes -band [System.IO.FileAttributes]::ReadOnly) {
                [System.IO.File]::SetAttributes($entry, [System.IO.FileAttributes]::Normal)
            }
            [System.IO.File]::Delete($entry)
        }
    }
    # Not recursive: this fails, as it should, if anything was added after the directory was locked.
    [System.IO.Directory]::Delete($Path)
}

function Get-StrapperVersionDirectory {
    <#
    .SYNOPSIS
        Returns the version directories found under the given 'Strapper' module folders.
    #>
    param ([Parameter(Mandatory)][string[]]$Root)
    foreach ($rootPath in ($Root | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $rootPath -PathType Container)) { continue }
        if (Test-IsReparsePoint -Path $rootPath) {
            Write-Warning -Message "Skipping '$rootPath' because it is a link."
            continue
        }
        foreach ($child in [System.IO.Directory]::GetDirectories($rootPath)) {
            $version = (Split-Path -Path $child -Leaf) -as [version]
            if (-not $version) { continue }
            [pscustomobject]@{ Path = $child; Version = $version; Root = $rootPath }
        }
    }
}

function Get-UntrustedOwnerItem {
    <#
    .SYNOPSIS
        Returns the items in a tree whose owner is not SYSTEM, Administrators or TrustedInstaller.
    #>
    param (
        [Parameter(Mandatory)][string]$Path,
        [Parameter()][string[]]$TrustedSid = $TrustedSids
    )
    foreach ($item in @(Get-TreeItem -Path $Path)) {
        try {
            $owner = (Get-ItemSecurity -Path $item).GetOwner([System.Security.Principal.SecurityIdentifier]).Value
            if ($TrustedSid -notcontains $owner) { $item }
        } catch {
            # An item whose owner cannot be read is not trusted.
            $item
        }
    }
}

function Repair-StrapperVersionDirectory {
    <#
    .SYNOPSIS
        Inspects one Strapper version directory, then removes or repairs it.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param (
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][version]$Version,
        [Parameter(Mandatory)][version]$FixedVersion,
        [Parameter()][switch]$RemoveAllOlder,
        [Parameter()][string[]]$TrustedSid = $TrustedSids,
        [Parameter()][string]$OwnerSid = $AdministratorsSid,
        [Parameter()][string[]]$FullControlSid = @($SystemSid, $AdministratorsSid)
    )
    $result = [pscustomobject]@{
        Path = $Path
        Version = $Version
        HadOpenPermissions = $false
        UntrustedOwnerCount = 0
        SignatureStatus = $null
        HadLegacyDatabase = $false
        Reasons = @()
        Action = 'Unchanged'
        Detail = $null
    }
    $reasons = [System.Collections.Generic.List[string]]::new()
    try {
        if (Test-IsReparsePoint -Path $Path) {
            $reasons.Add('The version directory is a link')
        } else {
            # 1. Close the directory before looking at what is in it.
            foreach ($item in @(Get-TreeItem -Path $Path)) {
                if (Remove-BroadWriteAccess -Path $item) { $result.HadOpenPermissions = $true }
            }
            if ($result.HadOpenPermissions) { $reasons.Add('Non-administrators had write access') }

            # 2. Look for signs that it cannot be trusted.
            $untrustedOwned = @(Get-UntrustedOwnerItem -Path $Path -TrustedSid $TrustedSid)
            $result.UntrustedOwnerCount = $untrustedOwned.Count
            if ($untrustedOwned.Count -gt 0) { $reasons.Add("$($untrustedOwned.Count) item(s) are owned by a non-administrator") }

            $rootModule = Join-Path -Path $Path -ChildPath 'Strapper.psm1'
            if (Test-Path -LiteralPath $rootModule -PathType Leaf) {
                $result.SignatureStatus = (Get-AuthenticodeSignature -LiteralPath $rootModule).Status.ToString()
                if ($result.SignatureStatus -eq 'HashMismatch') { $reasons.Add('Strapper.psm1 was changed after it was signed') }
            }

            if ($Version.Major -eq 1 -and $Version.Minor -eq 7 -and $Version.Build -eq 2) {
                $reasons.Add('Version 1.7.2.x opens the module directory to all users')
            }
            if ($RemoveAllOlder -and $Version -lt $FixedVersion) {
                $reasons.Add("Older than $FixedVersion")
            }

            # 3. The old database is never kept.
            foreach ($name in $LegacyDatabaseNames) {
                $legacyFile = Join-Path -Path $Path -ChildPath $name
                if (-not (Test-Path -LiteralPath $legacyFile -PathType Leaf)) { continue }
                $result.HadLegacyDatabase = $true
                if ($reasons.Count -eq 0 -and $PSCmdlet.ShouldProcess($legacyFile, 'Delete legacy Strapper database')) {
                    [System.IO.File]::Delete($legacyFile)
                }
            }
        }

        $result.Reasons = $reasons.ToArray()
        if ($reasons.Count -gt 0) {
            if ($PSCmdlet.ShouldProcess($Path, 'Delete untrusted Strapper version directory')) {
                Remove-TreeSafely -Path $Path -OwnerSid $OwnerSid -FullControlSid $FullControlSid
                $result.Action = 'Removed'
            } else {
                $result.Action = 'WouldRemove'
            }
        } elseif ($result.HadLegacyDatabase) {
            $result.Action = if ($WhatIfPreference) { 'WouldRepair' } else { 'Repaired' }
        }
    } catch {
        $result.Reasons = $reasons.ToArray()
        $result.Action = 'Failed'
        $result.Detail = $_.Exception.Message
        if (Test-Path -LiteralPath $Path) {
            $result.Detail += ' The directory is still present. A file in it may be in use; run this again after a restart.'
        }
    }
    return $result
}
#endregion

# Allows the functions above to be loaded for testing without running anything.
if ($MyInvocation.InvocationName -eq '.') { return }

#region main
if ([System.Environment]::OSVersion.Platform -ne 'Win32NT') {
    throw 'This script only supports Windows.'
}
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
    throw 'This script must be run elevated.'
}
if ($InstallVersion -and $InstallVersion -lt $FixedVersion) {
    throw "InstallVersion must be $FixedVersion or later."
}

if (-not $ModuleRoot) {
    $ModuleRoot = foreach ($programFiles in $env:ProgramFiles, ${env:ProgramFiles(x86)}) {
        if (-not $programFiles) { continue }
        Join-Path -Path $programFiles -ChildPath 'WindowsPowerShell\Modules\Strapper'
        Join-Path -Path $programFiles -ChildPath 'PowerShell\Modules\Strapper'
    }
}

foreach ($rootPath in ($ModuleRoot | Select-Object -Unique)) {
    if (-not (Test-Path -LiteralPath $rootPath -PathType Container)) { continue }
    # The folder that holds the version directories must itself be closed before anything in it is trusted.
    if (-not (Test-IsReparsePoint -Path $rootPath)) {
        if (Remove-BroadWriteAccess -Path $rootPath) {
            Write-Warning -Message "Removed write access for non-administrators from '$rootPath'."
        }
    }
}

foreach ($directory in @(Get-StrapperVersionDirectory -Root $ModuleRoot)) {
    Repair-StrapperVersionDirectory `
        -Path $directory.Path `
        -Version $directory.Version `
        -FixedVersion $FixedVersion `
        -RemoveAllOlder:$RemoveAllOlder
}

if ($InstallVersion -and $PSCmdlet.ShouldProcess("Strapper $InstallVersion", 'Install from the PowerShell Gallery for all users')) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Install-Module -Name Strapper -RequiredVersion $InstallVersion -Scope AllUsers -Force -ErrorAction Stop
}
#endregion
