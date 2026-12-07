## Get-WebFile
### Overview
Downloads a file from a URI.

### Requirements
- PowerShell v5

### Usage
Download a file to the specified path. Will not overwrite an existing file.

```powershell
Get-WebFile -Uri "https://static.wikia.nocookie.net/vocaloid/images/5/57/Miku_v4_bundle_art.png" -Path "C:\users\User\Miku.png"
```

Download a file to the specified path. Will overwrite an existing file.

```powershell
Get-WebFile -Uri "https://static.wikia.nocookie.net/vocaloid/images/5/57/Miku_v4_bundle_art.png" -Path "C:\users\User\Miku.png" -Clobber
```

Download a file to the specified path, returning the resulting `FileInfo` object. Will overwrite an existing file.

```powershell
Get-WebFile -Uri "https://static.wikia.nocookie.net/vocaloid/images/5/57/Miku_v4_bundle_art.png" -Path "C:\users\User\Miku.png" -PassThru -Clobber
```

Download a file and keep it only if its SHA-256 hash matches. Use this for anything that will be executed.

```powershell
Get-WebFile -Uri "https://file.contoso.com/tools/agent.msi" -Path "C:\Temp\agent.msi" -Sha256 "9F86D081884C7D659A2FEAA0C55AD015A3BF4F1B2B0B822CD15D6C15B0F00A08"
```

### Integrity
- The file is written beside the target under a temporary name and moved into place only after it has downloaded and, when `-Sha256` is given, been verified. A partial or unverified file never appears at `Path`.
- If the hash does not match, the download is deleted, any existing file at `Path` is left untouched, and an error is raised.
- Plain `http` and `ftp` downloads can be altered in transit. They are refused unless `-Sha256` or `-AllowInsecure` is passed.

### Parameters
| Parameter       | Required | Default | Type               | Description                                                                               |
| --------------- | -------- | ------- | ------------------ | ----------------------------------------------------------------------------------------- |
| `Uri`           | True     |         | System.URI         | The target URI to download from.                                                          |
| `Path`          | True     |         | System.IO.FileInfo | The full path to download the file to. (Must be a literal path)                           |
| `Clobber`       | False    |         | Switch             | Allow overwriting of an existing file.                                                    |
| `Sha256`        | False    |         | String             | The expected SHA-256 hash of the file, as 64 hexadecimal characters.                      |
| `AllowInsecure` | False    |         | Switch             | Allow a download over plain HTTP or FTP without a hash to verify it against.              |
| `PassThru`      | False    |         | Switch             | Return the `FileInfo` representation of the downloaded file.                              |

### Output
None or `System.IO.FileInfo` if `-PassThru` is passed.