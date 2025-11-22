# ===================================================================
# Environment Variable Loader for Power BI Automation Scripts
# Loads configuration from .env file
# ===================================================================

function Import-EnvFile {
    <#
    .SYNOPSIS
    Loads environment variables from a .env file
    
    .DESCRIPTION
    Parses a .env file and loads the variables into the current PowerShell session.
    Supports comments (lines starting with #) and empty lines.
    
    .PARAMETER EnvFilePath
    Path to the .env file. If not provided, looks for .env in the script directory.
    
    .EXAMPLE
    Import-EnvFile -EnvFilePath "C:\YourPath\.env"
    #>
    param(
        [string]$EnvFilePath = ""
    )
    
    # If no path provided, try to find .env in script directory or current directory
    if ([string]::IsNullOrWhiteSpace($EnvFilePath)) {
        $scriptDir = if ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) { 
            Split-Path -Parent $PSCommandPath 
        } else { 
            (Get-Location).Path 
        }
        $EnvFilePath = Join-Path $scriptDir ".env"
    }
    
    # If .env file doesn't exist, return empty hashtable
    if (-not (Test-Path $EnvFilePath)) {
        Write-Warning ".env file not found at: $EnvFilePath"
        Write-Warning "Please create a .env file based on .env.example"
        return @{}
    }
    
    $envVars = @{}
    
    try {
        $lines = Get-Content -Path $EnvFilePath -Encoding UTF8 -ErrorAction Stop
        
        foreach ($line in $lines) {
            # Skip empty lines and comments
            $trimmedLine = $line.Trim()
            if ([string]::IsNullOrWhiteSpace($trimmedLine) -or $trimmedLine.StartsWith("#")) {
                continue
            }
            
            # Parse KEY=VALUE format
            if ($trimmedLine -match '^([^=]+)=(.*)$') {
                $key = $matches[1].Trim()
                $value = $matches[2].Trim()
                
                # Remove quotes if present
                if ($value.StartsWith('"') -and $value.EndsWith('"')) {
                    $value = $value.Substring(1, $value.Length - 2)
                } elseif ($value.StartsWith("'") -and $value.EndsWith("'")) {
                    $value = $value.Substring(1, $value.Length - 2)
                }
                
                # Set environment variable
                [System.Environment]::SetEnvironmentVariable($key, $value, [System.EnvironmentVariableTarget]::Process)
                $envVars[$key] = $value
            }
        }
        
        Write-Verbose "Loaded $($envVars.Count) environment variables from: $EnvFilePath"
        return $envVars
    }
    catch {
        Write-Error "Failed to load .env file: $($_.Exception.Message)"
        return @{}
    }
}

function Get-EnvValue {
    <#
    .SYNOPSIS
    Gets an environment variable value with optional default
    
    .PARAMETER Key
    The environment variable key
    
    .PARAMETER DefaultValue
    Default value if the environment variable is not set
    
    .EXAMPLE
    $configPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
    #>
    param(
        [Parameter(Mandatory=$true)]
        [string]$Key,
        
        [string]$DefaultValue = ""
    )
    
    $value = [System.Environment]::GetEnvironmentVariable($Key, [System.EnvironmentVariableTarget]::Process)
    
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $DefaultValue
    }
    
    return $value
}

# Auto-load .env file when this module is dot-sourced
$scriptDir = if ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) { 
    Split-Path -Parent $PSCommandPath 
} else { 
    (Get-Location).Path 
}
$envFile = Join-Path $scriptDir ".env"
if (Test-Path $envFile) {
    Import-EnvFile -EnvFilePath $envFile | Out-Null
}

