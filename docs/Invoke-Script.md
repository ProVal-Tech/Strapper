## Invoke-Script
### Overview
Run a PowerShell script from a local or remote path.

### Requirements
- PowerShell v5

### Usage
Runs the PowerShell script 'C:\Users\User\Restart-MyComputer.ps1'.

```powershell
Invoke-Script -Uri 'C:\Users\User\Restart-MyComputer.ps1'
```

Downloads and runs the PowerShell script 'Set-UserWallpaper.ps1', passing the given parameters to it.

```powershell
Invoke-Script -Uri 'https://file.contoso.com/scripts/Set-UserWallpaper.ps1' -Parameters @{
            User = 'Joe.Smith'
            Wallpaper = 'https://static.wikia.nocookie.net/vocaloid/images/5/57/Miku_v4_bundle_art.png'
        }
```

Downloads 'Set-UserWallpaper.ps1' and runs it only if its SHA-256 hash matches.

```powershell
Invoke-Script -Uri 'https://file.contoso.com/scripts/Set-UserWallpaper.ps1' -Sha256 '9F86D081884C7D659A2FEAA0C55AD015A3BF4F1B2B0B822CD15D6C15B0F00A08'
```

### Integrity
- Running a remote script means running whatever that address returns at that moment. Pass `-Sha256` so that only the exact script you reviewed can run. A warning is logged when a remote script runs without it.
- A remote script is downloaded to a new, private directory with an unguessable name, and that directory is removed afterwards. Earlier versions downloaded to a predictable path in `$env:TEMP`, where another user could plant or swap the file when the caller was SYSTEM.
- A script whose hash does not match is never run, whatever error preference the caller sets.
- Plain `http` downloads are refused unless `-Sha256` or `-AllowInsecure` is passed.

### Parameters
| Parameter       | Required | Default | Type       | Description                                                                              |
| --------------- | -------- | ------- | ---------- | ---------------------------------------------------------------------------------------- |
| `Uri`           | True     |         | System.URI | The local path or URL of the target PowerShell script.                                   |
| `Parameters`    | False    |         | hashtable  | A hashtable of parameters to pass to the target PowerShell script.                       |
| `Sha256`        | False    |         | String     | The expected SHA-256 hash of the script. The script is not run if it differs.            |
| `AllowInsecure` | False    |         | Switch     | Allow a script to be downloaded over plain HTTP without a hash to verify it against.     |

### Output
This function will have varying output based on the called PowerShell script.