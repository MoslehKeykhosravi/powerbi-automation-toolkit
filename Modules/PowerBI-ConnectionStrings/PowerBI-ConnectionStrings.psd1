#
# Module manifest for 'PowerBI-ConnectionStrings'
# Functions for extracting and importing Power BI connection strings
#

@{

RootModule = 'PowerBI-ConnectionStrings.psm1'
ModuleVersion = '1.0.0'
GUID = 'c3d4e5f6-a7b8-9012-cdef-123456789012'
Author = 'Power BI Automation Team'
CompanyName = 'Unknown'
Copyright = '(c) 2024. All rights reserved.'
Description = 'Functions for extracting connection strings from Power BI reports and importing them to SQL Server.'
PowerShellVersion = '5.1'

FunctionsToExport = @(
    'Get-SharedCredential',
    'Get-ServerCredential',
    'Get-ReportAccessSummary',
    'Save-ReportAccessSummary',
    'ConvertFrom-ConnectionString',
    'Get-ConnectionStringsFromServer',
    'Save-SqlServerConfig',
    'Get-SqlServerConfig',
    'Write-SqlImportLog',
    'Test-SqlServerConnection',
    'Import-ConnectionStringsToSql',
    'Show-ConnectionStringsGUI'
)

RequiredModules = @('PowerBI-Common')

}

