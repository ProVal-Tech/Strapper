function Remove-SQLiteTable {
    <#
    .SYNOPSIS
        Removes a SQLite table from a target connection.
    .EXAMPLE
        Remove-SQLiteTable -Name 'myscript_data' -Connection $Connection
        Drops the table named 'myscript_data' if it exists.
    .PARAMETER Name
        The name of the table to drop.
    .PARAMETER Connection
        The connection to drop the table from.
    .OUTPUTS
        [int] - Should always return -1 if the table was successfully dropped.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param (
        [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9\-_]+$')][string]$Name,
        [Parameter(Mandatory)][System.Data.SQLite.SQLiteConnection]$Connection
    )
    $dropCommand = $Connection.CreateCommand()
    try {
        $dropCommand.CommandText = "DROP TABLE IF EXISTS '$Name';"
        $rowsAffected = $dropCommand.ExecuteNonQuery()
    } finally {
        # A command that is not disposed keeps the database file open after its connection is closed.
        $dropCommand.Dispose()
    }
    Write-Verbose -Message "Affected row count: $rowsAffected"
    return $rowsAffected
}

