#
# Module manifest for 'PowerBI-Email'
# Functions for email notifications
#

@{

RootModule = 'PowerBI-Email.psm1'
ModuleVersion = '1.0.0'
GUID = 'd4e5f6a7-b8c9-0123-def4-234567890123'
Author = 'Power BI Automation Team'
CompanyName = 'Unknown'
Copyright = '(c) 2024. All rights reserved.'
Description = 'Functions for sending email notifications for Power BI backup operations.'
PowerShellVersion = '5.1'

FunctionsToExport = @(
    'Get-EmailConfigPath',
    'Import-EmailConfig',
    'Export-EmailConfig',
    'Get-EmailAddress',
    'Get-FromEmailCredential',
    'Set-FromEmailCredential',
    'Find-LatestSummaryFile',
    'Get-EmailFormat',
    'Send-SummaryEmail',
    'Show-EmailSenderDialog'
)

RequiredModules = @('PowerBI-Common')

}

