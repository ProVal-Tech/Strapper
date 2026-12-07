BeforeDiscovery {
    $onWindows = [System.Environment]::OSVersion.Platform -eq 'Win32NT'
    # Windows PowerShell's Test-FileCatalog opens each file exclusively, so it cannot read the SQLite library
    # that the module under test has loaded. PowerShell 7 can.
    $canTestCatalog = $onWindows -and $PSVersionTable.PSEdition -eq 'Core'
}

BeforeAll {
    $strapperModuleManifest = Get-ChildItem -Path "$PSScriptRoot/Output/Strapper" -Recurse -File -Filter 'Strapper.psd1' | Select-Object -First 1
    # -Force so that a copy left loaded by an earlier run does not hide the import-time behaviour under test.
    Import-Module -Name $strapperModuleManifest.FullName -Force
    $moduleBase = $strapperModuleManifest.DirectoryName

    # Where Strapper put its database on import, captured before the tests point it somewhere else.
    $defaultDBPath = $StrapperSession.DBPath

    # Everything the tests write goes to the test drive. Nothing is written to the build output, the repository,
    # or the real Strapper database of the account running the tests.
    $testDBPath = Join-Path $TestDrive 'Strapper.db'
    [System.Data.SQLite.SQLiteConnection]::CreateFile($testDBPath)
    $StrapperSession.DBPath = $testDBPath
    $StrapperSession.LogTable = 'Strapper_Tests'
    $StrapperSession.LogPath = Join-Path $TestDrive 'Strapper.Tests-log.txt'
    $StrapperSession.ErrorPath = Join-Path $TestDrive 'Strapper.Tests-error.txt'

    $currentUserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $broadGroupSids = 'S-1-1-0', 'S-1-5-32-545', 'S-1-5-11'
    $writeRights = [int][System.Security.AccessControl.FileSystemRights](
        'WriteData, AppendData, WriteExtendedAttributes, DeleteSubdirectoriesAndFiles, ' +
        'WriteAttributes, Delete, ChangePermissions, TakeOwnership'
    ) -bor 0x10000000 -bor 0x40000000

    # Returns the explicit rules that let a broad group write to an item. Written without any module code so that
    # it checks the module rather than agreeing with it.
    function Get-BroadWriteGrant {
        param ([Parameter(Mandatory)][string]$Path)
        foreach ($rule in (Get-Acl -LiteralPath $Path).GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])) {
            if ($rule.AccessControlType -ne 'Allow') { continue }
            if ($broadGroupSids -notcontains $rule.IdentityReference.Value) { continue }
            if (([int]$rule.FileSystemRights -band $writeRights) -ne 0) { $rule }
        }
    }

    # Grants BUILTIN\Users modify access, as Strapper 1.7.2.x did. Set-Acl is avoided because it fails on a
    # directory with a protected access list unless the process holds SeSecurityPrivilege.
    function Grant-UsersModify {
        param ([Parameter(Mandatory)][string]$Path)
        $security = [System.Security.AccessControl.DirectorySecurity]::new($Path, 'Access')
        $security.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new('BUILTIN\Users', 'Modify', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
        $directory = [System.IO.DirectoryInfo]::new($Path)
        if ($directory.PSObject.Methods['SetAccessControl']) {
            $directory.SetAccessControl($security)
        } else {
            [System.IO.FileSystemAclExtensions]::SetAccessControl($directory, $security)
        }
    }

    # Recreates what Strapper 1.7.2.3 left behind: Users can modify the tree and Everyone owns the database.
    function New-OpenModuleDirectory {
        param ([Parameter(Mandatory)][string]$Path)
        New-Item -Path $Path -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $Path 'Libraries\SQLite') -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $Path 'Strapper.psm1') -Value '# module'
        Set-Content -LiteralPath (Join-Path $Path 'Strapper.psd1') -Value '@{}'
        Set-Content -LiteralPath (Join-Path $Path 'Strapper.db') -Value 'db'
        Set-Content -LiteralPath (Join-Path $Path 'Strapper.db-journal') -Value 'journal'
        Set-Content -LiteralPath (Join-Path $Path 'Libraries\SQLite\lib.dll') -Value 'dll'
        foreach ($directory in @($Path, (Join-Path $Path 'Libraries'), (Join-Path $Path 'Libraries\SQLite'))) {
            Grant-UsersModify -Path $directory
        }
        $databasePath = Join-Path $Path 'Strapper.db'
        $acl = Get-Acl -LiteralPath $databasePath
        $everyone = [System.Security.Principal.SecurityIdentifier]::new('S-1-1-0')
        $acl.SetAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new($everyone, 'FullControl', 'Allow'))
        Set-Acl -LiteralPath $databasePath -AclObject $acl
    }
}

AfterAll {
    Remove-Module -Name Strapper
}


Describe 'Module build' {
    It 'Exports the public functions and none of the private helpers' {
        $exported = (Get-Module -Name Strapper).ExportedFunctions.Keys
        $exported | Should -Contain 'Write-Log'
        $exported | Should -Contain 'Set-StrapperEnvironment'
        $exported | Should -Contain 'Set-StrapperDatabasePermissions'
        $exported | Where-Object { $_ -match '^(New|Test|Get|Initialize|Repair|Remove)-Strapper(Protected|Staging|Directory|Data|Tree|Broad|Installed|Module|Item|Untrusted|PSResource)' } | Should -BeNullOrEmpty
    }
    It 'Exports the StrapperSession variable with a database path' {
        (Get-Module -Name Strapper).ExportedVariables.Keys | Should -Contain 'StrapperSession'
        $defaultDBPath | Should -Not -BeNullOrEmpty
    }
    It 'Ships the SQLite provider and a native engine for the current process' -Skip:(-not $onWindows) {
        $sqlitePath = Join-Path $moduleBase 'Libraries\SQLite'
        Join-Path $sqlitePath 'System.Data.SQLite.dll' | Should -Exist
        $runtime = if ([System.IntPtr]::Size -eq 8) { 'win-x64' } else { 'win-x86' }
        if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { $runtime = 'win-arm64' }
        Join-Path $sqlitePath "runtimes\$runtime\native\e_sqlite3.dll" | Should -Exist
        # The libraries from 1.7.2.3 and earlier, and the restore marker, must not be in a build.
        Get-ChildItem -LiteralPath $moduleBase -Recurse -File | Where-Object { $_.Name -in 'SQLite.Interop.dll', 'restore.json' } | Should -BeNullOrEmpty
    }
    It 'Has a catalog that matches every file in the build' -Skip:(-not $canTestCatalog) {
        $catalog = Join-Path $moduleBase 'Strapper.cat'
        $catalog | Should -Exist
        Test-FileCatalog -Path $moduleBase -CatalogFilePath $catalog -FilesToSkip 'Strapper.cat' | Should -Be 'Valid'
    }
}

Describe 'SQLite engine' {
    It 'Runs a SQLite engine that includes the fix for CVE-2025-6965' {
        $connection = New-SQLiteConnection -Open
        try {
            $command = $connection.CreateCommand()
            $command.CommandText = 'SELECT sqlite_version()'
            [version]$command.ExecuteScalar() | Should -BeGreaterOrEqual ([version]'3.50.2')
        } finally {
            $connection.Dispose()
        }
    }
    It 'Loads System.Data.SQLite 2.x from the module directory' {
        $assembly = [System.Data.SQLite.SQLiteConnection].Assembly
        $assembly.GetName().Version.Major | Should -BeGreaterOrEqual 2
        $assembly.Location | Should -BeLike "$moduleBase*"
    }
}

Describe 'New-SQLiteConnectionString' {
    It 'Returns a default connection string when no parameters are passed' {
        $connectionString = New-SQLiteConnectionString
        $connectionString | Should -BeOfType System.String
        $connectionString | Should -Match ([regex]::Escape($StrapperSession.DBPath))
    }
    It 'Returns a customized connection string when parameters are passed' {
        $dataSource = Join-Path $TestDrive 'Custom.db'
        $connectionString = New-SQLiteConnectionString -Datasource $dataSource
        $connectionString | Should -BeOfType System.String
        $connectionString | Should -Match ([regex]::Escape($dataSource))
    }
}

Describe 'New-SQLiteConnection' {
    It 'Creates a closed SQLite connection when -Open is not passed' {
        [System.Data.SQLite.SQLiteConnection]$connection = New-SQLiteConnection
        $connection | Should -BeOfType System.Data.SQLite.SQLiteConnection
        $connection.State | Should -Be ([System.Data.ConnectionState]::Closed)
        $connection.Dispose()
    }
    It 'Creates an open SQLite connection when -Open switch passed' {
        [System.Data.SQLite.SQLiteConnection]$connection = New-SQLiteConnection -Open
        $connection | Should -BeOfType System.Data.SQLite.SQLiteConnection
        $connection.State | Should -Be ([System.Data.ConnectionState]::Open)
        $connection.Dispose()
    }
}

Describe 'New-SQLiteLogTable, Write-SQLiteLog, Get-StrapperLog, Remove-SQLiteTable' {
    It 'Creates a new log table, overwriting an existing one when -Clobber is passed' {
        Write-SQLiteLog -Message 'Testing' -Level 'Information'
        $connection = New-SQLiteConnection -Open
        New-SQLiteLogTable -Name 'Strapper_Tests' -Connection $connection -Clobber
        Write-SQLiteLog -Message 'Testing Clobber' -Level 'Information'
        $log = Get-StrapperLog
        $log.Count | Should -Be 1
        $log.Message | Should -Be 'Testing Clobber'
        $connection.Dispose()
    }
}

Describe 'New-SQLiteObjectTable, Write-StoredObject, Get-StoredObject, Remove-SQLiteTable' {
    It 'Creates a new object table, overwriting an existing one when -Clobber is passed' {
        $tableNameTesting = 'Strapper_Object_Testing'
        [PSCustomObject]@{ TestValue = 'Testing' } | Write-StoredObject -TableName $tableNameTesting
        $connection = New-SQLiteConnection -Open
        New-SQLiteObjectTable -Name $tableNameTesting -Connection $connection -Clobber
        [PSCustomObject]@{ TestValue = 'Testing Clobber' } | Write-StoredObject -TableName $tableNameTesting
        $storedObject = Get-StoredObject -TableName $tableNameTesting
        @($storedObject).Count | Should -Be 1
        $storedObject.TestValue | Should -Be 'Testing Clobber'
        $connection.Dispose()
    }
}

Describe 'Database handles' {
    BeforeAll {
        $handleDB = Join-Path $TestDrive 'Handles.db'
        [System.Data.SQLite.SQLiteConnection]::CreateFile($handleDB)
        $connection = New-SQLiteConnection -DataSource $handleDB -Open
        New-SQLiteLogTable -Name 'empty_log' -Connection $connection
        New-SQLiteObjectTable -Name 'empty_data' -Connection $connection
        $connection.Dispose()
        Write-SQLiteLog -Message 'a log entry' -Level 'Information' -TableName 'full_log' -DataSource $handleDB
        [PSCustomObject]@{ TestValue = 'an object' } | Write-StoredObject -TableName 'full_data' -DataSource $handleDB

        # Throws if any connection still has the database file open. No garbage collection is forced first, so a
        # connection that was dropped without being disposed is caught.
        function Assert-DatabaseReleased {
            $stream = [System.IO.File]::Open($handleDB, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $stream.Dispose()
        }
    }
    It 'The check used in these tests detects a connection that is still open' {
        $connection = New-SQLiteConnection -DataSource $handleDB -Open
        try {
            { Assert-DatabaseReleased } | Should -Throw
        } finally {
            $connection.Dispose()
        }
        { Assert-DatabaseReleased } | Should -Not -Throw
    }
    It 'Write-SQLiteLog releases the database after creating a table and writing to it' {
        Write-SQLiteLog -Message 'first entry' -Level 'Information' -TableName 'new_log' -DataSource $handleDB
        { Assert-DatabaseReleased } | Should -Not -Throw
    }
    It 'Write-StoredObject releases the database after creating a table and writing to it' {
        [PSCustomObject]@{ TestValue = 1 } | Write-StoredObject -TableName 'new_data' -DataSource $handleDB
        { Assert-DatabaseReleased } | Should -Not -Throw
        [PSCustomObject]@{ TestValue = 2 } | Write-StoredObject -TableName 'new_data' -DataSource $handleDB -Clobber
        { Assert-DatabaseReleased } | Should -Not -Throw
    }
    It 'Creating and dropping tables leaves nothing open once the connection is disposed' {
        $connection = New-SQLiteConnection -DataSource $handleDB -Open
        New-SQLiteLogTable -Name 'temp_log' -Connection $connection -Clobber
        New-SQLiteObjectTable -Name 'temp_data' -Connection $connection -Clobber
        $dropped = Remove-SQLiteTable -Name 'temp_log' -Connection $connection
        Remove-SQLiteTable -Name 'temp_data' -Connection $connection | Out-Null
        $connection.Dispose()
        # Remove-SQLiteTable returns only the affected row count, as documented, and not a command object as well.
        @($dropped).Count | Should -Be 1
        $dropped | Should -BeOfType System.Int32
        { Assert-DatabaseReleased } | Should -Not -Throw
    }
    It 'Get-StoredObject releases the database after returning objects' {
        (Get-StoredObject -TableName 'full_data' -DataSource $handleDB).TestValue | Should -Be 'an object'
        { Assert-DatabaseReleased } | Should -Not -Throw
    }
    It 'Get-StoredObject releases the database when the table is empty' {
        Get-StoredObject -TableName 'empty_data' -DataSource $handleDB -WarningAction SilentlyContinue | Should -BeNullOrEmpty
        { Assert-DatabaseReleased } | Should -Not -Throw
    }
    It 'Get-StoredObject releases the database when the table does not exist' {
        { Get-StoredObject -TableName 'missing_data' -DataSource $handleDB } | Should -Throw '*No log table*'
        { Assert-DatabaseReleased } | Should -Not -Throw
    }
    It 'Get-StrapperLog releases the database after returning logs' {
        (Get-StrapperLog -TableName 'full_log' -DataSource $handleDB).Message | Should -Be 'a log entry'
        { Assert-DatabaseReleased } | Should -Not -Throw
    }
    It 'Get-StrapperLog releases the database when the table is empty' {
        Get-StrapperLog -TableName 'empty_log' -DataSource $handleDB -WarningAction SilentlyContinue | Should -BeNullOrEmpty
        { Assert-DatabaseReleased } | Should -Not -Throw
    }
    It 'Get-StrapperLog releases the database when the table does not exist' {
        { Get-StrapperLog -TableName 'missing_log' -DataSource $handleDB } | Should -Throw '*No log table*'
        { Assert-DatabaseReleased } | Should -Not -Throw
    }
}

Describe 'Copy-RegistryItem' {
    BeforeAll {
        $rootPath = 'HKCU:\SOFTWARE\a'
        $sourcePath = Join-Path -Path $rootPath -ChildPath 'b'
        $sourceName = 'TestProp'
        $sourceValue = 'Value'
        $targetPath = Join-Path -Path $rootPath -ChildPath 'c'
    }
    BeforeEach {
        New-Item -Path $sourcePath -Force | Out-Null
        New-ItemProperty -Path $sourcePath -Name $sourceName -Value $sourceValue
    }
    AfterEach {
        Remove-Item -Path $rootPath -ErrorAction SilentlyContinue -Recurse
    }
    It "Copies a target registry item" {
        Copy-RegistryItem -Path $sourcePath -Name $sourceName -Destination $targetPath -Force
        (Get-ItemProperty -Path $targetPath).$sourceName | Should -Be $sourceValue
    }
}

Describe "Get-RegistryHivePath" {
    It "Gets the current list of registry hives" {
        $hives = Get-RegistryHivePath -ExcludeDefault
        $hives.Count | Should -BeGreaterOrEqual 1
        ($hives | Where-Object {$_.Username -ne 'DefaultUserTemplate'} | Select-Object -First 1).UserHive | Should -Match "ntuser\.dat"
    }
}

Describe "Get-UserRegistryKeyProperty" {
    It "Gets a registry key value for all users" {
        $regEntries = Get-UserRegistryKeyProperty -Path "Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders" -Name "Desktop"
        $regEntries | Should -Not -BeNullOrEmpty
        $firstUserEntry = $regEntries | Where-Object { $_.Hive -match "Users" } | Select-Object -First 1
        $firstUserEntry | Should -Not -BeNullOrEmpty
    }
}

Describe "Get-WebFile" {
    BeforeAll {
        $targetUri = "https://www.google.com/robots.txt"
        $targetDownloadPath = Join-Path $TestDrive "$(New-Guid).txt"
        Remove-Item -Path $targetDownloadPath -Force -ErrorAction SilentlyContinue
    }
    AfterAll {
        Remove-Item -Path $targetDownloadPath -Force -ErrorAction SilentlyContinue
    }
    It "Downloads a file and saves it to the target directory" {
        $downloadedFile = Get-WebFile -Uri $targetUri -Path $targetDownloadPath -Clobber -PassThru
        Write-Information -MessageData $downloadedFile.FullName -InformationAction Continue
        $downloadedFile | Should -Exist
    }
}

Describe 'Write-Log' {
    BeforeEach {
        $testGuid = New-Guid
    }
    AfterAll {
        $StrapperSession.LogsToDB = $true # default value
    }
    It 'Writes a database entry' {
        $StrapperSession.LogsToDB = $true # default value
        Write-Log -Text $testGuid
        Get-StrapperLog | Select-Object -ExpandProperty Message -Last 1 | Should -Be $testGuid
    }
    It 'Writes a log file entry' {
        Write-Log -Text $testGuid         
        Get-Content -Path $StrapperSession.LogPath | Select-Object -Last 1 | Should -Match "$testGuid$"
    }
    It 'Does not write a database entry if not enabled' {
        $StrapperSession.LogsToDB = $false
        Write-Log -Text $testGuid
        Get-StrapperLog | Select-Object -ExpandProperty Message -Last 1 | Should -Not -Be $testGuid
    }
    It 'Writes a log file entry from a pipeline object' {
        $testGuid | Write-Log
        Get-Content -Path $StrapperSession.LogPath | Select-Object -Last 1 | Should -Match "$testGuid$"
    }
}

Describe 'Database location' {
    It 'Keeps the default database out of the module directory' {
        $defaultDBPath | Should -Not -BeNullOrEmpty
        $defaultDBPath | Should -Not -BeLike "$moduleBase*"
        Join-Path $moduleBase 'Strapper.db' | Should -Not -Exist
    }
    It 'Uses a per-user or machine-wide data directory depending on elevation' -Skip:(-not $onWindows) {
        if ($StrapperSession.IsElevated) {
            $expected = Join-Path ([System.Environment]::GetFolderPath('CommonApplicationData')) 'Strapper\Strapper.db'
        } else {
            $expected = Join-Path ([System.Environment]::GetFolderPath('LocalApplicationData')) 'Strapper\Strapper.db'
        }
        $defaultDBPath | Should -Be $expected
        $defaultDBPath | Should -Exist
    }
    It 'Does not let a broad group write to the elevated data directory' -Skip:(-not $onWindows) {
        if (-not $StrapperSession.IsElevated) {
            Set-ItResult -Skipped -Because 'this session is not elevated'
            return
        }
        $dataPath = Split-Path -Path $defaultDBPath -Parent
        $acl = Get-Acl -LiteralPath $dataPath
        $acl.AreAccessRulesProtected | Should -BeTrue
        $writers = $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]) |
            Where-Object { ([int]$_.FileSystemRights -band $writeRights) -ne 0 } |
            ForEach-Object { $_.IdentityReference.Value } | Sort-Object -Unique
        $writers | Should -Be @('S-1-5-18', 'S-1-5-32-544')
    }
}

Describe 'Set-StrapperEnvironment' {
    It 'Removes the error file and logs initialization details' {
        Set-Content -LiteralPath $StrapperSession.ErrorPath -Value 'left over from an earlier run'
        Set-StrapperEnvironment
        $StrapperSession.ErrorPath | Should -Not -Exist
        $log = Get-Content -LiteralPath $StrapperSession.LogPath -Raw
        $log | Should -Match ([regex]::Escape("System: $([Environment]::MachineName)"))
        $log | Should -Match 'PowerShell Version: \d+'
    }
}
Describe 'Module directory permissions' -Skip:(-not $onWindows) {
    It 'Leaves the module directory closed after import and Set-StrapperEnvironment' {
        Set-StrapperEnvironment
        $items = @($moduleBase) + @(Get-ChildItem -LiteralPath $moduleBase -Recurse -Force | ForEach-Object FullName)
        foreach ($item in $items) {
            @(Get-BroadWriteGrant -Path $item) | Should -BeNullOrEmpty -Because "'$item' must not be writable by Users or Everyone"
        }
    }
    It 'Set-StrapperDatabasePermissions changes nothing and warns that it is deprecated' {
        $before = (Get-Acl -LiteralPath $moduleBase).Sddl
        Set-StrapperDatabasePermissions -WarningVariable warnings -WarningAction SilentlyContinue
        $warnings | Should -Match 'deprecated'
        (Get-Acl -LiteralPath $moduleBase).Sddl | Should -Be $before
    }
}

Describe 'Protected directories' -Skip:(-not $onWindows) {
    It 'Creates a directory that does not inherit and admits only the named principals' {
        $path = Join-Path $TestDrive 'protected-new'
        InModuleScope Strapper -Parameters @{ path = $path; sid = $currentUserSid } {
            New-StrapperProtectedDirectory -Path $path -FullControlSid 'S-1-5-18', $sid
        }
        $acl = Get-Acl -LiteralPath $path
        $acl.AreAccessRulesProtected | Should -BeTrue
        $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]) |
            ForEach-Object { $_.IdentityReference.Value } | Sort-Object -Unique |
            Should -Be (@('S-1-5-18', $currentUserSid) | Sort-Object)
    }
    It 'Does not trust a directory that Users can write to' {
        $path = Join-Path $TestDrive 'protected-opened'
        $test = {
            InModuleScope Strapper -Parameters @{ path = $path; sid = $currentUserSid } {
                Test-StrapperDirectoryTrusted -Path $path -TrustedSid 'S-1-5-18', $sid
            }
        }
        InModuleScope Strapper -Parameters @{ path = $path; sid = $currentUserSid } {
            New-StrapperProtectedDirectory -Path $path -FullControlSid 'S-1-5-18', $sid
        }
        & $test | Should -BeTrue
        Grant-UsersModify -Path $path
        & $test | Should -BeFalse
    }
    It 'Does not trust a directory owned by someone outside the trusted list' {
        $path = Join-Path $TestDrive 'protected-owner'
        InModuleScope Strapper -Parameters @{ path = $path; sid = $currentUserSid } {
            New-StrapperProtectedDirectory -Path $path -FullControlSid 'S-1-5-18', $sid
            # The current user owns it, and is deliberately left out of the trusted list here.
            Test-StrapperDirectoryTrusted -Path $path -TrustedSid 'S-1-5-18', 'S-1-5-32-544'
        } | Should -BeFalse
    }
    It 'Renames a planted directory aside instead of adopting it' {
        $path = Join-Path $TestDrive 'data-planted'
        New-Item -Path $path -ItemType Directory | Out-Null
        Set-Content -LiteralPath (Join-Path $path 'Strapper.db') -Value 'planted'
        Grant-UsersModify -Path $path

        InModuleScope Strapper -Parameters @{ path = $path; sid = $currentUserSid } {
            Initialize-StrapperProtectedDirectory -Path $path -TrustedSid 'S-1-5-18', $sid -FullControlSid 'S-1-5-18', $sid -WarningAction SilentlyContinue
        } | Should -BeTrue
        Join-Path $path 'Strapper.db' | Should -Not -Exist
        @(Get-BroadWriteGrant -Path $path) | Should -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath $TestDrive -Directory -Filter 'data-planted.untrusted-*').Count | Should -Be 1
    }
    It 'Removes a planted junction without touching what it points to' {
        $target = Join-Path $TestDrive 'junction-target'
        $path = Join-Path $TestDrive 'data-junction'
        New-Item -Path $target -ItemType Directory | Out-Null
        Set-Content -LiteralPath (Join-Path $target 'keep.txt') -Value 'keep'
        New-Item -Path $path -ItemType Junction -Value $target | Out-Null

        InModuleScope Strapper -Parameters @{ path = $path; sid = $currentUserSid } {
            Initialize-StrapperProtectedDirectory -Path $path -TrustedSid 'S-1-5-18', $sid -FullControlSid 'S-1-5-18', $sid -WarningAction SilentlyContinue
        } | Should -BeTrue
        ((Get-Item -LiteralPath $path).Attributes -band [System.IO.FileAttributes]::ReparsePoint) | Should -Be 0
        Join-Path $target 'keep.txt' | Should -Exist
        (Get-Acl -LiteralPath $target).AreAccessRulesProtected | Should -BeFalse
    }
    It 'Creates a private staging directory with an unpredictable name' {
        $first, $second = InModuleScope Strapper { New-StrapperStagingDirectory; New-StrapperStagingDirectory }
        try {
            $first | Should -Exist
            $first | Should -Not -Be $second
            $acl = Get-Acl -LiteralPath $first
            $acl.AreAccessRulesProtected | Should -BeTrue
            $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]) |
                ForEach-Object { $_.IdentityReference.Value } |
                Where-Object { $_ -notin 'S-1-5-18', 'S-1-5-32-544', $currentUserSid } | Should -BeNullOrEmpty
        } finally {
            Remove-Item -LiteralPath $first, $second -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Repair of earlier installations' -Skip:(-not $onWindows) {
    It 'Removes the open permissions and the old database from a module directory' {
        $path = Join-Path $TestDrive 'Modules\Strapper\1.7.2.3'
        New-OpenModuleDirectory -Path $path
        @(Get-BroadWriteGrant -Path $path).Count | Should -BeGreaterThan 0

        $changed = InModuleScope Strapper -Parameters @{ path = $path } {
            Repair-StrapperModulePath -Path $path -WarningVariable warnings -WarningAction SilentlyContinue
            $warnings | Should -Match 'Remove that directory'
        }
        $changed | Should -BeTrue
        foreach ($item in @($path) + @(Get-ChildItem -LiteralPath $path -Recurse -Force | ForEach-Object FullName)) {
            @(Get-BroadWriteGrant -Path $item) | Should -BeNullOrEmpty -Because "'$item' must be closed"
        }
        Join-Path $path 'Strapper.db' | Should -Not -Exist
        Join-Path $path 'Strapper.db-journal' | Should -Not -Exist
        Join-Path $path 'Strapper.psm1' | Should -Exist
    }
    It 'Reports no change for a directory that is already clean' {
        $path = Join-Path $TestDrive 'Modules\Strapper\1.8.0'
        New-Item -Path $path -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $path 'Strapper.psm1') -Value '# module'
        InModuleScope Strapper -Parameters @{ path = $path } { Repair-StrapperModulePath -Path $path } | Should -BeFalse
    }
    It 'Never follows a junction while walking a tree' {
        $outside = Join-Path $TestDrive 'outside'
        $tree = Join-Path $TestDrive 'tree'
        New-Item -Path $outside, (Join-Path $tree 'real') -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $outside 'secret.txt') -Value 'x'
        Set-Content -LiteralPath (Join-Path $tree 'real\inside.txt') -Value 'x'
        New-Item -Path (Join-Path $tree 'link') -ItemType Junction -Value $outside | Out-Null

        $items = InModuleScope Strapper -Parameters @{ tree = $tree } { Get-StrapperTreeItem -Path $tree }
        $items | Should -Contain (Join-Path $tree 'real\inside.txt')
        $items | Where-Object { $_ -like '*secret.txt' -or $_ -like '*\link' } | Should -BeNullOrEmpty
    }
}

Describe 'tools/Repair-StrapperInstallation.ps1' -Skip:(-not $onWindows) {
    BeforeAll {
        . "$PSScriptRoot/tools/Repair-StrapperInstallation.ps1"
        # These tests are not elevated, so the current user stands in for Administrators.
        $asCurrentUser = @{
            FixedVersion = [version]'1.8.0'
            TrustedSid = @('S-1-5-18', 'S-1-5-32-544', $currentUserSid)
            OwnerSid = $currentUserSid
            FullControlSid = @('S-1-5-18', $currentUserSid)
        }
    }
    It 'Deletes a 1.7.2.x directory and does not follow a junction inside it' {
        $outside = Join-Path $TestDrive 'tool-outside'
        $path = Join-Path $TestDrive 'ToolModules\Strapper\1.7.2.3'
        New-OpenModuleDirectory -Path $path
        New-Item -Path $outside -ItemType Directory | Out-Null
        Set-Content -LiteralPath (Join-Path $outside 'keep.txt') -Value 'keep'
        New-Item -Path (Join-Path $path 'Libraries\link') -ItemType Junction -Value $outside | Out-Null

        $result = Repair-StrapperVersionDirectory -Path $path -Version '1.7.2.3' @asCurrentUser
        $result.Action | Should -Be 'Removed' -Because $result.Detail
        $result.HadOpenPermissions | Should -BeTrue
        $result.Reasons -join ';' | Should -Match '1\.7\.2\.x'
        $path | Should -Not -Exist
        Join-Path $outside 'keep.txt' | Should -Exist
    }
    It 'Keeps a clean older version but deletes its database' {
        $path = Join-Path $TestDrive 'ToolModules\Strapper\1.6.2'
        New-Item -Path $path -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $path 'Strapper.psm1') -Value '# module'
        Set-Content -LiteralPath (Join-Path $path 'Strapper.db') -Value 'db'

        $result = Repair-StrapperVersionDirectory -Path $path -Version '1.6.2' @asCurrentUser
        $result.Action | Should -Be 'Repaired' -Because $result.Detail
        $path | Should -Exist
        Join-Path $path 'Strapper.db' | Should -Not -Exist
    }
    It 'Deletes a directory of any version that had open permissions' {
        $path = Join-Path $TestDrive 'ToolModules\Strapper\1.9.0'
        New-OpenModuleDirectory -Path $path
        $result = Repair-StrapperVersionDirectory -Path $path -Version '1.9.0' @asCurrentUser
        $result.Action | Should -Be 'Removed' -Because $result.Detail
        $path | Should -Not -Exist
    }
    It 'Deletes every older version when -RemoveAllOlder is passed' {
        $path = Join-Path $TestDrive 'ToolModules\Strapper\1.5.0'
        New-Item -Path $path -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $path 'Strapper.psm1') -Value '# module'
        $result = Repair-StrapperVersionDirectory -Path $path -Version '1.5.0' -RemoveAllOlder @asCurrentUser
        $result.Action | Should -Be 'Removed' -Because $result.Detail
        $path | Should -Not -Exist
    }
    It 'Changes nothing with -WhatIf' {
        $path = Join-Path $TestDrive 'ToolModules\Strapper\1.7.2.0'
        New-OpenModuleDirectory -Path $path
        $result = Repair-StrapperVersionDirectory -Path $path -Version '1.7.2.0' -WhatIf @asCurrentUser
        $result.Action | Should -Be 'WouldRemove'
        Join-Path $path 'Strapper.db' | Should -Exist
        @(Get-BroadWriteGrant -Path $path).Count | Should -BeGreaterThan 0
    }
    It 'Finds version directories and ignores other folders' {
        $root = Join-Path $TestDrive 'FindModules\Strapper'
        New-Item -Path (Join-Path $root '1.7.1'), (Join-Path $root '1.8.0'), (Join-Path $root 'notaversion') -ItemType Directory -Force | Out-Null
        $found = @(Get-StrapperVersionDirectory -Root $root)
        $found.Version | Sort-Object | Should -Be @([version]'1.7.1', [version]'1.8.0')
    }
}

Describe 'Get-WebFile integrity' {
    BeforeAll {
        $sourceFile = Join-Path $TestDrive 'source.txt'
        Set-Content -LiteralPath $sourceFile -Value 'strapper test content' -NoNewline
        $sourceUri = ([System.Uri]$sourceFile).AbsoluteUri
        $sourceHash = (Get-FileHash -LiteralPath $sourceFile -Algorithm SHA256).Hash
        $wrongHash = '0' * 64
    }
    It 'Keeps a file whose SHA-256 hash matches' {
        $target = Join-Path $TestDrive 'match.txt'
        $file = Get-WebFile -Uri $sourceUri -Path $target -Sha256 $sourceHash -PassThru
        $file.FullName | Should -Exist
        Get-Content -LiteralPath $target -Raw | Should -Be 'strapper test content'
    }
    It 'Accepts the hash in lower case' {
        $target = Join-Path $TestDrive 'match-lower.txt'
        Get-WebFile -Uri $sourceUri -Path $target -Sha256 $sourceHash.ToLower()
        $target | Should -Exist
    }
    It 'Discards a file whose SHA-256 hash does not match and leaves nothing behind' {
        $directory = Join-Path $TestDrive 'mismatch'
        New-Item -Path $directory -ItemType Directory | Out-Null
        $target = Join-Path $directory 'file.txt'
        { Get-WebFile -Uri $sourceUri -Path $target -Sha256 $wrongHash } | Should -Throw '*does not match*'
        @(Get-ChildItem -LiteralPath $directory -Force).Count | Should -Be 0
    }
    It 'Does not replace an existing file when the hash does not match' {
        $target = Join-Path $TestDrive 'existing.txt'
        Set-Content -LiteralPath $target -Value 'original' -NoNewline
        { Get-WebFile -Uri $sourceUri -Path $target -Sha256 $wrongHash -Clobber } | Should -Throw
        Get-Content -LiteralPath $target -Raw | Should -Be 'original'
    }
    It 'Refuses plain HTTP unless a hash or -AllowInsecure is given' {
        $target = Join-Path $TestDrive 'http.txt'
        { Get-WebFile -Uri 'http://example.invalid/file.txt' -Path $target } | Should -Throw '*altered in transit*'
        $target | Should -Not -Exist
    }
    It 'Does not keep a mismatched file when the caller silences errors' {
        $directory = Join-Path $TestDrive 'mismatch-silenced'
        New-Item -Path $directory -ItemType Directory | Out-Null
        foreach ($preference in 'SilentlyContinue', 'Ignore') {
            # Whether the error surfaces or is swallowed, no file may be kept or returned.
            $file = $null
            try {
                $file = Get-WebFile -Uri $sourceUri -Path (Join-Path $directory 'file.txt') -Sha256 $wrongHash -PassThru -ErrorAction $preference
            } catch {
                $file = $null
            }
            $file | Should -BeNullOrEmpty
            @(Get-ChildItem -LiteralPath $directory -Force).Count | Should -Be 0
        }
    }
    It 'Rejects a value that is not a SHA-256 hash' {
        { Get-WebFile -Uri $sourceUri -Path (Join-Path $TestDrive 'bad.txt') -Sha256 'abc123' } | Should -Throw
    }
}

Describe 'Invoke-Script integrity' {
    BeforeAll {
        $markerFile = Join-Path $TestDrive 'script-ran.txt'
        $scriptFile = Join-Path $TestDrive 'Test-Run.ps1'
        Set-Content -LiteralPath $scriptFile -Value "param(`$Value) Set-Content -LiteralPath '$markerFile' -Value ran; `"ran:`$Value`""
        $scriptHash = (Get-FileHash -LiteralPath $scriptFile -Algorithm SHA256).Hash
        $wrongHash = '0' * 64
    }
    BeforeEach {
        Remove-Item -LiteralPath $markerFile -Force -ErrorAction SilentlyContinue
    }
    It 'Runs a local script whose hash matches' {
        Invoke-Script -Uri $scriptFile -Parameters @{ Value = 'ok' } -Sha256 $scriptHash | Should -Be 'ran:ok'
        $markerFile | Should -Exist
    }
    It 'Does not run a local script whose hash does not match' {
        { Invoke-Script -Uri $scriptFile -Sha256 $wrongHash 2>$null } | Should -Throw '*does not match*'
        $markerFile | Should -Not -Exist
    }
    It 'Does not run a mismatched script when the caller silences errors' {
        # An error preference can swallow 'throw', so the check must not depend on the throw stopping execution.
        foreach ($preference in 'SilentlyContinue', 'Ignore') {
            $output = $null
            try {
                $output = Invoke-Script -Uri $scriptFile -Sha256 $wrongHash -ErrorAction $preference
            } catch {
                $output = $null
            }
            $output | Should -BeNullOrEmpty
            $markerFile | Should -Not -Exist
        }
        $ErrorActionPreference = 'SilentlyContinue'
        try { Invoke-Script -Uri $scriptFile -Sha256 $wrongHash } catch { }
        $markerFile | Should -Not -Exist
    }
    It 'Refuses a script over plain HTTP without a hash' {
        { Invoke-Script -Uri 'http://example.invalid/Test-Run.ps1' 2>$null } | Should -Throw '*without a hash*'
    }
}
