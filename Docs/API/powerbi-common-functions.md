# PowerBI-Common Module - Function Reference

This document provides a quick reference for all functions in the PowerBI-Common module.

## Utility Functions

### Get-ScriptDirectory
Gets the directory where the current script is located.

**Usage:**
```powershell
$scriptDir = Get-ScriptDirectory
```

### Get-EnvValue
Gets an environment variable value with optional default.

**Parameters:**
- `Key` (string, required) - Environment variable key
- `DefaultValue` (string) - Default value if not set

**Usage:**
```powershell
$configPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
if ([string]::IsNullOrWhiteSpace($configPath)) {
    throw "DEFAULT_CONFIG_PATH must be set in .env file"
}
```

### Get-LastUsedConfigPath
Retrieves the last used config path from local user settings.

**Usage:**
```powershell
$lastPath = Get-LastUsedConfigPath
```

### Save-LastUsedConfigPath
Saves the last used config path to local user settings.

**Parameters:**
- `ConfigPath` (string, required) - Path to save

**Usage:**
```powershell
Save-LastUsedConfigPath -ConfigPath $env:DEFAULT_CONFIG_PATH
```

### Test-IsAdministrator
Checks if the current PowerShell session is running with administrator privileges.

**Usage:**
```powershell
if (Test-IsAdministrator) {
    Write-Host "Running as administrator"
}
```

## Configuration Management

### Get-PBIConfiguration
Loads Power BI configuration from XML file with caching.

**Parameters:**
- `ConfigPath` (string, required) - Path to configuration file
- `ForceRefresh` (switch) - Force reload from file

**Usage:**
```powershell
$config = Get-PBIConfiguration -ConfigPath $env:DEFAULT_CONFIG_PATH
```

### Clear-ConfigurationCache
Clears the configuration cache.

**Usage:**
```powershell
Clear-ConfigurationCache
```

## Logging Functions

### Write-LogInfo
Writes an informational log message.

**Parameters:**
- `Message` (string, required) - Message to log
- `LogFile` (string) - Optional log file path

**Usage:**
```powershell
Write-LogInfo -Message "Backup started successfully"
```

### Write-LogWarning
Writes a warning log message.

**Parameters:**
- `Message` (string, required) - Warning message
- `LogFile` (string) - Optional log file path

**Usage:**
```powershell
Write-LogWarning -Message "Disk space is running low"
```

### Write-LogError
Writes an error log message.

**Parameters:**
- `Message` (string, required) - Error message
- `Exception` (Exception) - Optional exception object
- `LogFile` (string) - Optional log file path

**Usage:**
```powershell
Write-LogError -Message "Failed to connect" -Exception $_
```

### Get-LogDirectory
Gets the log directory path.

**Usage:**
```powershell
$logDir = Get-LogDirectory
```

## Error Handling

### Invoke-SafeCommand
Safely executes a script block with standardized error handling.

**Parameters:**
- `ScriptBlock` (scriptblock, required) - Script block to execute
- `ErrorMessage` (string) - Custom error message
- `ContinueOnError` (switch) - Return null on error instead of throwing
- `LogFile` (string) - Optional log file path

**Usage:**
```powershell
$result = Invoke-SafeCommand -ScriptBlock { Get-Process -Name "Notepad" } -ErrorMessage "Failed to get process" -ContinueOnError
```

### Format-ErrorMessage
Formats an error message in a user-friendly way.

**Parameters:**
- `Exception` (Exception, required) - Exception to format
- `IncludeStackTrace` (switch) - Include stack trace

**Usage:**
```powershell
$friendlyMessage = Format-ErrorMessage -Exception $_ -IncludeStackTrace:$false
```

## Retry Logic

### Invoke-RestMethodWithRetry
Invokes RestMethod with retry logic and exponential backoff.

**Parameters:**
- `Uri` (string, required) - URI to call
- `Credential` (PSCredential) - Optional credential
- `Headers` (hashtable) - Optional headers
- `MaxRetries` (int) - Maximum retry attempts (default: 3)
- `BaseDelaySeconds` (int) - Base delay for backoff (default: 2)

**Usage:**
```powershell
$result = Invoke-RestMethodWithRetry -Uri "https://server/api/endpoint" -Credential $cred -MaxRetries 3
```

### Invoke-WebRequestWithRetry
Invokes WebRequest with retry logic and exponential backoff.

**Parameters:** Same as Invoke-RestMethodWithRetry

**Usage:**
```powershell
$response = Invoke-WebRequestWithRetry -Uri "https://server/api/endpoint" -Credential $cred
```

### Get-RetryDelay
Calculates exponential backoff delay for retry operations.

**Parameters:**
- `AttemptNumber` (int, required) - Current attempt (1-based)
- `BaseDelaySeconds` (int) - Base delay in seconds (default: 2)

**Usage:**
```powershell
$delay = Get-RetryDelay -AttemptNumber 2 -BaseDelaySeconds 2
```

## Health Checks

### Invoke-HealthCheck
Runs comprehensive health checks before operations.

**Parameters:**
- `Servers` (string[]) - Array of server URIs to check
- `Credential` (PSCredential) - Credential to test
- `BackupPath` (string) - Backup path to check
- `SkipNetworkCheck` (switch) - Skip network connectivity checks

**Usage:**
```powershell
$health = Invoke-HealthCheck -Servers @("https://server1.com") -Credential $cred -BackupPath "C:\Backups"
```

### Test-NetworkConnectivity
Tests network connectivity to a server.

**Parameters:**
- `Uri` (string, required) - URI to test
- `TimeoutSeconds` (int) - Timeout in seconds (default: 10)

**Usage:**
```powershell
if (Test-NetworkConnectivity -Uri "https://server.com") {
    Write-Host "Server is reachable"
}
```

### Test-CredentialValidity
Tests if credentials are valid for a given server.

**Parameters:**
- `Uri` (string, required) - Server URI
- `Credential` (PSCredential, required) - Credential to test

**Usage:**
```powershell
if (Test-CredentialValidity -Uri "https://server.com" -Credential $cred) {
    Write-Host "Credentials are valid"
}
```

### Test-DiskSpace
Tests if sufficient disk space is available.

**Parameters:**
- `Path` (string, required) - Path to check
- `MinimumGB` (double) - Minimum required space in GB (default: 10)

**Usage:**
```powershell
if (Test-DiskSpace -Path "C:\Backups" -MinimumGB 10) {
    Write-Host "Sufficient disk space"
}
```

## Log Rotation

### Initialize-LogRotation
Initializes log rotation on startup.

**Usage:**
```powershell
Initialize-LogRotation
```

### Remove-OldLogs
Removes logs older than the retention period.

**Parameters:**
- `LogDirectory` (string, required) - Directory containing logs
- `RetentionDays` (int) - Number of days to retain (default: 30)

**Usage:**
```powershell
Remove-OldLogs -LogDirectory "C:\Logs" -RetentionDays 30
```

### Compress-OldLogs
Compresses logs older than specified days.

**Parameters:**
- `LogDirectory` (string, required) - Directory containing logs
- `CompressAfterDays` (int) - Days after which to compress (default: 7)

**Usage:**
```powershell
Compress-OldLogs -LogDirectory "C:\Logs" -CompressAfterDays 7
```

## Security Functions

### Test-SSLCertificate
Tests SSL certificate validity for a URI.

**Parameters:**
- `Uri` (string, required) - URI to test

**Usage:**
```powershell
$certCheck = Test-SSLCertificate -Uri "https://server.com"
```

### Set-HTTPSUri
Ensures a URI uses HTTPS (converts HTTP to HTTPS).

**Parameters:**
- `Uri` (string, required) - URI to check/enforce
- `ThrowOnHttp` (switch) - Throw error if HTTP

**Usage:**
```powershell
$httpsUri = Set-HTTPSUri -Uri "http://server.com" -ThrowOnHttp
```

**Note:** `Enforce-HTTPS` is available as an alias for backward compatibility.

### Write-AuditLog
Writes an audit log entry for security-sensitive operations.

**Parameters:**
- `Action` (string, required) - Action being audited
- `Details` (string) - Additional details
- `User` (string) - User performing action (defaults to current user)

**Usage:**
```powershell
Write-AuditLog -Action "CredentialUpdated" -Details "Updated shared credentials"
```

## Input Validation

### Test-EmailAddress
Validates an email address format.

**Parameters:**
- `EmailAddress` (string, required) - Email to validate

**Usage:**
```powershell
if (Test-EmailAddress -EmailAddress "user@example.com") {
    Write-Host "Valid email"
}
```

### Test-UrlFormat
Validates a URL format.

**Parameters:**
- `Url` (string, required) - URL to validate

**Usage:**
```powershell
if (Test-UrlFormat -Url "https://server.com") {
    Write-Host "Valid URL"
}
```

### Test-PathFormat
Validates a file system path format.

**Parameters:**
- `Path` (string, required) - Path to validate

**Usage:**
```powershell
if (Test-PathFormat -Path "C:\Backups") {
    Write-Host "Valid path"
}
```

### Clear-Input
Sanitizes user input to prevent injection attacks (removes dangerous characters).

**Parameters:**
- `Input` (string, required) - Input to sanitize
- `AllowedCharacters` (string) - Regex pattern of allowed characters

**Usage:**
```powershell
$sanitized = Clear-Input -Input $userInput
```

**Note:** `Sanitize-Input` is available as an alias for backward compatibility.

## Progress Reporting

### Write-ProgressEnhanced
Enhanced progress reporting with time estimates.

**Parameters:**
- `Activity` (string, required) - Activity description
- `Status` (string) - Current status
- `PercentComplete` (int) - Percentage complete (0-100)
- `CurrentOperation` (string) - Current operation
- `StartTime` (DateTime) - Start time for estimation
- `TotalItems` (int) - Total items to process
- `CurrentItem` (int) - Current item number

**Usage:**
```powershell
Write-ProgressEnhanced -Activity "Backing up reports" -Status "Processing..." -PercentComplete 50 -CurrentOperation "Report 5 of 10" -TotalItems 10 -CurrentItem 5
```

## Incremental Backup Functions

### Get-BackupMetadata
Loads backup metadata from file.

**Parameters:**
- `BackupPath` (string, required) - Backup directory path

**Usage:**
```powershell
$metadata = Get-BackupMetadata -BackupPath "C:\Backups\PowerBI"
```

### Test-ReportChanged
Tests if a report has changed since last backup.

**Parameters:**
- `ReportId` (string, required) - Report ID
- `ReportPath` (string, required) - Report path
- `ReportModifiedDate` (DateTime) - Report's last modified date
- `BackupMetadata` (hashtable) - Backup metadata

**Usage:**
```powershell
$changed = Test-ReportChanged -ReportId "123" -ReportPath "/Reports/Test" -ReportModifiedDate (Get-Date) -BackupMetadata $metadata
```

### Get-IncrementalBackupList
Gets list of reports that need to be backed up (incremental).

**Parameters:**
- `Reports` (array, required) - Array of report objects
- `BackupPath` (string, required) - Backup directory path

**Usage:**
```powershell
$reportsToBackup = Get-IncrementalBackupList -Reports $allReports -BackupPath "C:\Backups\PowerBI"
```

### Update-BackupMetadata
Updates backup metadata after backing up a report.

**Parameters:**
- `BackupPath` (string, required) - Backup directory path
- `ReportId` (string, required) - Report ID
- `ReportPath` (string, required) - Report path
- `ReportName` (string, required) - Report name
- `LocalFilePath` (string, required) - Local file path

**Usage:**
```powershell
Update-BackupMetadata -BackupPath "C:\Backups" -ReportId "123" -ReportPath "/Reports/Test" -ReportName "Test" -LocalFilePath "C:\Backups\Test.pbix"
```

## Getting Help

For detailed help on any function:

```powershell
Import-Module .\Modules\PowerBI-Common\PowerBI-Common.psm1
Get-Help <FunctionName> -Full
Get-Help <FunctionName> -Examples
```

