## Set-StrapperDatabasePermissions

### Overview

**Deprecated.** This function does nothing and will be removed in a future version. Remove the call from your scripts.

Versions 1.7.2.0 through 1.7.2.3 used it to grant the BUILTIN Users group modify access to the Strapper module directory, which allowed any user to change code that is later run as SYSTEM. See [SECURITY.md](../SECURITY.md).

The Strapper database no longer lives in the module directory, so no permission change is needed. `$StrapperSession.DBPath` shows the location in use:

| Session                | Database directory                                   | Who can write                |
| ---------------------- | ---------------------------------------------------- | ---------------------------- |
| Elevated (Windows)     | `%ProgramData%\Strapper`                             | SYSTEM and Administrators    |
| Not elevated (Windows) | `%LOCALAPPDATA%\Strapper`                            | The current user             |
| root (Linux / macOS)   | `/var/lib/strapper` / `/Library/Application Support/Strapper` | root                |
| Other (Linux / macOS)  | The user's local application data directory          | The current user             |

### Requirements

- PowerShell v5

### Usage

```powershell
Set-StrapperDatabasePermissions
```

### Output

No output. Writes a warning that the function is deprecated.