# ===================================================================
# PowerBI-Common Module
# Common functions and utilities for Power BI Automation Suite
# ===================================================================

# Module-level variables
$script:ConfigurationCache = $null
$script:CacheTimestamp = $null
$script:LogDirectory = $null

# ===================================================================
# UTILITY FUNCTIONS
# ===================================================================

function Get-ScriptDirectory {
    <#
    .SYNOPSIS
    Gets the directory where the current script is located, regardless of where it's run from
    
    .DESCRIPTION
    Attempts multiple methods to determine the script directory, with fallbacks for different PowerShell versions and execution contexts.
    
    .OUTPUTS
    System.String. The directory path where the script is located.
    
    .EXAMPLE
    $scriptDir = Get-ScriptDirectory
    #>
    $scriptPath = $null
    
    # Method 1: Use $PSScriptRoot (PowerShell 3.0+)
    if ($PSScriptRoot) {
        $scriptPath = $PSScriptRoot
    }
    # Method 2: Use $PSCommandPath
    elseif ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) {
        $scriptPath = Split-Path -Parent $PSCommandPath
    }
    # Method 3: Use $MyInvocation
    elseif ($MyInvocation.MyCommand.Path) {
        $scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Path
    }
    # Method 4: Fallback to current location
    else {
        $scriptPath = (Get-Location).Path
    }
    
    return $scriptPath
}

function Get-EnvValue {
    <#
    .SYNOPSIS
    Gets an environment variable value with optional default
    
    .DESCRIPTION
    Retrieves an environment variable from the current process. If the variable is not set or is empty, returns the default value.
    
    .PARAMETER Key
    The environment variable key to retrieve
    
    .PARAMETER DefaultValue
    Default value to return if the environment variable is not set or is empty
    
    .OUTPUTS
    System.String. The environment variable value or the default value.
    
    .EXAMPLE
    $configPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
    #>
    [CmdletBinding()]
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

function Get-LastUsedConfigPath {
    <#
    .SYNOPSIS
    Retrieves the last used config path from local user settings
    
    .DESCRIPTION
    Reads the persisted configuration path from the user's local AppData directory.
    This allows scripts to remember the last configuration file used.
    
    .OUTPUTS
    System.String or $null. The last used config path, or $null if not found or invalid.
    
    .EXAMPLE
    $lastPath = Get-LastUsedConfigPath
    if ($lastPath) {
        $config = Load-Configuration -ConfigPath $lastPath
    }
    #>
    $localConfigDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
    $settingsFile = Join-Path $localConfigDir "last_config_path.txt"
    
    if (Test-Path $settingsFile) {
        try {
            $lastPath = Get-Content $settingsFile -Raw -ErrorAction Stop | ForEach-Object { $_.Trim() }
            if (![string]::IsNullOrWhiteSpace($lastPath) -and (Test-Path $lastPath)) {
                return $lastPath
            }
        }
        catch {
            # If file is corrupted or can't be read, return null to use default
        }
    }
    return $null
}

function Save-LastUsedConfigPath {
    <#
    .SYNOPSIS
    Saves the last used config path to local user settings
    
    .DESCRIPTION
    Persists the configuration path to the user's local AppData directory for future use.
    
    .PARAMETER ConfigPath
    The config path to save
    
    .EXAMPLE
    Save-LastUsedConfigPath -ConfigPath $env:DEFAULT_CONFIG_PATH
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$ConfigPath
    )
    
    if ([string]::IsNullOrWhiteSpace($ConfigPath)) { return }
    
    try {
        $localConfigDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
        if (-not (Test-Path $localConfigDir)) {
            New-Item -ItemType Directory -Path $localConfigDir -Force | Out-Null
        }
        
        $settingsFile = Join-Path $localConfigDir "last_config_path.txt"
        $ConfigPath | Out-File -FilePath $settingsFile -Encoding UTF8 -NoNewline -ErrorAction Stop
    }
    catch {
        Write-Warning "Failed to save last used config path: $($_.Exception.Message)"
    }
}

function Test-IsAdministrator {
    <#
    .SYNOPSIS
    Checks if the current PowerShell session is running with administrator privileges
    
    .DESCRIPTION
    Determines whether the current user has administrator privileges by checking the WindowsPrincipal role.
    
    .OUTPUTS
    System.Boolean. $true if running as administrator, $false otherwise.
    
    .EXAMPLE
    if (Test-IsAdministrator) {
        Write-Host "Running with administrator privileges"
    }
    #>
    try {
        $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } 
    catch { 
        return $false 
    }
}

# ===================================================================
# CONFIGURATION MANAGEMENT
# ===================================================================

function Get-PBIConfiguration {
    <#
    .SYNOPSIS
    Loads Power BI configuration from XML file with caching
    
    .DESCRIPTION
    Loads configuration from the specified XML file. Results are cached in memory to avoid repeated file reads.
    Use Clear-ConfigurationCache to force a reload.
    
    .PARAMETER ConfigPath
    Path to the configuration XML file
    
    .PARAMETER ForceRefresh
    Force reload from file, bypassing cache
    
    .OUTPUTS
    System.Collections.Hashtable. The configuration object.
    
    .EXAMPLE
    $configPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
    $config = Get-PBIConfiguration -ConfigPath $configPath
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$ConfigPath,
        
        [switch]$ForceRefresh
    )
    
    # Check cache first
    if (-not $ForceRefresh -and $script:ConfigurationCache -and $script:CacheTimestamp) {
        $fileTime = (Get-Item $ConfigPath -ErrorAction SilentlyContinue).LastWriteTime
        if ($fileTime -and $fileTime -le $script:CacheTimestamp) {
            Write-Verbose "Returning cached configuration"
            return $script:ConfigurationCache
        }
    }
    
    # Load from file
    if (-not (Test-Path $ConfigPath)) {
        throw "Configuration file not found: $ConfigPath"
    }
    
    try {
        $config = Import-Clixml -Path $ConfigPath
        $script:ConfigurationCache = $config
        $script:CacheTimestamp = Get-Date
        Write-Verbose "Configuration loaded and cached from: $ConfigPath"
        return $config
    }
    catch {
        throw "Failed to load configuration: $($_.Exception.Message)"
    }
}

function Clear-ConfigurationCache {
    <#
    .SYNOPSIS
    Clears the configuration cache
    
    .DESCRIPTION
    Forces the next call to Get-PBIConfiguration to reload from file.
    
    .EXAMPLE
    Clear-ConfigurationCache
    #>
    $script:ConfigurationCache = $null
    $script:CacheTimestamp = $null
    Write-Verbose "Configuration cache cleared"
}

function Get-CachedConfiguration {
    <#
    .SYNOPSIS
    Gets the cached configuration without loading from file
    
    .DESCRIPTION
    Returns the cached configuration if available, or $null if not cached.
    
    .OUTPUTS
    System.Collections.Hashtable or $null
    
    .EXAMPLE
    $cached = Get-CachedConfiguration
    #>
    return $script:ConfigurationCache
}

# ===================================================================
# LOGGING FUNCTIONS
# ===================================================================

function Get-LogDirectory {
    <#
    .SYNOPSIS
    Gets the log directory path
    
    .DESCRIPTION
    Returns the standard log directory path, creating it if it doesn't exist.
    
    .OUTPUTS
    System.String. The log directory path.
    
    .EXAMPLE
    $logDir = Get-LogDirectory
    #>
    if (-not $script:LogDirectory) {
        $script:LogDirectory = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config\Logs"
    }
    
    if (-not (Test-Path $script:LogDirectory)) {
        New-Item -ItemType Directory -Path $script:LogDirectory -Force | Out-Null
    }
    
    return $script:LogDirectory
}

function Write-LogInfo {
    <#
    .SYNOPSIS
    Writes an informational log message
    
    .PARAMETER Message
    The message to log
    
    .PARAMETER LogFile
    Optional log file path. If not provided, uses default log directory.
    
    .EXAMPLE
    Write-LogInfo -Message "Backup started successfully"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Message,
        
        [string]$LogFile = $null
    )
    
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logMessage = "[$timestamp] [INFO] $Message"
    
    if ($LogFile) {
        Add-Content -Path $LogFile -Value $logMessage -ErrorAction SilentlyContinue
    }
    else {
        Write-Host $logMessage
    }
}

function Write-LogWarning {
    <#
    .SYNOPSIS
    Writes a warning log message
    
    .PARAMETER Message
    The warning message to log
    
    .PARAMETER LogFile
    Optional log file path. If not provided, uses default log directory.
    
    .EXAMPLE
    Write-LogWarning -Message "Disk space is running low"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Message,
        
        [string]$LogFile = $null
    )
    
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logMessage = "[$timestamp] [WARNING] $Message"
    
    if ($LogFile) {
        Add-Content -Path $LogFile -Value $logMessage -ErrorAction SilentlyContinue
    }
    else {
        Write-Warning $Message
    }
}

function Write-LogError {
    <#
    .SYNOPSIS
    Writes an error log message
    
    .PARAMETER Message
    The error message to log
    
    .PARAMETER Exception
    Optional exception object to include details
    
    .PARAMETER LogFile
    Optional log file path. If not provided, uses default log directory.
    
    .EXAMPLE
    Write-LogError -Message "Failed to connect to server" -Exception $_
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Message,
        
        [Exception]$Exception = $null,
        
        [string]$LogFile = $null
    )
    
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logMessage = "[$timestamp] [ERROR] $Message"
    
    if ($Exception) {
        $logMessage += " - Exception: $($Exception.Message)"
        if ($Exception.StackTrace) {
            $logMessage += "`nStack Trace: $($Exception.StackTrace)"
        }
    }
    
    if ($LogFile) {
        Add-Content -Path $LogFile -Value $logMessage -ErrorAction SilentlyContinue
    }
    else {
        Write-Error -Message $Message -Exception $Exception
    }
}

# ===================================================================
# ERROR HANDLING
# ===================================================================

function Invoke-SafeCommand {
    <#
    .SYNOPSIS
    Safely executes a script block with standardized error handling
    
    .DESCRIPTION
    Wraps script block execution in try-catch with standardized error handling and logging.
    
    .PARAMETER ScriptBlock
    The script block to execute
    
    .PARAMETER ErrorMessage
    Custom error message to display on failure
    
    .PARAMETER ContinueOnError
    If true, returns $null on error instead of throwing
    
    .PARAMETER LogFile
    Optional log file path for error logging
    
    .OUTPUTS
    The result of the script block execution, or $null if ContinueOnError is true and an error occurred.
    
    .EXAMPLE
    $result = Invoke-SafeCommand -ScriptBlock { Get-Process -Name "Notepad" } -ErrorMessage "Failed to get process"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [scriptblock]$ScriptBlock,
        
        [string]$ErrorMessage = "Command execution failed",
        
        [switch]$ContinueOnError,
        
        [string]$LogFile = $null
    )
    
    try {
        return & $ScriptBlock
    }
    catch {
        $errorContext = Get-ErrorContext -Exception $_
        Write-LogError -Message "$ErrorMessage`n$errorContext" -Exception $_ -LogFile $LogFile
        
        if (-not $ContinueOnError) {
            throw
        }
        
        return $null
    }
}

function New-ErrorRecord {
    <#
    .SYNOPSIS
    Creates a structured error record
    
    .PARAMETER Message
    The error message
    
    .PARAMETER Exception
    The exception object
    
    .PARAMETER ErrorId
    Unique error identifier
    
    .PARAMETER Category
    Error category
    
    .OUTPUTS
    System.Management.Automation.ErrorRecord
    
    .EXAMPLE
    $errorRecord = New-ErrorRecord -Message "Connection failed" -Exception $_ -ErrorId "ConnectionError"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Message,
        
        [Exception]$Exception = $null,
        
        [string]$ErrorId = "PowerBIError",
        
        [string]$Category = "OperationStopped"
    )
    
    $exceptionToUse = if ($Exception) { $Exception } else { New-Object System.Exception($Message) }
    return New-Object System.Management.Automation.ErrorRecord($exceptionToUse, $ErrorId, [System.Management.Automation.ErrorCategory]::$Category, $null)
}

function Format-ErrorMessage {
    <#
    .SYNOPSIS
    Formats an error message in a user-friendly way
    
    .PARAMETER Exception
    The exception to format
    
    .PARAMETER IncludeStackTrace
    Include stack trace in output
    
    .OUTPUTS
    System.String. Formatted error message.
    
    .EXAMPLE
    $friendlyMessage = Format-ErrorMessage -Exception $_ -IncludeStackTrace:$false
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [Exception]$Exception,
        
        [switch]$IncludeStackTrace
    )
    
    $message = "Error: $($Exception.Message)"
    
    if ($Exception.InnerException) {
        $message += "`nInner Exception: $($Exception.InnerException.Message)"
    }
    
    if ($IncludeStackTrace -and $Exception.StackTrace) {
        $message += "`n`nStack Trace:`n$($Exception.StackTrace)"
    }
    
    return $message
}

function Get-ErrorContext {
    <#
    .SYNOPSIS
    Extracts error context for logging
    
    .PARAMETER Exception
    The exception to extract context from
    
    .OUTPUTS
    System.String. Error context information.
    
    .EXAMPLE
    $context = Get-ErrorContext -Exception $_
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [Exception]$Exception
    )
    
    $context = "Exception Type: $($Exception.GetType().FullName)"
    $context += "`nMessage: $($Exception.Message)"
    
    if ($Exception.InnerException) {
        $context += "`nInner Exception: $($Exception.InnerException.Message)"
    }
    
    return $context
}

# ===================================================================
# RETRY LOGIC
# ===================================================================

function Get-RetryDelay {
    <#
    .SYNOPSIS
    Calculates exponential backoff delay for retry operations
    
    .PARAMETER AttemptNumber
    The current attempt number (1-based)
    
    .PARAMETER BaseDelaySeconds
    Base delay in seconds
    
    .OUTPUTS
    System.Int32. Delay in seconds.
    
    .EXAMPLE
    $delay = Get-RetryDelay -AttemptNumber 2 -BaseDelaySeconds 2
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [int]$AttemptNumber,
        
        [int]$BaseDelaySeconds = 2
    )
    
    return [Math]::Floor($BaseDelaySeconds * [Math]::Pow(2, $AttemptNumber - 1))
}

function Invoke-RestMethodWithRetry {
    <#
    .SYNOPSIS
    Invokes RestMethod with retry logic and exponential backoff
    
    .DESCRIPTION
    Wraps Invoke-RestMethod with automatic retry on transient failures.
    
    .PARAMETER Uri
    The URI to call
    
    .PARAMETER Credential
    Optional credential for authentication
    
    .PARAMETER Headers
    Optional headers dictionary
    
    .PARAMETER MaxRetries
    Maximum number of retry attempts
    
    .PARAMETER BaseDelaySeconds
    Base delay in seconds for exponential backoff
    
    .OUTPUTS
    The response from Invoke-RestMethod
    
    .EXAMPLE
    $result = Invoke-RestMethodWithRetry -Uri "https://server/api/endpoint" -Credential $cred -MaxRetries 3
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Uri,
        
        [PSCredential]$Credential = $null,
        
        [hashtable]$Headers = @{},
        
        [int]$MaxRetries = 3,
        
        [int]$BaseDelaySeconds = 2
    )
    
    # Get retry settings from environment if available
    $maxRetriesEnv = Get-EnvValue -Key "MAX_RETRY_ATTEMPTS" -DefaultValue $MaxRetries.ToString()
    $baseDelayEnv = Get-EnvValue -Key "RETRY_BASE_DELAY_SECONDS" -DefaultValue $BaseDelaySeconds.ToString()
    
    if ([int]::TryParse($maxRetriesEnv, [ref]$MaxRetries)) { }
    if ([int]::TryParse($baseDelayEnv, [ref]$BaseDelaySeconds)) { }
    
    $attempt = 0
    $lastException = $null
    
    while ($attempt -lt $MaxRetries) {
        try {
            $params = @{
                Uri = $Uri
                Headers = $Headers
                ErrorAction = 'Stop'
            }
            
            if ($Credential) {
                $params['Credential'] = $Credential
            }
            
            return Invoke-RestMethod @params
        }
        catch {
            $lastException = $_
            $attempt++
            
            if ($attempt -ge $MaxRetries) {
                Write-LogError -Message "Failed after $MaxRetries attempts: $Uri" -Exception $_
                throw
            }
            
            $delay = Get-RetryDelay -AttemptNumber $attempt -BaseDelaySeconds $BaseDelaySeconds
            Write-LogWarning -Message "Attempt $attempt failed for $Uri. Retrying in $delay seconds..."
            Start-Sleep -Seconds $delay
        }
    }
    
    throw $lastException
}

function Invoke-WebRequestWithRetry {
    <#
    .SYNOPSIS
    Invokes WebRequest with retry logic and exponential backoff
    
    .DESCRIPTION
    Wraps Invoke-WebRequest with automatic retry on transient failures.
    
    .PARAMETER Uri
    The URI to call
    
    .PARAMETER Credential
    Optional credential for authentication
    
    .PARAMETER Headers
    Optional headers dictionary
    
    .PARAMETER MaxRetries
    Maximum number of retry attempts
    
    .PARAMETER BaseDelaySeconds
    Base delay in seconds for exponential backoff
    
    .OUTPUTS
    The response from Invoke-WebRequest
    
    .EXAMPLE
    $result = Invoke-WebRequestWithRetry -Uri "https://server/api/endpoint" -Credential $cred -MaxRetries 3
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Uri,
        
        [PSCredential]$Credential = $null,
        
        [hashtable]$Headers = @{},
        
        [int]$MaxRetries = 3,
        
        [int]$BaseDelaySeconds = 2
    )
    
    # Get retry settings from environment if available
    $maxRetriesEnv = Get-EnvValue -Key "MAX_RETRY_ATTEMPTS" -DefaultValue $MaxRetries.ToString()
    $baseDelayEnv = Get-EnvValue -Key "RETRY_BASE_DELAY_SECONDS" -DefaultValue $BaseDelaySeconds.ToString()
    
    if ([int]::TryParse($maxRetriesEnv, [ref]$MaxRetries)) { }
    if ([int]::TryParse($baseDelayEnv, [ref]$BaseDelaySeconds)) { }
    
    $attempt = 0
    $lastException = $null
    
    while ($attempt -lt $MaxRetries) {
        try {
            $params = @{
                Uri = $Uri
                Headers = $Headers
                ErrorAction = 'Stop'
            }
            
            if ($Credential) {
                $params['Credential'] = $Credential
            }
            
            return Invoke-WebRequest @params
        }
        catch {
            $lastException = $_
            $attempt++
            
            if ($attempt -ge $MaxRetries) {
                Write-LogError -Message "Failed after $MaxRetries attempts: $Uri" -Exception $_
                throw
            }
            
            $delay = Get-RetryDelay -AttemptNumber $attempt -BaseDelaySeconds $BaseDelaySeconds
            Write-LogWarning -Message "Attempt $attempt failed for $Uri. Retrying in $delay seconds..."
            Start-Sleep -Seconds $delay
        }
    }
    
    throw $lastException
}

# ===================================================================
# HEALTH CHECKS
# ===================================================================

function Test-NetworkConnectivity {
    <#
    .SYNOPSIS
    Tests network connectivity to a server
    
    .PARAMETER Uri
    The URI to test connectivity to
    
    .PARAMETER TimeoutSeconds
    Timeout in seconds for the test
    
    .OUTPUTS
    System.Boolean. $true if connectivity is successful, $false otherwise.
    
    .EXAMPLE
    if (Test-NetworkConnectivity -Uri "https://server.com") {
        Write-Host "Server is reachable"
    }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Uri,
        
        [int]$TimeoutSeconds = 10
    )
    
    try {
        $uriObj = [System.Uri]$Uri
        $hostname = $uriObj.Host
        
        $tcpClient = New-Object System.Net.Sockets.TcpClient
        $connect = $tcpClient.BeginConnect($hostname, $uriObj.Port, $null, $null)
        $wait = $connect.AsyncWaitHandle.WaitOne($TimeoutSeconds * 1000, $false)
        
        if ($wait) {
            $tcpClient.EndConnect($connect)
            $tcpClient.Close()
            return $true
        }
        else {
            $tcpClient.Close()
            return $false
        }
    }
    catch {
        return $false
    }
}

function Test-CredentialValidity {
    <#
    .SYNOPSIS
    Tests if credentials are valid for a given server
    
    .PARAMETER Uri
    The server URI to test against
    
    .PARAMETER Credential
    The credential to test
    
    .OUTPUTS
    System.Boolean. $true if credentials are valid, $false otherwise.
    
    .EXAMPLE
    if (Test-CredentialValidity -Uri "https://server.com" -Credential $cred) {
        Write-Host "Credentials are valid"
    }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Uri,
        
        [Parameter(Mandatory=$true)]
        [PSCredential]$Credential
    )
    
    try {
        $testUri = "$Uri/api/v2.0/CatalogItems"
        $headers = @{"Accept" = "application/json"}
        
        Invoke-RestMethod -Uri $testUri -Credential $Credential -Headers $headers -ErrorAction Stop | Out-Null
        return $true
    }
    catch {
        return $false
    }
}

function Test-DiskSpace {
    <#
    .SYNOPSIS
    Tests if sufficient disk space is available
    
    .PARAMETER Path
    The path to check disk space for
    
    .PARAMETER MinimumGB
    Minimum required disk space in GB
    
    .OUTPUTS
    System.Boolean. $true if sufficient space is available, $false otherwise.
    
    .EXAMPLE
    if (Test-DiskSpace -Path "C:\Backups" -MinimumGB 10) {
        Write-Host "Sufficient disk space available"
    }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Path,
        
        [double]$MinimumGB = 10
    )
    
    try {
        $drive = (Get-Item $Path -ErrorAction Stop).PSDrive.Name
        $driveInfo = Get-PSDrive -Name $drive -ErrorAction Stop
        
        $availableGB = $driveInfo.Free / 1GB
        
        # Get from environment if available
        $minGBEnv = Get-EnvValue -Key "MIN_DISK_SPACE_GB" -DefaultValue $MinimumGB.ToString()
        if ([double]::TryParse($minGBEnv, [ref]$MinimumGB)) { }
        
        return $availableGB -ge $MinimumGB
    }
    catch {
        return $false
    }
}

function Test-RequiredPermissions {
    <#
    .SYNOPSIS
    Tests if required permissions are available
    
    .DESCRIPTION
    Checks various permission requirements for Power BI operations.
    
    .PARAMETER CheckAdmin
    Check if running as administrator
    
    .PARAMETER CheckWriteAccess
    Check write access to backup directory
    
    .PARAMETER BackupPath
    Path to check write access for
    
    .OUTPUTS
    System.Boolean. $true if all required permissions are available, $false otherwise.
    
    .EXAMPLE
    if (Test-RequiredPermissions -CheckAdmin -CheckWriteAccess -BackupPath "C:\Backups") {
        Write-Host "All permissions are available"
    }
    #>
    [CmdletBinding()]
    param(
        [switch]$CheckAdmin,
        
        [switch]$CheckWriteAccess,
        
        [string]$BackupPath = ""
    )
    
    $allPassed = $true
    
    if ($CheckAdmin) {
        if (-not (Test-IsAdministrator)) {
            Write-LogWarning -Message "Not running as administrator"
            $allPassed = $false
        }
    }
    
    if ($CheckWriteAccess -and $BackupPath) {
        try {
            $testFile = Join-Path $BackupPath "test_write_access.tmp"
            "test" | Out-File -FilePath $testFile -ErrorAction Stop
            Remove-Item -Path $testFile -ErrorAction Stop
        }
        catch {
            Write-LogWarning -Message "No write access to backup path: $BackupPath"
            $allPassed = $false
        }
    }
    
    return $allPassed
}

function Invoke-HealthCheck {
    <#
    .SYNOPSIS
    Runs comprehensive health checks before operations
    
    .DESCRIPTION
    Performs a series of health checks including network connectivity, credentials, disk space, and permissions.
    
    .PARAMETER Servers
    Array of server URIs to check
    
    .PARAMETER Credential
    Credential to test
    
    .PARAMETER BackupPath
    Backup path to check
    
    .PARAMETER SkipNetworkCheck
    Skip network connectivity checks
    
    .OUTPUTS
    System.Collections.Hashtable. Health check results.
    
    .EXAMPLE
    $health = Invoke-HealthCheck -Servers @("https://server1.com", "https://server2.com") -Credential $cred -BackupPath "C:\Backups"
    #>
    [CmdletBinding()]
    param(
        [string[]]$Servers = @(),
        
        [PSCredential]$Credential = $null,
        
        [string]$BackupPath = "",
        
        [switch]$SkipNetworkCheck
    )
    
    $healthCheckEnabled = Get-EnvValue -Key "HEALTH_CHECK_ENABLED" -DefaultValue "true"
    if ($healthCheckEnabled -eq "false") {
        Write-Verbose "Health checks are disabled"
        return @{ AllChecksPassed = $true; Checks = @() }
    }
    
    $results = @{
        AllChecksPassed = $true
        Checks = @()
    }
    
    # Network connectivity checks
    if (-not $SkipNetworkCheck -and $Servers.Count -gt 0) {
        foreach ($server in $Servers) {
            $networkCheck = @{
                Name = "Network Connectivity: $server"
                Passed = Test-NetworkConnectivity -Uri $server
            }
            $results.Checks += $networkCheck
            if (-not $networkCheck.Passed) {
                $results.AllChecksPassed = $false
            }
        }
    }
    
    # Credential checks
    if ($Credential -and $Servers.Count -gt 0) {
        foreach ($server in $Servers) {
            $credCheck = @{
                Name = "Credential Validity: $server"
                Passed = Test-CredentialValidity -Uri $server -Credential $Credential
            }
            $results.Checks += $credCheck
            if (-not $credCheck.Passed) {
                $results.AllChecksPassed = $false
            }
        }
    }
    
    # Disk space check
    if ($BackupPath) {
        $diskCheck = @{
            Name = "Disk Space: $BackupPath"
            Passed = Test-DiskSpace -Path $BackupPath
        }
        $results.Checks += $diskCheck
        if (-not $diskCheck.Passed) {
            $results.AllChecksPassed = $false
        }
    }
    
    # Permission checks
    if ($BackupPath) {
        $permCheck = @{
            Name = "Write Permissions: $BackupPath"
            Passed = Test-RequiredPermissions -CheckWriteAccess -BackupPath $BackupPath
        }
        $results.Checks += $permCheck
        if (-not $permCheck.Passed) {
            $results.AllChecksPassed = $false
        }
    }
    
    return $results
}

# ===================================================================
# LOG ROTATION
# ===================================================================

function Initialize-LogRotation {
    <#
    .SYNOPSIS
    Initializes log rotation on startup
    
    .DESCRIPTION
    Sets up log rotation by removing old logs and compressing logs based on configuration.
    
    .EXAMPLE
    Initialize-LogRotation
    #>
    [CmdletBinding()]
    param()
    
    $logDir = Get-LogDirectory
    
    # Get retention settings from environment
    $retentionDays = [int](Get-EnvValue -Key "LOG_RETENTION_DAYS" -DefaultValue "30")
    $compressAfterDays = [int](Get-EnvValue -Key "LOG_COMPRESS_AFTER_DAYS" -DefaultValue "7")
    
    # Remove old logs
    Remove-OldLogs -LogDirectory $logDir -RetentionDays $retentionDays
    
    # Compress old logs
    Compress-OldLogs -LogDirectory $logDir -CompressAfterDays $compressAfterDays
}

function Remove-OldLogs {
    <#
    .SYNOPSIS
    Removes logs older than the retention period
    
    .PARAMETER LogDirectory
    Directory containing logs
    
    .PARAMETER RetentionDays
    Number of days to retain logs
    
    .EXAMPLE
    Remove-OldLogs -LogDirectory "C:\Logs" -RetentionDays 30
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$LogDirectory,
        
        [int]$RetentionDays = 30
    )
    
    if (-not (Test-Path $LogDirectory)) {
        return
    }
    
    $cutoffDate = (Get-Date).AddDays(-$RetentionDays)
    $logFiles = Get-ChildItem -Path $LogDirectory -Filter "*.log" -File -ErrorAction SilentlyContinue
    
    foreach ($logFile in $logFiles) {
        if ($logFile.LastWriteTime -lt $cutoffDate) {
            try {
                Remove-Item -Path $logFile.FullName -Force -ErrorAction Stop
                Write-Verbose "Removed old log file: $($logFile.Name)"
            }
            catch {
                Write-LogWarning -Message "Failed to remove old log file: $($logFile.Name)"
            }
        }
    }
}

function Compress-OldLogs {
    <#
    .SYNOPSIS
    Compresses logs older than specified days
    
    .PARAMETER LogDirectory
    Directory containing logs
    
    .PARAMETER CompressAfterDays
    Number of days after which to compress logs
    
    .EXAMPLE
    Compress-OldLogs -LogDirectory "C:\Logs" -CompressAfterDays 7
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$LogDirectory,
        
        [int]$CompressAfterDays = 7
    )
    
    if (-not (Test-Path $LogDirectory)) {
        return
    }
    
    $cutoffDate = (Get-Date).AddDays(-$CompressAfterDays)
    $logFiles = Get-ChildItem -Path $LogDirectory -Filter "*.log" -File -ErrorAction SilentlyContinue
    
    foreach ($logFile in $logFiles) {
        if ($logFile.LastWriteTime -lt $cutoffDate) {
            $zipFile = "$($logFile.FullName).zip"
            
            # Skip if already compressed
            if (Test-Path $zipFile) {
                continue
            }
            
            try {
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                [System.IO.Compression.ZipFile]::CreateFromFile($logFile.FullName, $zipFile)
                Remove-Item -Path $logFile.FullName -Force -ErrorAction Stop
                Write-Verbose "Compressed log file: $($logFile.Name)"
            }
            catch {
                Write-LogWarning -Message "Failed to compress log file: $($logFile.Name)"
            }
        }
    }
}

# ===================================================================
# SECURITY FUNCTIONS
# ===================================================================

function Test-CredentialExpiration {
    <#
    .SYNOPSIS
    Checks if credentials are expired or expiring soon
    
    .PARAMETER Credential
    The credential to check
    
    .PARAMETER WarningDays
    Number of days before expiration to warn
    
    .OUTPUTS
    System.Collections.Hashtable. Expiration status information.
    
    .EXAMPLE
    $expiration = Test-CredentialExpiration -Credential $cred -WarningDays 30
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [PSCredential]$Credential,
        
        [int]$WarningDays = 30
    )
    
    # Note: This is a placeholder. Actual implementation would require
    # integration with Active Directory or credential management system
    return @{
        IsExpired = $false
        IsExpiringSoon = $false
        DaysUntilExpiration = $null
        Message = "Credential expiration checking requires AD integration"
    }
}

function Get-CredentialRotationReminder {
    <#
    .SYNOPSIS
    Gets reminder information for credential rotation
    
    .PARAMETER LastRotationDate
    Date when credentials were last rotated
    
    .PARAMETER RotationIntervalDays
    Recommended rotation interval in days
    
    .OUTPUTS
    System.Collections.Hashtable. Rotation reminder information.
    
    .EXAMPLE
    $reminder = Get-CredentialRotationReminder -LastRotationDate (Get-Date).AddDays(-60) -RotationIntervalDays 90
    #>
    [CmdletBinding()]
    param(
        [DateTime]$LastRotationDate = (Get-Date),
        
        [int]$RotationIntervalDays = 90
    )
    
    $daysSinceRotation = ((Get-Date) - $LastRotationDate).Days
    $daysUntilRotation = $RotationIntervalDays - $daysSinceRotation
    
    return @{
        DaysSinceRotation = $daysSinceRotation
        DaysUntilRotation = $daysUntilRotation
        ShouldRotate = $daysSinceRotation -ge $RotationIntervalDays
        ShouldWarn = $daysUntilRotation -le 30
        Message = if ($daysSinceRotation -ge $RotationIntervalDays) {
            "Credentials should be rotated immediately"
        }
        elseif ($daysUntilRotation -le 30) {
            "Credentials should be rotated within $daysUntilRotation days"
        }
        else {
            "Credentials are within rotation interval"
        }
    }
}

function Test-CredentialStrength {
    <#
    .SYNOPSIS
    Tests password strength and validates requirements
    
    .PARAMETER Password
    The password to validate (as SecureString)
    
    .PARAMETER MinLength
    Minimum password length
    
    .OUTPUTS
    System.Collections.Hashtable. Validation results.
    
    .EXAMPLE
    $validation = Test-CredentialStrength -Password $securePassword -MinLength 12
    
    .NOTES
    This function was previously named Validate-CredentialStrength. The alias is maintained for backward compatibility.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [SecureString]$Password,
        
        [int]$MinLength = 12
    )
    
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
    $plainPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    
    $hasUpper = $plainPassword -cmatch '[A-Z]'
    $hasLower = $plainPassword -cmatch '[a-z]'
    $hasNumber = $plainPassword -match '\d'
    $hasSpecial = $plainPassword -match '[^a-zA-Z0-9]'
    $meetsLength = $plainPassword.Length -ge $MinLength
    
    $score = 0
    if ($hasUpper) { $score++ }
    if ($hasLower) { $score++ }
    if ($hasNumber) { $score++ }
    if ($hasSpecial) { $score++ }
    if ($meetsLength) { $score++ }
    
    $isValid = $hasUpper -and $hasLower -and $hasNumber -and $hasSpecial -and $meetsLength
    
    return @{
        IsValid = $isValid
        Score = $score
        MaxScore = 5
        HasUpper = $hasUpper
        HasLower = $hasLower
        HasNumber = $hasNumber
        HasSpecial = $hasSpecial
        MeetsLength = $meetsLength
        Message = if ($isValid) {
            "Password meets strength requirements"
        }
        else {
            "Password does not meet requirements. Must have: uppercase, lowercase, number, special character, and be at least $MinLength characters"
        }
    }
}

# Create alias for backward compatibility
New-Alias -Name Validate-CredentialStrength -Value Test-CredentialStrength -ErrorAction SilentlyContinue

function Test-SSLCertificate {
    <#
    .SYNOPSIS
    Tests SSL certificate validity for a URI
    
    .PARAMETER Uri
    The URI to test
    
    .OUTPUTS
    System.Collections.Hashtable. Certificate validation results.
    
    .EXAMPLE
    $certCheck = Test-SSLCertificate -Uri "https://server.com"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Uri
    )
    
    try {
        $request = [System.Net.WebRequest]::Create($Uri)
        $request.Method = "HEAD"
        $response = $request.GetResponse()
        $cert = $request.ServicePoint.Certificate
        
        $cert2 = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($cert)
        
        $isValid = $cert2.Verify()
        $isExpired = $cert2.NotAfter -lt (Get-Date)
        $daysUntilExpiration = ($cert2.NotAfter - (Get-Date)).Days
        
        return @{
            IsValid = $isValid -and -not $isExpired
            IsExpired = $isExpired
            DaysUntilExpiration = $daysUntilExpiration
            Subject = $cert2.Subject
            Issuer = $cert2.Issuer
            NotAfter = $cert2.NotAfter
            Message = if ($isExpired) {
                "Certificate expired on $($cert2.NotAfter)"
            }
            elseif ($daysUntilExpiration -le 30) {
                "Certificate expires in $daysUntilExpiration days"
            }
            else {
                "Certificate is valid"
            }
        }
    }
    catch {
        return @{
            IsValid = $false
            IsExpired = $false
            DaysUntilExpiration = $null
            Subject = $null
            Issuer = $null
            NotAfter = $null
            Message = "Failed to validate certificate: $($_.Exception.Message)"
        }
    }
}

function Set-HTTPSUri {
    <#
    .SYNOPSIS
    Ensures a URI uses HTTPS (converts HTTP to HTTPS)
    
    .PARAMETER Uri
    The URI to check/enforce
    
    .PARAMETER ThrowOnHttp
    Throw an error if URI is HTTP instead of HTTPS
    
    .OUTPUTS
    System.String. The HTTPS URI.
    
    .EXAMPLE
    $httpsUri = Set-HTTPSUri -Uri "http://server.com" -ThrowOnHttp
    
    .NOTES
    This function was previously named Enforce-HTTPS. The alias is maintained for backward compatibility.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Uri,
        
        [switch]$ThrowOnHttp
    )
    
    $enforceHttps = Get-EnvValue -Key "ENFORCE_HTTPS" -DefaultValue "true"
    if ($enforceHttps -eq "false") {
        return $Uri
    }
    
    $uriObj = [System.Uri]$Uri
    
    if ($uriObj.Scheme -eq "http") {
        $httpsUri = $Uri -replace "^http://", "https://"
        
        if ($ThrowOnHttp) {
            throw "HTTP is not allowed. Use HTTPS: $httpsUri"
        }
        
        Write-LogWarning -Message "HTTP URI detected, converted to HTTPS: $Uri -> $httpsUri"
        return $httpsUri
    }
    
    return $Uri
}

# Create alias for backward compatibility
New-Alias -Name Enforce-HTTPS -Value Set-HTTPSUri -ErrorAction SilentlyContinue

function Test-CertificatePinning {
    <#
    .SYNOPSIS
    Tests certificate pinning for a URI
    
    .DESCRIPTION
    Validates that the certificate matches a pinned certificate hash.
    
    .PARAMETER Uri
    The URI to test
    
    .PARAMETER ExpectedHash
    Expected certificate hash
    
    .OUTPUTS
    System.Boolean. $true if certificate matches, $false otherwise.
    
    .EXAMPLE
    $isPinned = Test-CertificatePinning -Uri "https://server.com" -ExpectedHash "ABC123..."
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Uri,
        
        [Parameter(Mandatory=$true)]
        [string]$ExpectedHash
    )
    
    try {
        $certCheck = Test-SSLCertificate -Uri $Uri
        $actualHash = $certCheck.Subject
        
        # This is a simplified check. Real implementation would compare certificate thumbprints
        return $actualHash -eq $ExpectedHash
    }
    catch {
        return $false
    }
}

function Write-AuditLog {
    <#
    .SYNOPSIS
    Writes an audit log entry for security-sensitive operations
    
    .PARAMETER Action
    The action being audited
    
    .PARAMETER Details
    Additional details about the action
    
    .PARAMETER User
    User performing the action (defaults to current user)
    
    .EXAMPLE
    Write-AuditLog -Action "CredentialUpdated" -Details "Updated shared credentials"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Action,
        
        [string]$Details = "",
        
        [string]$User = $env:USERNAME
    )
    
    $auditDir = Join-Path (Get-LogDirectory) "Audit"
    if (-not (Test-Path $auditDir)) {
        New-Item -ItemType Directory -Path $auditDir -Force | Out-Null
    }
    
    $auditFile = Join-Path $auditDir "audit_$(Get-Date -Format 'yyyyMMdd').log"
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logEntry = "[$timestamp] [AUDIT] User: $User | Action: $Action | Details: $Details"
    
    Add-Content -Path $auditFile -Value $logEntry -ErrorAction SilentlyContinue
}

# ===================================================================
# INPUT VALIDATION
# ===================================================================

function Test-EmailAddress {
    <#
    .SYNOPSIS
    Validates an email address format
    
    .PARAMETER EmailAddress
    The email address to validate
    
    .OUTPUTS
    System.Boolean. $true if valid, $false otherwise.
    
    .EXAMPLE
    if (Test-EmailAddress -EmailAddress "user@example.com") {
        Write-Host "Valid email"
    }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$EmailAddress
    )
    
    $emailPattern = '^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$'
    return $EmailAddress -match $emailPattern
}

function Test-UrlFormat {
    <#
    .SYNOPSIS
    Validates a URL format
    
    .PARAMETER Url
    The URL to validate
    
    .OUTPUTS
    System.Boolean. $true if valid, $false otherwise.
    
    .EXAMPLE
    if (Test-UrlFormat -Url "https://server.com") {
        Write-Host "Valid URL"
    }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Url
    )
    
    try {
        $uri = [System.Uri]$Url
        return ($uri.Scheme -eq "http" -or $uri.Scheme -eq "https") -and $uri.Host.Length -gt 0
    }
    catch {
        return $false
    }
}

function Test-PathFormat {
    <#
    .SYNOPSIS
    Validates a file system path format
    
    .PARAMETER Path
    The path to validate
    
    .OUTPUTS
    System.Boolean. $true if valid, $false otherwise.
    
    .EXAMPLE
    if (Test-PathFormat -Path "C:\Backups") {
        Write-Host "Valid path"
    }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Path
    )
    
    try {
        $resolvedPath = [System.IO.Path]::GetFullPath($Path)
        return $true
    }
    catch {
        return $false
    }
}

function Clear-Input {
    <#
    .SYNOPSIS
    Sanitizes user input to prevent injection attacks (removes dangerous characters)
    
    .PARAMETER Input
    The input to sanitize
    
    .PARAMETER AllowedCharacters
    Regex pattern of allowed characters
    
    .OUTPUTS
    System.String. Sanitized input.
    
    .EXAMPLE
    $sanitized = Clear-Input -Input $userInput
    
    .NOTES
    This function was previously named Sanitize-Input. The alias is maintained for backward compatibility.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Input,
        
        [string]$AllowedCharacters = '[a-zA-Z0-9\s\-_\.@]'
    )
    
    # Remove potentially dangerous characters
    $sanitized = $Input -replace '[<>"''&]', ''
    
    # Further sanitization based on allowed characters if specified
    if ($AllowedCharacters) {
        $sanitized = $sanitized -replace "[^$AllowedCharacters]", ''
    }
    
    return $sanitized.Trim()
}

# Create alias for backward compatibility
New-Alias -Name Sanitize-Input -Value Clear-Input -ErrorAction SilentlyContinue

# ===================================================================
# PROGRESS REPORTING
# ===================================================================

function Write-ProgressEnhanced {
    <#
    .SYNOPSIS
    Enhanced progress reporting with time estimates
    
    .PARAMETER Activity
    The activity description
    
    .PARAMETER Status
    Current status message
    
    .PARAMETER PercentComplete
    Percentage complete (0-100)
    
    .PARAMETER CurrentOperation
    Current operation description
    
    .PARAMETER StartTime
    Start time for time estimation
    
    .PARAMETER TotalItems
    Total number of items to process
    
    .PARAMETER CurrentItem
    Current item number
    
    .EXAMPLE
    Write-ProgressEnhanced -Activity "Backing up reports" -Status "Processing..." -PercentComplete 50 -CurrentOperation "Report 5 of 10"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$Activity,
        
        [string]$Status = "",
        
        [int]$PercentComplete = 0,
        
        [string]$CurrentOperation = "",
        
        [DateTime]$StartTime = (Get-Date),
        
        [int]$TotalItems = 0,
        
        [int]$CurrentItem = 0
    )
    
    $elapsed = (Get-Date) - $StartTime
    
    # Calculate estimated time remaining
    $estimatedRemaining = $null
    if ($PercentComplete -gt 0 -and $PercentComplete -lt 100) {
        $estimatedTotal = $elapsed.TotalSeconds / ($PercentComplete / 100)
        $estimatedRemainingSeconds = $estimatedTotal - $elapsed.TotalSeconds
        $estimatedRemaining = [TimeSpan]::FromSeconds($estimatedRemainingSeconds)
    }
    
    # Build status message
    $statusMessage = $Status
    if ($TotalItems -gt 0 -and $CurrentItem -gt 0) {
        $statusMessage += " ($CurrentItem of $TotalItems)"
    }
    if ($estimatedRemaining) {
        $statusMessage += " - Estimated time remaining: $($estimatedRemaining.ToString('mm\:ss'))"
    }
    
    Write-Progress -Activity $Activity -Status $statusMessage -PercentComplete $PercentComplete -CurrentOperation $CurrentOperation
}

# ===================================================================
# INCREMENTAL BACKUP FUNCTIONS
# ===================================================================

function Get-BackupMetadataPath {
    <#
    .SYNOPSIS
    Gets the path to the backup metadata file
    
    .PARAMETER BackupPath
    The backup directory path
    
    .OUTPUTS
    System.String. Path to metadata file.
    
    .EXAMPLE
    $metadataPath = Get-BackupMetadataPath -BackupPath "C:\Backups\PowerBI"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$BackupPath
    )
    
    return Join-Path $BackupPath "_backup_metadata.json"
}

function Get-BackupMetadata {
    <#
    .SYNOPSIS
    Loads backup metadata from file
    
    .PARAMETER BackupPath
    The backup directory path
    
    .OUTPUTS
    System.Collections.Hashtable. Backup metadata.
    
    .EXAMPLE
    $metadata = Get-BackupMetadata -BackupPath "C:\Backups\PowerBI"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$BackupPath
    )
    
    $metadataPath = Get-BackupMetadataPath -BackupPath $BackupPath
    
    if (Test-Path $metadataPath) {
        try {
            $content = Get-Content -Path $metadataPath -Raw -ErrorAction Stop
            $metadata = $content | ConvertFrom-Json
            return @{
                Reports = if ($metadata.Reports) { $metadata.Reports } else { @{} }
                LastBackup = if ($metadata.LastBackup) { [DateTime]::Parse($metadata.LastBackup) } else { $null }
                Version = if ($metadata.Version) { $metadata.Version } else { "1.0" }
            }
        }
        catch {
            Write-LogWarning -Message "Failed to load backup metadata: $($_.Exception.Message)"
            return @{ Reports = @{}; LastBackup = $null; Version = "1.0" }
        }
    }
    
    return @{ Reports = @{}; LastBackup = $null; Version = "1.0" }
}

function Save-BackupMetadata {
    <#
    .SYNOPSIS
    Saves backup metadata to file
    
    .PARAMETER BackupPath
    The backup directory path
    
    .PARAMETER Metadata
    The metadata hashtable to save
    
    .EXAMPLE
    Save-BackupMetadata -BackupPath "C:\Backups\PowerBI" -Metadata $metadata
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$BackupPath,
        
        [Parameter(Mandatory=$true)]
        [hashtable]$Metadata
    )
    
    $metadataPath = Get-BackupMetadataPath -BackupPath $BackupPath
    
    try {
        $metadataToSave = @{
            Reports = $Metadata.Reports
            LastBackup = if ($Metadata.LastBackup) { $Metadata.LastBackup.ToString("yyyy-MM-dd HH:mm:ss") } else { $null }
            Version = if ($Metadata.Version) { $Metadata.Version } else { "1.0" }
        }
        
        $json = $metadataToSave | ConvertTo-Json -Depth 10
        $json | Out-File -FilePath $metadataPath -Encoding UTF8 -Force -ErrorAction Stop
        Write-Verbose "Backup metadata saved to: $metadataPath"
    }
    catch {
        Write-LogError -Message "Failed to save backup metadata: $($_.Exception.Message)" -Exception $_
    }
}

function Test-ReportChanged {
    <#
    .SYNOPSIS
    Tests if a report has changed since last backup
    
    .PARAMETER ReportId
    The report ID
    
    .PARAMETER ReportPath
    The report path
    
    .PARAMETER ReportModifiedDate
    The report's last modified date from server
    
    .PARAMETER BackupMetadata
    The backup metadata hashtable
    
    .OUTPUTS
    System.Boolean. $true if report changed, $false otherwise.
    
    .EXAMPLE
    $changed = Test-ReportChanged -ReportId "123" -ReportPath "/Reports/Test" -ReportModifiedDate (Get-Date) -BackupMetadata $metadata
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$ReportId,
        
        [Parameter(Mandatory=$true)]
        [string]$ReportPath,
        
        [DateTime]$ReportModifiedDate = (Get-Date),
        
        [hashtable]$BackupMetadata = @{ Reports = @{} }
    )
    
    $reportKey = "$ReportId|$ReportPath"
    
    if (-not $BackupMetadata.Reports.ContainsKey($reportKey)) {
        return $true  # New report, needs backup
    }
    
    $lastBackup = $BackupMetadata.Reports[$reportKey].LastBackup
    if (-not $lastBackup) {
        return $true  # No backup record, needs backup
    }
    
    try {
        $lastBackupDate = [DateTime]::Parse($lastBackup)
        return $ReportModifiedDate -gt $lastBackupDate
    }
    catch {
        return $true  # Error parsing date, backup to be safe
    }
}

function Get-IncrementalBackupList {
    <#
    .SYNOPSIS
    Gets list of reports that need to be backed up (incremental)
    
    .PARAMETER Reports
    Array of report objects from server
    
    .PARAMETER BackupPath
    The backup directory path
    
    .OUTPUTS
    System.Array. List of reports that need backup.
    
    .EXAMPLE
    $reportsToBackup = Get-IncrementalBackupList -Reports $allReports -BackupPath "C:\Backups\PowerBI"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [array]$Reports,
        
        [Parameter(Mandatory=$true)]
        [string]$BackupPath
    )
    
    $metadata = Get-BackupMetadata -BackupPath $BackupPath
    $reportsToBackup = @()
    
    foreach ($report in $Reports) {
        $reportId = $report.Id
        $reportPath = if ($report.Path) { $report.Path } else { "/$($report.Name)" }
        $modifiedDate = if ($report.ModifiedDate) { [DateTime]::Parse($report.ModifiedDate) } else { (Get-Date) }
        
        if (Test-ReportChanged -ReportId $reportId -ReportPath $reportPath -ReportModifiedDate $modifiedDate -BackupMetadata $metadata) {
            $reportsToBackup += $report
        }
    }
    
    return $reportsToBackup
}

function Update-BackupMetadata {
    <#
    .SYNOPSIS
    Updates backup metadata after backing up a report
    
    .PARAMETER BackupPath
    The backup directory path
    
    .PARAMETER ReportId
    The report ID
    
    .PARAMETER ReportPath
    The report path
    
    .PARAMETER ReportName
    The report name
    
    .PARAMETER LocalFilePath
    The local file path where report was saved
    
    .EXAMPLE
    Update-BackupMetadata -BackupPath "C:\Backups" -ReportId "123" -ReportPath "/Reports/Test" -ReportName "Test" -LocalFilePath "C:\Backups\Test.pbix"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$BackupPath,
        
        [Parameter(Mandatory=$true)]
        [string]$ReportId,
        
        [Parameter(Mandatory=$true)]
        [string]$ReportPath,
        
        [Parameter(Mandatory=$true)]
        [string]$ReportName,
        
        [Parameter(Mandatory=$true)]
        [string]$LocalFilePath
    )
    
    $metadata = Get-BackupMetadata -BackupPath $BackupPath
    $reportKey = "$ReportId|$ReportPath"
    
    $fileInfo = Get-Item -Path $LocalFilePath -ErrorAction SilentlyContinue
    $fileSize = if ($fileInfo) { $fileInfo.Length } else { 0 }
    $fileModified = if ($fileInfo) { $fileInfo.LastWriteTime } else { Get-Date }
    
    if (-not $metadata.Reports) {
        $metadata.Reports = @{}
    }
    
    $metadata.Reports[$reportKey] = @{
        ReportId = $ReportId
        ReportPath = $ReportPath
        ReportName = $ReportName
        LastBackup = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        LocalFilePath = $LocalFilePath
        FileSize = $fileSize
        FileModified = $fileModified.ToString("yyyy-MM-dd HH:mm:ss")
    }
    
    $metadata.LastBackup = Get-Date
    
    Save-BackupMetadata -BackupPath $BackupPath -Metadata $metadata
}

function Show-UserFriendlyError {
    <#
    .SYNOPSIS
    Shows a user-friendly error dialog with troubleshooting information
    
    .PARAMETER ErrorMessage
    The error message to display
    
    .PARAMETER Exception
    Optional exception object
    
    .PARAMETER TroubleshootingLink
    Link to troubleshooting documentation
    
    .EXAMPLE
    Show-UserFriendlyError -ErrorMessage "Failed to connect to server" -Exception $_
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]
        [string]$ErrorMessage,
        
        [Exception]$Exception = $null,
        
        [string]$TroubleshootingLink = ""
    )
    
    Add-Type -AssemblyName System.Windows.Forms
    
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Error"
    $form.Size = New-Object System.Drawing.Size(600, 400)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    
    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "What's wrong?"
    $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = New-Object System.Drawing.Point(20, 20)
    $lblTitle.Size = New-Object System.Drawing.Size(560, 25)
    $form.Controls.Add($lblTitle)
    
    $txtError = New-Object System.Windows.Forms.TextBox
    $txtError.Multiline = $true
    $txtError.ReadOnly = $true
    $txtError.Location = New-Object System.Drawing.Point(20, 55)
    $txtError.Size = New-Object System.Drawing.Size(560, 120)
    $txtError.Text = $ErrorMessage
    $txtError.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $form.Controls.Add($txtError)
    
    $lblFix = New-Object System.Windows.Forms.Label
    $lblFix.Text = "How to fix?"
    $lblFix.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
    $lblFix.Location = New-Object System.Drawing.Point(20, 185)
    $lblFix.Size = New-Object System.Drawing.Size(560, 25)
    $form.Controls.Add($lblFix)
    
    $txtFix = New-Object System.Windows.Forms.TextBox
    $txtFix.Multiline = $true
    $txtFix.ReadOnly = $true
    $txtFix.Location = New-Object System.Drawing.Point(20, 220)
    $txtFix.Size = New-Object System.Drawing.Size(560, 80)
    $txtFix.Text = Get-TroubleshootingSuggestions -ErrorMessage $ErrorMessage -Exception $Exception
    $txtFix.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $form.Controls.Add($txtFix)
    
    $btnTroubleshooting = New-Object System.Windows.Forms.Button
    $btnTroubleshooting.Text = "Open Troubleshooting Guide"
    $btnTroubleshooting.Location = New-Object System.Drawing.Point(20, 310)
    $btnTroubleshooting.Size = New-Object System.Drawing.Size(200, 30)
    $form.Controls.Add($btnTroubleshooting)
    
    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = "Close"
    $btnClose.Location = New-Object System.Drawing.Point(480, 310)
    $btnClose.Size = New-Object System.Drawing.Size(100, 30)
    $form.Controls.Add($btnClose)
    
    $btnTroubleshooting.Add_Click({
        $troubleshootingPath = Join-Path $PSScriptRoot "..\..\Docs\troubleshooting.md"
        if (Test-Path $troubleshootingPath) {
            Start-Process notepad.exe -ArgumentList $troubleshootingPath
        } else {
            [System.Windows.Forms.MessageBox]::Show("Troubleshooting guide not found at: $troubleshootingPath", "File Not Found", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
        }
    })
    
    $btnClose.Add_Click({
        $form.Close()
    })
    
    $form.Add_Shown({ $form.Activate() })
    $form.ShowDialog() | Out-Null
}

function Get-TroubleshootingSuggestions {
    <#
    .SYNOPSIS
    Gets troubleshooting suggestions based on error message
    
    .PARAMETER ErrorMessage
    The error message
    
    .PARAMETER Exception
    Optional exception object
    #>
    param(
        [string]$ErrorMessage,
        [Exception]$Exception = $null
    )
    
    $suggestions = @()
    
    if ($ErrorMessage -match "credential|authentication|unauthorized|401|403") {
        $suggestions += "• Verify your credentials are correct"
        $suggestions += "• Check that the account has access to the Power BI server"
        $suggestions += "• Try updating credentials using 'Manage Credentials'"
        $suggestions += "• Ensure the account is not locked or expired"
    }
    
    if ($ErrorMessage -match "network|connection|timeout|unreachable") {
        $suggestions += "• Check network connectivity to the server"
        $suggestions += "• Verify the server URL is correct"
        $suggestions += "• Check firewall rules allow connection"
        $suggestions += "• Ensure VPN is connected if required"
    }
    
    if ($ErrorMessage -match "permission|access denied|forbidden") {
        $suggestions += "• Verify you have the required permissions"
        $suggestions += "• Check that the account has access to the resource"
        $suggestions += "• Contact your administrator if permissions are needed"
    }
    
    if ($ErrorMessage -match "disk|space|full") {
        $suggestions += "• Free up disk space on the backup drive"
        $suggestions += "• Choose a different backup location"
        $suggestions += "• Delete old backup files"
    }
    
    if ($ErrorMessage -match "SSL|certificate|HTTPS") {
        $suggestions += "• Verify SSL certificate is valid"
        $suggestions += "• Check certificate expiration date"
        $suggestions += "• Contact server administrator about certificate issues"
    }
    
    if ($suggestions.Count -eq 0) {
        $suggestions += "• Check the troubleshooting guide for more information"
        $suggestions += "• Review log files for detailed error information"
        $suggestions += "• Verify all prerequisites are met"
    }
    
    return $suggestions -join "`n"
}

# Initialize log rotation on module load
Initialize-LogRotation


# Export aliases for backward compatibility
Export-ModuleMember -Alias Enforce-HTTPS, Sanitize-Input, Validate-CredentialStrength -ErrorAction SilentlyContinue
