<br />
<div align="center">
    <a href="https://github.com/ProVal-Tech/Strapper">
        <img src="res/img/strapper.png" alt="Logo" width="150" height="150">
    </a>
    <h3 align="center">Strapper</h3>
    <p align="center">
      A cross-platform helper module for PowerShell
    </p>
</div>

## About

Strapper is used as a general-purpose toolbox for writing PowerShell scripts. It contains functions to assist with logging, registry management, installing other modules from GitHub, and more.

## Getting Started

Install from the PS Gallery

```powershell
Install-Module -Name Strapper -Force
```

To install one exact version, which is what automation should do:

```powershell
Install-Module -Name Strapper -RequiredVersion 1.8.0 -Force
```

### Build from source (Requires [Module Builder](https://github.com/PoshCode/ModuleBuilder))

```powershell
git clone "https://github.com/ProVal-Tech/Strapper"
Push-Location -Path "./Strapper"
./build.ps1
```

`build.ps1` restores the pinned SQLite libraries from nuget.org, checking each package against a recorded SHA-256 hash, builds the module into `./Output/Strapper/<version>`, and writes a file catalog. Pass `-CertificateThumbprint` to sign a release. The SQLite binaries are not committed to this repository.

Run the tests against the build with `Invoke-Pester`.

## Where Strapper keeps its data

The Strapper database is never stored in the module directory. `$StrapperSession.DBPath` shows the location in use.

| Session                | Database directory        | Who can write             |
| ---------------------- | ------------------------- | ------------------------- |
| Elevated (Windows)     | `%ProgramData%\Strapper`  | SYSTEM and Administrators |
| Not elevated (Windows) | `%LOCALAPPDATA%\Strapper` | The current user          |

Strapper does not change permissions on its module directory. If you are upgrading from 1.7.2.x, read [SECURITY.md](./SECURITY.md).

## Usage

Strapper is primarily intended for use inside of another script, but it will work perfectly well on the console. Check out the [Functions.md](./Functions.md) document for more information about the available functions.

```powershell
# Import Strapper
Import-Module Strapper

# Writes to the log file, the Information stream, and the Strapper database.
Write-Log -Message 'It works!' -Level Information
```
