#
# Module manifest for 'PowerBI-Permissions'
# Functions for managing Power BI report permissions
#

@{

RootModule = 'PowerBI-Permissions.psm1'
ModuleVersion = '1.0.0'
GUID = 'e5f6a7b8-c9d0-1234-ef56-345678901234'
Author = 'Power BI Automation Team'
CompanyName = 'Unknown'
Copyright = '(c) 2024. All rights reserved.'
Description = 'Functions for managing user and group permissions on Power BI reports.'
PowerShellVersion = '5.1'

FunctionsToExport = @(
    'Get-SharedCredential',
    'Get-ADUsersAndGroups',
    'Get-ReportsFromServer',
    'Get-ItemPolicies',
    'Get-ReportUsers',
    'Rename-ReportItem',
    'Set-ItemPolicy',
    'Get-RoleObject',
    'Get-RoleObjects',
    'Update-TreeViewFromReports',
    'Get-SelectedReportNodes',
    'Get-SelectedReportsAndFolders',
    'Set-AllReportNodesChecked',
    'Set-NodesByTypeChecked',
    'Set-AllNodesExpanded',
    'Select-ParentFolders',
    'Close-AllNodes',
    'Set-AllDescendantNodesChecked',
    'Set-AllDescendantNodesCheckedBulk',
    'Search-ReportNodes',
    'Clear-SearchHighlight',
    'Show-ReportPermissionsGUI',
    'Add-SystemIcon',
    'Select-AllVisibleNodes',
    'Select-ParentsOfCheckedReports',
    'Select-ParentsOfAllCheckedReports'
)

RequiredModules = @('PowerBI-Common')

}

