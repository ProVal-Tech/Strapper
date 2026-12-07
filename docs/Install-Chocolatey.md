## Install-Chocolatey
### Overview
Installs or updates the Chocolatey package manager.

When Chocolatey is not installed, the official install script is downloaded to a private directory and is only run if it carries a valid Authenticode signature from Chocolatey Software, Inc. A script that is unsigned, altered, or signed by anyone else is not run and the function returns 1.

### Requirements
- PowerShell v5
- Windows OS

### Usage
```powershell
Install-Chocolatey
```

### Output
Int32
1 = Failure
0 = Success