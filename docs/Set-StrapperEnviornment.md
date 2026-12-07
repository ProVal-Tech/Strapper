## Set-StrapperEnvironment

### Overview

Removes the error file from the current working path and writes initialization information to the log.

This function does not change any file system permissions. Versions 1.7.2.0 through 1.7.2.3 granted the BUILTIN Users group modify access to the Strapper module directory from here; that behaviour has been removed. See [SECURITY.md](../SECURITY.md).

### Requirements

- PowerShell v5

### Usage

```powershell
Set-StrapperEnvironment
```

### Output

No output.