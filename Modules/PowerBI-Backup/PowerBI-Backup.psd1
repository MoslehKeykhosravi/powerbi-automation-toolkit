#
# Module manifest for 'PowerBI-Backup'
# Functions for Power BI Report Server backup operations
#

@{

# Script module or binary module file associated with this manifest.
RootModule = 'PowerBI-Backup.psm1'

# Version number of this module.
ModuleVersion = '1.0.0'

# ID used to uniquely identify this module
GUID = 'b2c3d4e5-f6a7-8901-bcde-f12345678901'

# Author of this module
Author = 'Power BI Automation Team'

# Company or vendor of this module
CompanyName = 'Unknown'

# Copyright statement for this module
Copyright = '(c) 2024. All rights reserved.'

# Description of the functionality provided by this module
Description = 'Functions for Power BI Report Server backup operations including server configuration, credential management, and report backup.'

# Minimum version of the Windows PowerShell engine required by this module
PowerShellVersion = '5.1'

# Functions to export from this module
FunctionsToExport = @(
    'Initialize-ServerConfig',
    'Test-ServerCredentials',
    'Get-SharedCredential',
    'Get-ServerCredential',
    'Add-PBIServer',
    'Show-ConfiguredServers',
    'Find-PBIServer',
    'Remove-PBIServer',
    'Show-AddServerDialog',
    'Get-ReportFile',
    'Backup-PBIServer'
)

# Cmdlets to export from this module
CmdletsToExport = @()

# Variables to export from this module
VariablesToExport = @()

# Aliases to export from this module
AliasesToExport = @()

# Modules that must be imported into the global environment prior to importing this module
# RequiredModules = @('PowerBI-Common')  # Commented out - loaded manually in entry script

}

