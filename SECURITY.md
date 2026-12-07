# Security

## Reporting a vulnerability

Please report security issues privately, using **Report a vulnerability** under the **Security** tab of this repository, rather than opening a public issue.

## Advisory: local privilege escalation in Strapper 1.7.2.0 - 1.7.2.3

### Summary

| | |
| --- | --- |
| Affected | 1.7.2.0, 1.7.2.1, 1.7.2.2, 1.7.2.3 (module directory writable by all users) |
| Also affected | 1.5.0 through 1.7.2.3 (database file writable by all users) |
| Fixed in | 1.8.0 |

`Set-StrapperEnvironment` called `Set-StrapperDatabasePermissions`, which granted the BUILTIN Users group inheritable Modify access to the Strapper module directory. When that ran elevated, any standard user on the machine could afterwards edit `Strapper.psm1` or the bundled libraries. The next elevated process that imported Strapper, typically scheduled automation running as SYSTEM, would run that user's code as SYSTEM.

Separately, every import since 1.5.0 granted Everyone full control of `Strapper.db`, which was stored in the module directory and opened by elevated processes.

### What 1.8.0 changes

- The module no longer grants any file system permission. `Set-StrapperDatabasePermissions` is a deprecated no-op.
- The database moved out of the module directory. Elevated sessions use `%ProgramData%\Strapper`, created so that only SYSTEM and Administrators can write to it. Other sessions use `%LOCALAPPDATA%\Strapper`. A directory that already exists with an untrusted owner or loose permissions is renamed aside and never adopted.
- On every elevated import, 1.8.0 removes the open permissions from every installed Strapper version and deletes the old database files. The old database is not migrated, because any user could write to it.
- SQLite was updated from the 3.24.0 engine (2018) to 3.53.4, and the binaries are now restored from nuget.org at build time against pinned SHA-256 hashes.
- `Invoke-Script`, `Get-WebFile` and `Install-Chocolatey` can verify what they download before it is used. See their documentation.

### What you need to do

Upgrading closes the hole. It cannot prove that a module directory was not changed while it was open, so an affected version must be removed, not just superseded.

1. Run [`tools/Repair-StrapperInstallation.ps1`](./tools/Repair-StrapperInstallation.ps1) elevated on every machine that has had Strapper installed. It does not import Strapper. It deletes every version directory that cannot be trusted and reports what it found. Run it with `-WhatIf` first to see what it would do.
2. Install 1.8.0 or later, and pin that version in whatever installs Strapper for you.
3. Treat `HadOpenPermissions`, a non-zero `UntrustedOwnerCount`, or a `SignatureStatus` of `HashMismatch` in that script's output as a reason to investigate the machine. They mean a standard user was able to change code that ran as SYSTEM, or did.

### Behaviour changes to be aware of

- A script running as a standard user and a script running as SYSTEM no longer share one database. Pass `-DataSource` to both if they must.
- Log and object history in the old database is not carried over.
- Windows PowerShell now needs .NET Framework 4.7.2 or later.
- `Get-WebFile` and `Invoke-Script` refuse plain `http` downloads unless `-Sha256` or `-AllowInsecure` is passed.

## Verifying a release

Releases are built with [`build.ps1`](./build.ps1), which signs the module files and writes a signed catalog, `Strapper.cat`, covering every file in the module. To check an installed copy:

```powershell
$module = Get-Module -Name Strapper -ListAvailable | Sort-Object Version -Descending | Select-Object -First 1
Get-AuthenticodeSignature -FilePath (Join-Path $module.ModuleBase 'Strapper.cat')
Test-FileCatalog -Path $module.ModuleBase -CatalogFilePath (Join-Path $module.ModuleBase 'Strapper.cat') -FilesToSkip 'Strapper.cat'
```

The first command must report `Valid` and the second must return `Valid`.