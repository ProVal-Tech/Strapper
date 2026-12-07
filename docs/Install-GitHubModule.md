## Install-GitHubModule
### Overview
Install a PowerShell module from a GitHub repository via Microsoft.PowerShell.PSResourceGet.

This script requires a separate Azure function that returns a GitHub Personal Access Token based on two Base64 encoded scripts passed to it.

The function key is sent in the `x-functions-key` request header, not in the URL. Neither the key nor the token is written to the debug stream.

### Requirements
- PowerShell v5
- Microsoft.PowerShell.PSResourceGet (one fixed version will be installed if the `*-PSResource` commands are not present)
- Azure Function, reachable over https

### Usage
```powershell
Install-GitHubModule `
    -Name MyGithubModule `
    -Username GithubUser `
    -GitHubPackageUri 'https://nuget.pkg.github.com/GithubUser/index.json' `
    -AzureGithubPATUri 'https://pat-function-subdomain.azurewebsites.net/api/FunctionName' `
    -AzureGithubPATFunctionKey 'MyFunctionKey'
Import-Module -Name MyGithubModule
```

### Parameters
| Parameter                   | Required | Default | Type   | Description                                                      |
| --------------------------- | -------- | ------- | ------ | ---------------------------------------------------------------- |
| `Name`                      | True     |         | String | The name of the Github module to install.                        |
| `Username`                  | True     |         | String | The username of the Github user to authenticate with.            |
| `GithubPackageUri`          | True     |         | String | The URI to the Github Nuget package repository.                  |
| `AzureGithubPATUri`         | True     |         | String | The URI to the Azure function that will return the PAT.          |
| `AzureGithubPATFunctionKey` | True     |         | String | The function key for the Azure function.                         |
| `Version`                   | False    |         | String | The exact version to install. If omitted, the newest is used.    |

### Output
No output.