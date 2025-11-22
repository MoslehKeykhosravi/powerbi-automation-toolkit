#
# Module manifest for 'PowerBI-Common'
# Common functions and utilities for Power BI Automation Suite
#

@{

# Script module or binary module file associated with this manifest.
RootModule = 'PowerBI-Common.psm1'

# Version number of this module.
ModuleVersion = '1.0.0'

# ID used to uniquely identify this module
GUID = 'a1b2c3d4-e5f6-7890-abcd-ef1234567890'

# Author of this module
Author = 'Power BI Automation Team'

# Company or vendor of this module
CompanyName = 'Unknown'

# Copyright statement for this module
Copyright = '(c) 2024. All rights reserved.'

# Description of the functionality provided by this module
Description = 'Common functions and utilities for Power BI Automation Suite including error handling, logging, configuration management, and security functions.'

# Minimum version of the Windows PowerShell engine required by this module
PowerShellVersion = '5.1'

# Functions to export from this module
FunctionsToExport = @(
    'Get-ScriptDirectory',
    'Get-EnvValue',
    'Get-LastUsedConfigPath',
    'Save-LastUsedConfigPath',
    'Test-IsAdministrator',
    'Get-PBIConfiguration',
    'Clear-ConfigurationCache',
    'Get-CachedConfiguration',
    'Write-LogError',
    'Write-LogInfo',
    'Write-LogWarning',
    'Get-LogDirectory',
    'Invoke-SafeCommand',
    'New-ErrorRecord',
    'Format-ErrorMessage',
    'Get-ErrorContext',
    'Invoke-RestMethodWithRetry',
    'Invoke-WebRequestWithRetry',
    'Get-RetryDelay',
    'Test-NetworkConnectivity',
    'Test-CredentialValidity',
    'Test-DiskSpace',
    'Test-RequiredPermissions',
    'Invoke-HealthCheck',
    'Initialize-LogRotation',
    'Remove-OldLogs',
    'Compress-OldLogs',
    'Test-CredentialExpiration',
    'Get-CredentialRotationReminder',
    'Test-CredentialStrength',
    'Test-SSLCertificate',
    'Set-HTTPSUri',
    'Test-CertificatePinning',
    'Write-AuditLog',
    'Test-EmailAddress',
    'Test-UrlFormat',
    'Test-PathFormat',
    'Clear-Input',
    'Write-ProgressEnhanced',
    'Get-BackupMetadataPath',
    'Get-BackupMetadata',
    'Save-BackupMetadata',
    'Test-ReportChanged',
    'Get-IncrementalBackupList',
    'Update-BackupMetadata',
    'Show-UserFriendlyError',
    'Get-TroubleshootingSuggestions'
)

# Cmdlets to export from this module
CmdletsToExport = @()

# Variables to export from this module
VariablesToExport = @()

# Aliases to export from this module (for backward compatibility with renamed functions)
AliasesToExport = @(
    'Enforce-HTTPS',
    'Sanitize-Input',
    'Validate-CredentialStrength'
)

}

