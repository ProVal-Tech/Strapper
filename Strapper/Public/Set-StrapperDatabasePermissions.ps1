function Set-StrapperDatabasePermissions {
    <#
    .SYNOPSIS
        Deprecated. Does nothing and will be removed in a future version.
    .DESCRIPTION
        Versions 1.7.2.0 through 1.7.2.3 used this function to grant the BUILTIN Users group modify access to the
        Strapper module directory. That allowed any user to change code that is later run as SYSTEM.

        The Strapper database no longer lives in the module directory, so no permission change is needed.
        Elevated sessions use a directory only SYSTEM and Administrators can write to, and every other session uses
        a directory in that user's own profile. See $StrapperSession.DBPath for the location in use.

        The function is kept so that scripts that still call it do not fail.
    .EXAMPLE
        PS C:\> Set-StrapperDatabasePermissions
    #>
    [CmdletBinding()]
    [OutputType([System.Void])]
    param ()

    Write-Warning -Message 'Set-StrapperDatabasePermissions is deprecated and no longer changes any permissions. Remove the call from your script.'
}
