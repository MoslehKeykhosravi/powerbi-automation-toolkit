# Power BI Automation - API Documentation

This directory contains API documentation for all functions in the Power BI Automation Suite.

## Generating Documentation

To generate API documentation from comment-based help:

```powershell
# Install PlatyPS if not already installed
Install-Module -Name PlatyPS -Scope CurrentUser -Force

# Generate markdown documentation
Import-Module PlatyPS
New-MarkdownHelp -Module PowerBI-Common -OutputFolder "Docs\API\PowerBI-Common" -Force

# Generate external help (MAML)
New-ExternalHelp -Path "Docs\API\PowerBI-Common" -OutputPath "Modules\PowerBI-Common\en-US" -Force
```

## Manual Documentation

Since PlatyPS requires the module to be installed, you can also manually review the comment-based help:

```powershell
# View help for a function
Get-Help Get-EnvValue -Full

# View all functions in module
Get-Command -Module PowerBI-Common

# Export help to markdown
Get-Help Get-EnvValue -Full | Out-File "Docs\API\Get-EnvValue.md"
```

## Function Categories

### Configuration Management
- `Get-PBIConfiguration` - Load configuration with caching
- `Clear-ConfigurationCache` - Clear configuration cache
- `Get-CachedConfiguration` - Get cached configuration
- `Get-LastUsedConfigPath` - Get persisted config path
- `Save-LastUsedConfigPath` - Save config path

### Logging
- `Write-LogInfo` - Write informational log
- `Write-LogWarning` - Write warning log
- `Write-LogError` - Write error log
- `Get-LogDirectory` - Get log directory path
- `Initialize-LogRotation` - Initialize log rotation
- `Remove-OldLogs` - Remove old logs
- `Compress-OldLogs` - Compress old logs

### Error Handling
- `Invoke-SafeCommand` - Safe command execution wrapper
- `New-ErrorRecord` - Create structured error record
- `Format-ErrorMessage` - Format user-friendly error message
- `Get-ErrorContext` - Extract error context
- `Show-UserFriendlyError` - Show error dialog with troubleshooting

### Retry Logic
- `Invoke-RestMethodWithRetry` - REST method with retry
- `Invoke-WebRequestWithRetry` - Web request with retry
- `Get-RetryDelay` - Calculate exponential backoff delay

### Health Checks
- `Test-NetworkConnectivity` - Test network connectivity
- `Test-CredentialValidity` - Test credential validity
- `Test-DiskSpace` - Test available disk space
- `Test-RequiredPermissions` - Test required permissions
- `Invoke-HealthCheck` - Run comprehensive health checks

### Security
- `Test-CredentialExpiration` - Check credential expiration
- `Get-CredentialRotationReminder` - Get rotation reminder
- `Test-CredentialStrength` - Test password strength (alias: Validate-CredentialStrength)
- `Test-SSLCertificate` - Test SSL certificate
- `Set-HTTPSUri` - Enforce HTTPS URLs (alias: Enforce-HTTPS)
- `Test-CertificatePinning` - Test certificate pinning
- `Write-AuditLog` - Write audit log entry

### Input Validation
- `Test-EmailAddress` - Validate email format
- `Test-UrlFormat` - Validate URL format
- `Test-PathFormat` - Validate path format
- `Clear-Input` - Sanitize user input (alias: Sanitize-Input)

### Backup Management
- `Get-BackupMetadataPath` - Get backup metadata file path
- `Get-BackupMetadata` - Load backup metadata
- `Save-BackupMetadata` - Save backup metadata
- `Test-ReportChanged` - Test if report changed
- `Get-IncrementalBackupList` - Get list of reports to backup
- `Update-BackupMetadata` - Update metadata after backup

### Progress Reporting
- `Write-ProgressEnhanced` - Enhanced progress with time estimates

### Utilities
- `Get-ScriptDirectory` - Get script directory
- `Get-EnvValue` - Get environment variable
- `Test-IsAdministrator` - Check admin privileges
- `Get-TroubleshootingSuggestions` - Get troubleshooting suggestions

## Usage Examples

See individual function help for detailed examples:

```powershell
Get-Help Get-EnvValue -Examples
Get-Help Invoke-RestMethodWithRetry -Examples
Get-Help Invoke-HealthCheck -Examples
```

## Module Information

```powershell
Get-Module PowerBI-Common | Select-Object Name, Version, Author, Description
```
