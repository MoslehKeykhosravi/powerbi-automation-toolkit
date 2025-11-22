# ===================================================================
# PowerBI-ConnectionStrings Module
# Extracted from PowerBI-ConnectionStrings.ps1
# ===================================================================

# Import required modules
$ModuleRoot = $PSScriptRoot
$CommonModulePath = Join-Path (Split-Path $ModuleRoot -Parent) "PowerBI-Common\PowerBI-Common.psm1"
if (Test-Path $CommonModulePath) {
    Import-Module $CommonModulePath -Force -ErrorAction SilentlyContinue
}

# ===================================================================
# FUNCTIONS
# ===================================================================

function Get-SharedCredential {
    param(
        [string]$ConfigPath,
        [switch]$ForceRefresh
    )
    
    $credentialTarget = "PBI_Backup_Shared"
    
    if (-not $ForceRefresh) {
        try {
            $credential = Get-StoredCredential -Target $credentialTarget -ErrorAction Stop
            if ($credential) {
                Write-Host "✓ Using stored shared credentials" -ForegroundColor Green
                return $credential
            }
        }
        catch {
            # Prefer local user AppData location for XML fallback
            $localCredDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
            $localCredFile = Join-Path $localCredDir "shared.cred.xml"
            if (Test-Path $localCredFile) {
                try {
                    $credential = Import-Clixml -Path $localCredFile
                    if ($credential -and ($credential -is [System.Management.Automation.PSCredential])) {
                        Write-Host "✓ Using local shared credential file" -ForegroundColor Yellow
                        return $credential
                    }
                }
                catch {
                    Write-Host "⚠ Could not read local shared credential file" -ForegroundColor Yellow
                }
            }
            # Backward compatibility: legacy file next to config
            $legacyCredFile = Join-Path (Split-Path $ConfigPath -Parent) "shared.cred.xml"
            if (Test-Path $legacyCredFile) {
                try {
                    $credential = Import-Clixml -Path $legacyCredFile
                    if ($credential -and ($credential -is [System.Management.Automation.PSCredential])) {
                        Write-Host "✓ Using legacy shared credential file" -ForegroundColor Yellow
                        return $credential
                    }
                }
                catch {
                    Write-Host "⚠ Could not read legacy shared credential file" -ForegroundColor Yellow
                }
            }
        }
    }
    
    Write-Host "`n=== SHARED CREDENTIALS REQUIRED ===" -ForegroundColor Yellow
    Write-Host "These credentials will be used for ALL configured Power BI servers" -ForegroundColor Cyan
    
    $credential = Get-Credential -Message "Enter shared credentials for all Power BI servers"
    if (-not $credential) {
        throw "No shared credentials provided. Setup aborted."
    }
    
    try {
        $setCmd = Get-Command -Name Set-StoredCredential -ErrorAction SilentlyContinue
        $newCmd = Get-Command -Name New-StoredCredential -ErrorAction SilentlyContinue

        if ($setCmd) {
            Set-StoredCredential -Target $credentialTarget -Credential $credential -Persist LocalMachine
            Write-Host "✓ Shared credentials saved to Windows Credential Manager" -ForegroundColor Green
        }
        elseif ($newCmd) {
            $net = $credential.GetNetworkCredential()
            New-StoredCredential -Target $credentialTarget -UserName $net.UserName -Password $net.Password -Persist LocalMachine | Out-Null
            Write-Host "✓ Shared credentials saved to Windows Credential Manager" -ForegroundColor Green
        }
        else {
            throw "CredentialManager module not available"
        }

        if (Test-Path $ConfigPath) {
            $servers = Import-Clixml -Path $ConfigPath
            $servers.GlobalSettings.SharedCredentials.UserName = $credential.UserName
            $servers.GlobalSettings.SharedCredentials.IsConfigured = $true
            $servers.GlobalSettings.SharedCredentials.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            $servers | Export-Clixml -Path $ConfigPath
        }

        return $credential
    }
    catch {
        try {
            $setCmd = Get-Command -Name Set-StoredCredential -ErrorAction SilentlyContinue
            $newCmd = Get-Command -Name New-StoredCredential -ErrorAction SilentlyContinue

            if ($setCmd) {
                Set-StoredCredential -Target $credentialTarget -Credential $credential -Persist Enterprise
                Write-Host "✓ Shared credentials saved to Windows Credential Manager (Enterprise)" -ForegroundColor Green
            }
            elseif ($newCmd) {
                $net = $credential.GetNetworkCredential()
                New-StoredCredential -Target $credentialTarget -UserName $net.UserName -Password $net.Password -Persist Enterprise | Out-Null
                Write-Host "✓ Shared credentials saved to Windows Credential Manager (Enterprise)" -ForegroundColor Green
            }

            if (Test-Path $ConfigPath) {
                $servers = Import-Clixml -Path $ConfigPath
                $servers.GlobalSettings.SharedCredentials.UserName = $credential.UserName
                $servers.GlobalSettings.SharedCredentials.IsConfigured = $true
                $servers.GlobalSettings.SharedCredentials.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                $servers | Export-Clixml -Path $ConfigPath
            }

            return $credential
        }
        catch {
            Write-Host "⚠ Windows Credential Manager not available, using XML file (less secure)" -ForegroundColor Yellow
            $localCredDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
            if (-not (Test-Path $localCredDir)) { New-Item -ItemType Directory -Path $localCredDir -Force | Out-Null }
            $credFile = Join-Path $localCredDir "shared.cred.xml"
            $credential | Export-Clixml -Path $credFile

            if (Test-Path $ConfigPath) {
                $servers = Import-Clixml -Path $ConfigPath
                $servers.GlobalSettings.SharedCredentials.UserName = $credential.UserName
                $servers.GlobalSettings.SharedCredentials.IsConfigured = $true
                $servers.GlobalSettings.SharedCredentials.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                $servers | Export-Clixml -Path $ConfigPath
            }

            Write-Host "✓ Shared credentials saved to LOCAL XML file: $credFile" -ForegroundColor Yellow
            return $credential
        }
    }
}

function Get-ServerCredential {
    param(
        [string]$ServerName, 
        [string]$ConfigPath,
        [string]$ReportServerUrl = ""
    )
    
    try {
        $credential = Get-SharedCredential -ConfigPath $ConfigPath
        if ($credential) {
            Write-Host "✓ Using shared credentials for server: $ServerName" -ForegroundColor Green
            return $credential
        }
    }
    catch {
        Write-Error "Failed to obtain shared credentials: $($_.Exception.Message)"
        throw
    }
}

function Get-ReportAccessSummary {
    <#
    .SYNOPSIS
    Scans all configured servers and counts accessible vs non-accessible reports
    Groups by PBIX and RDL
    #>
    param(
        [string]$ConfigPath
    )
    
    Write-Host "`n=== CALCULATING REPORT ACCESS SUMMARY ===" -ForegroundColor Cyan
    
    if (-not (Test-Path $ConfigPath)) {
        Write-Host "Config file not found: $ConfigPath" -ForegroundColor Red
        return $null
    }
    
    try {
        $config = Import-Clixml -Path $ConfigPath
        $servers = $config.Servers | Where-Object { $_ -and $_.Name -and ( $_.ReportServerUrl -or $_.ReportServerUri ) }
        
        if ($servers.Count -eq 0) {
            Write-Host "No servers configured." -ForegroundColor Yellow
            return $null
        }
        
        # Get credentials
        try {
            $credential = Get-SharedCredential -ConfigPath $ConfigPath
            if (-not $credential) {
                Write-Host "No credentials available." -ForegroundColor Yellow
                return $null
            }
        } catch {
            Write-Host "Failed to get credentials: $($_.Exception.Message)" -ForegroundColor Red
            return $null
        }
        
        $headers = @{
            "Accept" = "application/json; charset=utf-8"
            "Accept-Charset" = "utf-8"
        }
        
        $summary = @{
            TotalPBIX = 0
            TotalRDL = 0
            AccessiblePBIX = 0
            AccessibleRDL = 0
            LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            ServerBreakdown = @()
        }
        
        foreach ($server in $servers) {
            $serverName = $server.Name
            $reportServerUri = if ($server.ReportServerUrl) { $server.ReportServerUrl } else { $server.ReportServerUri }
            
            Write-Host "  Scanning server: $serverName" -ForegroundColor Gray
            
            $serverStats = @{
                ServerName = $serverName
                TotalPBIX = 0
                TotalRDL = 0
                AccessiblePBIX = 0
                AccessibleRDL = 0
            }
            
            # Count PBIX reports
            try {
                $powerBIReportsUri = "$reportServerUri/api/v2.0/PowerBIReports"
                $powerBIReports = Invoke-RestMethodWithRetry -Uri $powerBIReportsUri -Credential $credential -Headers $headers -ErrorAction Stop
                
                $serverStats.TotalPBIX = $powerBIReports.value.Count
                $summary.TotalPBIX += $powerBIReports.value.Count
                
                foreach ($report in $powerBIReports.value) {
                    try {
                        $dataSourcesUri = "$reportServerUri/api/v2.0/PowerBIReports($($report.Id))/DataSources"
                        Invoke-RestMethodWithRetry -Uri $dataSourcesUri -Credential $credential -Headers $headers -ErrorAction Stop | Out-Null
                        $serverStats.AccessiblePBIX++
                        $summary.AccessiblePBIX++
                    } catch {
                        # Error means no access
                    }
                }
            } catch {
                Write-Host "    ⚠ Could not access Power BI Reports: $($_.Exception.Message)" -ForegroundColor Yellow
            }
            
            # Count RDL reports
            try {
                $reportsUri = "$reportServerUri/api/v2.0/Reports"
                $reports = Invoke-RestMethodWithRetry -Uri $reportsUri -Credential $credential -Headers $headers -ErrorAction Stop
                
                $serverStats.TotalRDL = $reports.value.Count
                $summary.TotalRDL += $reports.value.Count
                
                foreach ($report in $reports.value) {
                    try {
                        $dataSourcesUri = "$reportServerUri/api/v2.0/Reports($($report.Id))/DataSources"
                        Invoke-RestMethodWithRetry -Uri $dataSourcesUri -Credential $credential -Headers $headers -ErrorAction Stop | Out-Null
                        $serverStats.AccessibleRDL++
                        $summary.AccessibleRDL++
                    } catch {
                        # Error means no access
                    }
                }
            } catch {
                Write-Host "    ⚠ Could not access Reports: $($_.Exception.Message)" -ForegroundColor Yellow
            }
            
            # Add server stats to breakdown
            $summary.ServerBreakdown += $serverStats
            
            Write-Host "    $serverName - PBIX: $($serverStats.AccessiblePBIX)/$($serverStats.TotalPBIX) accessible, RDL: $($serverStats.AccessibleRDL)/$($serverStats.TotalRDL) accessible" -ForegroundColor Gray
        }
        
        Write-Host "  ✓ Summary calculated:" -ForegroundColor Green
        Write-Host "    Total PBIX: $($summary.TotalPBIX), Accessible: $($summary.AccessiblePBIX)" -ForegroundColor White
        Write-Host "    Total RDL: $($summary.TotalRDL), Accessible: $($summary.AccessibleRDL)" -ForegroundColor White
        
        return $summary
    }
    catch {
        Write-Host "Error calculating report access summary: $($_.Exception.Message)" -ForegroundColor Red
        return $null
    }
}

function Save-ReportAccessSummary {
    <#
    .SYNOPSIS
    Saves report access summary to config file
    #>
    param(
        [string]$ConfigPath,
        [object]$Summary
    )
    
    if (-not $Summary -or -not (Test-Path $ConfigPath)) {
        return
    }
    
    try {
        $config = Import-Clixml -Path $ConfigPath
        if (-not $config.GlobalSettings) {
            $config.GlobalSettings = @{}
        }
        $config.GlobalSettings.ReportAccessSummary = $Summary
        $config | Export-Clixml -Path $ConfigPath
        Write-Host "  ✓ Report access summary saved to config" -ForegroundColor Green
    }
    catch {
        Write-Host "  ⚠ Failed to save report access summary: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

function ConvertFrom-ConnectionString {
    <#
    .SYNOPSIS
    Parses connection string to extract DatabaseServer and DatabaseName
    #>
    param(
        [string]$ConnectionString
    )
    
    $result = @{
        DatabaseServer = ""
        DatabaseName = ""
    }
    
    if ([string]::IsNullOrWhiteSpace($ConnectionString)) {
        return $result
    }
    
    try {
        # Check if it's an Excel file or Excel provider - return null for both ServerName and DatabaseName
        if ($ConnectionString -match '\.xlsx|\.xlsm|\.xlsb|\.xls$' -or 
            $ConnectionString -match 'Provider=Microsoft\.(ACE|Jet)\.OLEDB' -or
            $ConnectionString -match 'Extended Properties.*Excel') {
            # For Excel file connections, return empty values
            $result.DatabaseServer = ""
            $result.DatabaseName = ""
            return $result
        }
        
        # Check if it's a file path (starts with drive letter or UNC path)
        if ($ConnectionString -match '^[A-Za-z]:\\' -or $ConnectionString -match '^\\\\') {
            # If it's a file path without recognized extension (.csv, .txt), treat as Excel/unknown file and return NULL
            if ($ConnectionString -notmatch '\.csv|\.txt|\.json|\.xml|\.parquet$') {
                # File path without recognized database file extension - likely Excel or other file type
                # Return NULL for both fields
                $result.DatabaseServer = ""
                $result.DatabaseName = ""
                return $result
            }
            
            # For recognized file types (CSV, TXT, etc.) - extract the file path
            $cleanedString = $ConnectionString `
                -replace 'Data Source=', '' `
                -replace 'Provider=Microsoft\.ACE\.OLEDB\.[^;]+;', '' `
                -replace 'Provider=Microsoft\.Jet\.OLEDB\.[^;]+;', '' `
                -replace 'Extended Properties=', '' `
                -replace 'Excel [\d.]+;', '' `
                -replace 'HDR=YES;', '' `
                -replace 'HDR=NO;', '' `
                -replace 'IMEX=\d+;', ''
            
            # Clean up the path - get first part before semicolon if exists
            $firstPart = ($cleanedString -split ';')[0]
            if ($firstPart -and ($firstPart -is [string])) {
                $filePath = $firstPart.ToString().Trim()
                
                if (-not [string]::IsNullOrWhiteSpace($filePath)) {
                    try {
                        $fileInfo = [System.IO.Path]::GetDirectoryName($filePath)
                        $fileName = [System.IO.Path]::GetFileName($filePath)
                        
                        if (-not [string]::IsNullOrWhiteSpace($fileInfo)) {
                            $result.DatabaseServer = $fileInfo.Trim()
                        }
                        if (-not [string]::IsNullOrWhiteSpace($fileName)) {
                            $result.DatabaseName = $fileName.Trim()
                        }
                    }
                    catch {
                        # If path parsing fails, just use the whole path as server name
                        $result.DatabaseServer = $filePath.Trim()
                    }
                }
            }
            return $result
        }
        
        # Remove common prefixes for database connections
        $cleanedString = $ConnectionString `
            -replace 'Data Source=', '' `
            -replace 'Initial Catalog=', '' `
            -replace 'provider=msolap;', '' `
            -replace 'Provider=SQLOLEDB;', '' `
            -replace 'Provider=SQLNCLI11;', ''
        
        # Split by semicolon and filter out empty parts safely
        $parts = @()
        $splitParts = $cleanedString -split ';'
        foreach ($part in $splitParts) {
            if ($null -ne $part) {
                $partStr = $part.ToString()
                if (-not [string]::IsNullOrWhiteSpace($partStr)) {
                    $trimmedPart = $partStr.Trim()
                    if ($trimmedPart -ne '') {
                        $parts += $trimmedPart
                    }
                }
            }
        }
        
        if ($parts.Count -ge 1) {
            # First part is usually the server name
            $result.DatabaseServer = $parts[0].ToString().Trim()
        }
        
        if ($parts.Count -ge 2) {
            # Second part is usually the database name (unless it's a key=value pair)
            $secondPart = $parts[1].ToString()
            # Check if it's a key=value pair
            if ($secondPart -notmatch '=') {
                $result.DatabaseName = $secondPart.Trim()
            } else {
                # Try to extract from key=value pairs
                foreach ($part in $parts) {
                    $partStr = $part.ToString()
                    if ($partStr -match 'Initial Catalog=(.+)') {
                        $result.DatabaseName = $matches[1].Trim()
                        break
                    }
                    if ($partStr -match 'Database=(.+)') {
                        $result.DatabaseName = $matches[1].Trim()
                        break
                    }
                }
            }
        }
    }
    catch {
        # If parsing fails, return empty result but don't throw error
        $result.DatabaseServer = ""
        $result.DatabaseName = ""
    }
    
    return $result
}

function Get-ConnectionStringsFromServer {
    param(
        [object]$Server,
        [string]$ConfigPath,
        [switch]$TrackAccessStatus
    )
    
    $serverName = $Server.Name
    $reportServerUri = if ($Server.ReportServerUrl) { $Server.ReportServerUrl } else { $Server.ReportServerUri }
    
    Write-Host "`n=== EXTRACTING FROM SERVER: $serverName ===" -ForegroundColor Cyan
    Write-Host "URI: $reportServerUri" -ForegroundColor White
    
    $results = @()
    $accessStatus = @{
        Accessible = @()
        NotAccessible = @()
        ErrorDetails = @()
    }
    
    try {
        # Get credentials for this server
        $credential = Get-ServerCredential -ServerName $serverName -ConfigPath $ConfigPath -ReportServerUrl $reportServerUri
        
        # Add headers for better compatibility and Unicode support
        $headers = @{
            "Accept" = "application/json; charset=utf-8"
            "Accept-Charset" = "utf-8"
        }

        # METHOD 1: Get Power BI Reports (PBIX files)
        try {
            $powerBIReportsUri = "$reportServerUri/api/v2.0/PowerBIReports"
            $powerBIReports = Invoke-RestMethodWithRetry -Uri $powerBIReportsUri -Credential $credential -Headers $headers
            
            $skipped500Errors = 0
            foreach ($report in $powerBIReports.value) {
                try {
                    # Get data sources for Power BI report - simple, fast approach
                    $dataSourcesUri = "$reportServerUri/api/v2.0/PowerBIReports($($report.Id))/DataSources"
                    $dataSources = Invoke-RestMethodWithRetry -Uri $dataSourcesUri -Credential $credential -Headers $headers
                    
                    foreach ($dataSource in $dataSources.value) {
                        # Parse connection string to extract ServerName and DatabaseName
                        $parsedConnection = ConvertFrom-ConnectionString -ConnectionString $dataSource.ConnectionString
                        
                        $results += [PSCustomObject]@{
                            ReportServerName = $serverName
                            ReportServerURL = $reportServerUri
                            ReportType = "Power BI (PBIX)"
                            ReportName = $report.Name
                            ReportPath = $report.Path
                            ReportId = $report.Id
                            ServerName = $parsedConnection.DatabaseServer
                            DatabaseName = $parsedConnection.DatabaseName
                            ConnectionString = $dataSource.ConnectionString
                            AccessStatus = "Accessible"
                        }
                    }
                    
                    # Track access status
                    if ($TrackAccessStatus) {
                        $accessStatus.Accessible += [PSCustomObject]@{
                            ReportName = $report.Name
                            ReportPath = $report.Path
                            ReportType = "Power BI (PBIX)"
                            Status = "Accessible"
                        }
                    }
                    Write-Host "  ✓ Processed: $($report.Name)" -ForegroundColor Green
                }
                catch {
                    # Check if it's a 500 error (expected for PBIX - server limitation)
                    $errorCode = $null
                    $is500Error = $false
                    $errorMessage = $_.Exception.Message
                    
                    # Try to get HTTP status code
                    if ($_.Exception.Response) {
                        try {
                            $errorCode = $_.Exception.Response.StatusCode.value__
                            $is500Error = ($errorCode -eq 500)
                        } catch {}
                    }
                    
                    # Fallback: check error message for 500 error
                    if (-not $is500Error -and $errorMessage) {
                        $is500Error = ($errorMessage -match '\(500\)') -or ($errorMessage -match 'Internal Server Error')
                    }
                    
                    # Check for access denied (401/403)
                    $isAccessDenied = ($errorCode -eq 401) -or ($errorCode -eq 403) -or ($errorMessage -match 'Unauthorized') -or ($errorMessage -match 'Forbidden') -or ($errorMessage -match 'Access.*denied')
                    
                    if ($is500Error) {
                        # Skip 500 errors - these are expected and not useful to export
                        $skipped500Errors++
                        # Track as not accessible if tracking enabled
                        if ($TrackAccessStatus) {
                            $accessStatus.NotAccessible += [PSCustomObject]@{
                                ReportName = $report.Name
                                ReportPath = $report.Path
                                ReportType = "Power BI (PBIX)"
                                Status = "Not Accessible (Server Error 500)"
                                ErrorMessage = "Internal Server Error - Server limitation"
                            }
                        }
                    }
                    elseif ($isAccessDenied) {
                        # Access denied - user doesn't have permission
                        if ($TrackAccessStatus) {
                            $accessStatus.NotAccessible += [PSCustomObject]@{
                                ReportName = $report.Name
                                ReportPath = $report.Path
                                ReportType = "Power BI (PBIX)"
                                Status = "Not Accessible (Permission Denied)"
                                ErrorMessage = $errorMessage
                            }
                            $accessStatus.ErrorDetails += [PSCustomObject]@{
                                ReportServerName = $serverName
                                ReportName = $report.Name
                                ReportPath = $report.Path
                                ReportType = "Power BI (PBIX)"
                                ErrorCode = $errorCode
                                ErrorMessage = $errorMessage
                            }
                        }
                        Write-Host "  ✗ No access: $($report.Name) - Permission denied" -ForegroundColor Red
                    }
                    else {
                        # Export other errors (non-500) for troubleshooting
                        $results += [PSCustomObject]@{
                            ReportServerName = $serverName
                            ReportServerURL = $reportServerUri
                            ReportType = "Power BI (PBIX)"
                            ReportName = $report.Name
                            ReportPath = $report.Path
                            ReportId = $report.Id
                            ServerName = ""
                            DatabaseName = ""
                            ConnectionString = "Error: $errorMessage"
                            AccessStatus = "Error"
                        }
                        
                        if ($TrackAccessStatus) {
                            $accessStatus.NotAccessible += [PSCustomObject]@{
                                ReportName = $report.Name
                                ReportPath = $report.Path
                                ReportType = "Power BI (PBIX)"
                                Status = "Error"
                                ErrorMessage = $errorMessage
                            }
                            $accessStatus.ErrorDetails += [PSCustomObject]@{
                                ReportServerName = $serverName
                                ReportName = $report.Name
                                ReportPath = $report.Path
                                ReportType = "Power BI (PBIX)"
                                ErrorCode = $errorCode
                                ErrorMessage = $errorMessage
                            }
                        }
                        Write-Host "  ⚠ Error processing: $($report.Name) - $errorMessage" -ForegroundColor Yellow
                    }
                }
            }
            if ($skipped500Errors -gt 0) {
                Write-Host "  ⓘ Skipped $skipped500Errors PBIX reports with 500 errors (expected - server limitation)" -ForegroundColor Gray
            }
            Write-Host "  ✓ Found $($powerBIReports.value.Count) Power BI reports" -ForegroundColor Green
        }
        catch {
            Write-Host "  ⚠ No Power BI reports found or error: $($_.Exception.Message)" -ForegroundColor Yellow
        }

        # METHOD 2: Get Paginated Reports (RDL files)
        try {
            $reportsUri = "$reportServerUri/api/v2.0/Reports"
            $reports = Invoke-RestMethodWithRetry -Uri $reportsUri -Credential $credential -Headers $headers
            
            foreach ($report in $reports.value) {
                try {
                    # Get data sources for each report
                    $dataSourcesUri = "$reportServerUri/api/v2.0/Reports($($report.Id))/DataSources"
                    $dataSources = Invoke-RestMethodWithRetry -Uri $dataSourcesUri -Credential $credential -Headers $headers
                    
                    foreach ($dataSource in $dataSources.value) {
                        # Parse connection string to extract ServerName and DatabaseName
                        $parsedConnection = ConvertFrom-ConnectionString -ConnectionString $dataSource.ConnectionString
                        
                        $results += [PSCustomObject]@{
                            ReportServerName = $serverName
                            ReportServerURL = $reportServerUri
                            ReportType = "Paginated (RDL)"
                            ReportName = $report.Name
                            ReportPath = $report.Path
                            ReportId = $report.Id
                            ServerName = $parsedConnection.DatabaseServer
                            DatabaseName = $parsedConnection.DatabaseName
                            ConnectionString = $dataSource.ConnectionString
                            AccessStatus = "Accessible"
                        }
                    }
                    
                    # Track access status
                    if ($TrackAccessStatus) {
                        $accessStatus.Accessible += [PSCustomObject]@{
                            ReportName = $report.Name
                            ReportPath = $report.Path
                            ReportType = "Paginated (RDL)"
                            Status = "Accessible"
                        }
                    }
                    Write-Host "  ✓ Processed: $($report.Name)" -ForegroundColor Green
                }
                catch {
                    $errorCode = $null
                    $errorMessage = $_.Exception.Message
                    
                    # Try to get HTTP status code
                    if ($_.Exception.Response) {
                        try {
                            $errorCode = $_.Exception.Response.StatusCode.value__
                        } catch {}
                    }
                    
                    # Check for access denied
                    $isAccessDenied = ($errorCode -eq 401) -or ($errorCode -eq 403) -or ($errorMessage -match 'Unauthorized') -or ($errorMessage -match 'Forbidden') -or ($errorMessage -match 'Access.*denied')
                    
                    $results += [PSCustomObject]@{
                        ReportServerName = $serverName
                        ReportServerURL = $reportServerUri
                        ReportType = "Paginated (RDL)"
                        ReportName = $report.Name
                        ReportPath = $report.Path
                        ReportId = $report.Id
                        ServerName = ""
                        DatabaseName = ""
                        ConnectionString = "Error: $errorMessage"
                        AccessStatus = if ($isAccessDenied) { "Not Accessible" } else { "Error" }
                    }
                    
                    if ($TrackAccessStatus) {
                        $statusText = if ($isAccessDenied) { "Not Accessible (Permission Denied)" } else { "Error" }
                        $accessStatus.NotAccessible += [PSCustomObject]@{
                            ReportName = $report.Name
                            ReportPath = $report.Path
                            ReportType = "Paginated (RDL)"
                            Status = $statusText
                            ErrorMessage = $errorMessage
                        }
                        $accessStatus.ErrorDetails += [PSCustomObject]@{
                            ReportServerName = $serverName
                            ReportName = $report.Name
                            ReportPath = $report.Path
                            ReportType = "Paginated (RDL)"
                            ErrorCode = $errorCode
                            ErrorMessage = $errorMessage
                        }
                    }
                    
                    $color = if ($isAccessDenied) { "Red" } else { "Yellow" }
                    $symbol = if ($isAccessDenied) { "✗" } else { "⚠" }
                    Write-Host "  $symbol Error processing: $($report.Name) - $errorMessage" -ForegroundColor $color
                }
            }
            Write-Host "  ✓ Found $($reports.value.Count) Paginated reports" -ForegroundColor Green
        }
        catch {
            Write-Host "  ⚠ No Paginated reports found or error: $($_.Exception.Message)" -ForegroundColor Yellow
        }
        
        Write-Host "  ✓ Total connection strings extracted: $($results.Count)" -ForegroundColor Cyan
        
        # Summary of access status
        if ($TrackAccessStatus) {
            Write-Host "`n  === ACCESS STATUS SUMMARY ===" -ForegroundColor Cyan
            Write-Host "  Accessible Reports: $($accessStatus.Accessible.Count)" -ForegroundColor Green
            Write-Host "  Not Accessible Reports: $($accessStatus.NotAccessible.Count)" -ForegroundColor $(if ($accessStatus.NotAccessible.Count -gt 0) { "Red" } else { "Green" })
        }
    }
    catch {
        Write-Host "  ✗ Failed to extract from server '$serverName': $($_.Exception.Message)" -ForegroundColor Red
    }
    
    $returnObject = @{
        Results = $results
        AccessStatus = if ($TrackAccessStatus) { $accessStatus } else { $null }
    }
    
    return $returnObject
}

function Save-SqlServerConfig {
    <#
    .SYNOPSIS
    Saves SQL Server configuration securely to local XML file
    #>
    param(
        [string]$SqlServerName,
        [string]$SqlDatabaseName,
        [string]$SqlSchemaName = "",
        [string]$SqlTableName,
        [bool]$UseSqlServerAuth = $false,
        [string]$SqlUsername = "",
        [SecureString]$SqlPassword
    )
    
    try {
        $localConfigDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
        if (-not (Test-Path $localConfigDir)) {
            New-Item -ItemType Directory -Path $localConfigDir -Force | Out-Null
        }
        
        $configFile = Join-Path $localConfigDir "sql_server_config.xml"
        
        # Create config object
        $config = @{
            SqlServerName = $SqlServerName
            SqlDatabaseName = $SqlDatabaseName
            SqlSchemaName = $SqlSchemaName
            SqlTableName = $SqlTableName
            UseSqlServerAuth = $UseSqlServerAuth
            SqlUsername = $SqlUsername
            LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        }
        
        # If SQL auth is used, save password securely
        if ($UseSqlServerAuth -and $SqlPassword) {
            try {
                # Try to use Windows Credential Manager first
                $credentialTarget = "PBI_SQL_Server_Auth"
                $credential = New-Object System.Management.Automation.PSCredential($SqlUsername, $SqlPassword)
                
                $setCmd = Get-Command -Name Set-StoredCredential -ErrorAction SilentlyContinue
                $newCmd = Get-Command -Name New-StoredCredential -ErrorAction SilentlyContinue
                
                if ($setCmd) {
                    Set-StoredCredential -Target $credentialTarget -Credential $credential -Persist LocalMachine -ErrorAction Stop
                    $config.PasswordStored = "CredentialManager"
                }
                elseif ($newCmd) {
                    $net = $credential.GetNetworkCredential()
                    New-StoredCredential -Target $credentialTarget -UserName $net.UserName -Password $net.Password -Persist LocalMachine -ErrorAction Stop | Out-Null
                    $config.PasswordStored = "CredentialManager"
                }
                else {
                    throw "CredentialManager not available"
                }
            }
            catch {
                # Fallback to encrypted XML (less secure but works)
                try {
                    $credential = New-Object System.Management.Automation.PSCredential($SqlUsername, $SqlPassword)
                    $credFile = Join-Path $localConfigDir "sql_auth.cred.xml"
                    $credential | Export-Clixml -Path $credFile
                    $config.PasswordStored = "XML"
                }
                catch {
                    Write-Host "⚠ Could not save SQL password securely: $($_.Exception.Message)" -ForegroundColor Yellow
                    $config.PasswordStored = "None"
                }
            }
        }
        else {
            $config.PasswordStored = "None"
        }
        
        # Save config to XML
        $config | Export-Clixml -Path $configFile
        Write-Host "✓ SQL Server configuration saved" -ForegroundColor Green
        return $true
    }
    catch {
        Write-Host "⚠ Failed to save SQL Server configuration: $($_.Exception.Message)" -ForegroundColor Yellow
        return $false
    }
}

function Get-SqlServerConfig {
    <#
    .SYNOPSIS
    Loads SQL Server configuration from local XML file
    #>
    param()
    
    try {
        $localConfigDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
        $configFile = Join-Path $localConfigDir "sql_server_config.xml"
        
        if (-not (Test-Path $configFile)) {
            return $null
        }
        
        $config = Import-Clixml -Path $configFile
        
        # Load password if SQL auth is used
        if ($config.UseSqlServerAuth -and -not [string]::IsNullOrWhiteSpace($config.SqlUsername)) {
            try {
                # Try Credential Manager first
                $credentialTarget = "PBI_SQL_Server_Auth"
                $credential = Get-StoredCredential -Target $credentialTarget -ErrorAction Stop
                if ($credential) {
                    $net = $credential.GetNetworkCredential()
                    $config.SqlPassword = $net.Password
                    return $config
                }
            }
            catch {
                # Fallback to XML
                try {
                    $credFile = Join-Path $localConfigDir "sql_auth.cred.xml"
                    if (Test-Path $credFile) {
                        $credential = Import-Clixml -Path $credFile
                        if ($credential -and ($credential -is [System.Management.Automation.PSCredential])) {
                            $net = $credential.GetNetworkCredential()
                            $config.SqlPassword = $net.Password
                            return $config
                        }
                    }
                }
                catch {
                    Write-Host "⚠ Could not load SQL password: $($_.Exception.Message)" -ForegroundColor Yellow
                }
            }
        }
        
        return $config
    }
    catch {
        Write-Host "⚠ Failed to load SQL Server configuration: $($_.Exception.Message)" -ForegroundColor Yellow
        return $null
    }
}

function Write-SqlImportLog {
    <#
    .SYNOPSIS
    Writes SQL import log entry to file for inclusion in backup summary
    #>
    param(
        [string]$ConfigPath,
        [string]$SqlServerName,
        [string]$DatabaseName,
        [string]$TableName,
        [string]$SchemaName = "",
        [int]$RecordsImported,
        [bool]$Success = $true,
        [string]$ErrorMessage = ""
    )
    
    try {
        # Try to find backup directory from config
        $backupRoot = ""
        if (Test-Path $ConfigPath) {
            try {
                $config = Import-Clixml -Path $ConfigPath
                if ($config -and $config.GlobalSettings -and $config.GlobalSettings.BackupRoot) {
                    $backupRoot = $config.GlobalSettings.BackupRoot
                }
            } catch {}
        }
        
        # If backup root found, write log to latest backup directory
        if (-not [string]::IsNullOrWhiteSpace($backupRoot)) {
            # Find the most recent backup directory
            $backupDirs = Get-ChildItem -Path $backupRoot -Directory -Filter "PowerBI_Reports_*" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
            if ($backupDirs -and $backupDirs.Count -gt 0) {
                $latestBackupDir = $backupDirs[0].FullName
                $logFile = Join-Path $latestBackupDir "_SQL_Import_Log.txt"
                
                $logEntry = @"
SQL Import: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
Server: $SqlServerName
Database: $DatabaseName
Schema: $SchemaName
Table: $TableName
Records Imported: $RecordsImported
Status: $(if ($Success) { "SUCCESS" } else { "FAILED" })
$(if (-not $Success -and $ErrorMessage) { "Error: $ErrorMessage" } else { "" })

"@
                Add-Content -Path $logFile -Value $logEntry -Encoding UTF8
            }
        }
    }
    catch {
        # Silently fail - logging is optional
    }
}

function Test-SqlServerConnection {
    <#
    .SYNOPSIS
    Tests SQL Server connection and permissions before data extraction
    #>
    param(
        [Parameter(Mandatory=$true)]
        [string]$SqlServerName,
        [Parameter(Mandatory=$true)]
        [string]$DatabaseName,
        [Parameter(Mandatory=$true)]
        [string]$TableName,
        [string]$SchemaName = "",
        [switch]$UseSqlServerAuth,
        [string]$SqlUsername = "",
        [SecureString]$SqlPassword,
        [switch]$ShowMessageBox
    )
    
    Write-Host "`n=== TESTING SQL SERVER CONNECTION ===" -ForegroundColor Cyan
    Write-Host "Server: $SqlServerName" -ForegroundColor White
    Write-Host "Database: $DatabaseName" -ForegroundColor White
    Write-Host "Schema: $SchemaName" -ForegroundColor White
    Write-Host "Table: $TableName" -ForegroundColor White
    
    # Validate required parameters
    if ([string]::IsNullOrWhiteSpace($SqlServerName)) {
        Write-Host "  ✗ ERROR: SQL Server name is required!" -ForegroundColor Red
        return $false
    }
    
    if ([string]::IsNullOrWhiteSpace($DatabaseName)) {
        Write-Host "  ✗ ERROR: Database name is required!" -ForegroundColor Red
        return $false
    }
    
    if ([string]::IsNullOrWhiteSpace($TableName)) {
        Write-Host "  ✗ ERROR: Table name is required!" -ForegroundColor Red
        return $false
    }
    
    try {
        # Build connection string
        if ($UseSqlServerAuth) {
            if ([string]::IsNullOrWhiteSpace($SqlUsername) -or -not $SqlPassword) {
                Write-Host "  ✗ ERROR: SQL Server authentication requires username and password!" -ForegroundColor Red
                return $false
            }
            $credential = New-Object System.Management.Automation.PSCredential($SqlUsername, $SqlPassword)
            $plainPassword = $credential.GetNetworkCredential().Password
            $connectionString = "Server=$SqlServerName;Database=$DatabaseName;User Id=$SqlUsername;Password=$plainPassword;TrustServerCertificate=True;Connection Timeout=30;"
        } else {
            $connectionString = "Server=$SqlServerName;Database=$DatabaseName;Integrated Security=True;TrustServerCertificate=True;Connection Timeout=30;"
        }
        
        # Test connection
        Write-Host "  → Testing connection to SQL Server..." -ForegroundColor Gray
        $sqlConnection = New-Object System.Data.SqlClient.SqlConnection($connectionString)
        $sqlConnection.Open()
        Write-Host "  ✓ Connected to SQL Server successfully" -ForegroundColor Green
        
        # Test if we can create/access the table
        Write-Host "  → Checking table permissions..." -ForegroundColor Gray
        $testQuery = @"
-- Check if table exists
IF NOT EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[$SchemaName].[$TableName]') AND type in (N'U'))
BEGIN
    -- Try to create table (tests CREATE TABLE permission)
    CREATE TABLE [$SchemaName].[$TableName] (
        [Id] INT IDENTITY(1,1) PRIMARY KEY,
        [ReportServerName] NVARCHAR(255),
        [ReportServerURL] NVARCHAR(500),
        [ReportType] NVARCHAR(50),
        [ReportName] NVARCHAR(500),
        [ReportPath] NVARCHAR(1000),
        [ReportId] NVARCHAR(100),
        [ServerName] NVARCHAR(500),
        [DatabaseName] NVARCHAR(500),
        [ConnectionString] NVARCHAR(MAX),
        [AccessStatus] NVARCHAR(50),
        [ImportDate] DATETIME DEFAULT GETDATE()
    )
    SELECT 'TABLE_CREATED' AS Result
END
ELSE
BEGIN
    SELECT 'TABLE_EXISTS' AS Result
END
"@
        
        $testCmd = New-Object System.Data.SqlClient.SqlCommand($testQuery, $sqlConnection)
        $result = $testCmd.ExecuteScalar()
        
        if ($result -eq 'TABLE_CREATED') {
            Write-Host "  ✓ Table created successfully (CREATE TABLE permission: OK)" -ForegroundColor Green
        } else {
            Write-Host "  ✓ Table already exists" -ForegroundColor Green
            # Check and migrate column name if needed (ReportServerUri -> ReportServerURL)
            try {
                $checkColumnQuery = @"
IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[$SchemaName].[$TableName]') AND name = 'ReportServerUri')
AND NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[$SchemaName].[$TableName]') AND name = 'ReportServerURL')
BEGIN
    EXEC sp_rename '[$SchemaName].[$TableName].[ReportServerUri]', 'ReportServerURL', 'COLUMN'
    SELECT 'COLUMN_RENAMED' AS Result
END
ELSE
BEGIN
    SELECT 'NO_CHANGE' AS Result
END
"@
                $migrateCmd = New-Object System.Data.SqlClient.SqlCommand($checkColumnQuery, $sqlConnection)
                $migrateResult = $migrateCmd.ExecuteScalar()
                if ($migrateResult -eq 'COLUMN_RENAMED') {
                    Write-Host "  ✓ Column renamed from ReportServerUri to ReportServerURL" -ForegroundColor Green
                }
            }
            catch {
                Write-Host "  ⚠ Could not check/migrate column name: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
        
        # Test TRUNCATE permission
        Write-Host "  → Testing TRUNCATE permission..." -ForegroundColor Gray
        try {
            $truncateQuery = "TRUNCATE TABLE [$SchemaName].[$TableName]"
            $truncateCmd = New-Object System.Data.SqlClient.SqlCommand($truncateQuery, $sqlConnection)
            $truncateCmd.ExecuteNonQuery() | Out-Null
            Write-Host "  ✓ TRUNCATE permission: OK" -ForegroundColor Green
        }
        catch {
            Write-Host "  ⚠ TRUNCATE permission: LIMITED (will use DELETE instead)" -ForegroundColor Yellow
        }
        
        # Test INSERT permission
        Write-Host "  → Testing INSERT permission..." -ForegroundColor Gray
        try {
            $testInsertQuery = @"
INSERT INTO [$SchemaName].[$TableName] 
    ([ServerName], [ReportName], [ImportDate])
VALUES 
    ('TEST', 'TEST', GETDATE())
"@
            $testInsertCmd = New-Object System.Data.SqlClient.SqlCommand($testInsertQuery, $sqlConnection)
            $testInsertCmd.ExecuteNonQuery() | Out-Null
            
            # Delete test row
            $deleteTestQuery = "DELETE FROM [$SchemaName].[$TableName] WHERE ServerName = 'TEST' AND ReportName = 'TEST'"
            $deleteTestCmd = New-Object System.Data.SqlClient.SqlCommand($deleteTestQuery, $sqlConnection)
            $deleteTestCmd.ExecuteNonQuery() | Out-Null
            
            Write-Host "  ✓ INSERT permission: OK" -ForegroundColor Green
        }
        catch {
            Write-Host "  ✗ INSERT permission: DENIED" -ForegroundColor Red
            $sqlConnection.Close()
            Write-Host "" -ForegroundColor Red
            Write-Host "  ERROR: User doesn't have INSERT permission!" -ForegroundColor Red
            Write-Host "  Contact DBA to grant db_datawriter or db_owner role" -ForegroundColor Yellow
            return $false
        }
        
        $sqlConnection.Close()
        
        Write-Host "" -ForegroundColor Green
        Write-Host "  ✓✓✓ SQL Server connection test PASSED ✓✓✓" -ForegroundColor Green
        Write-Host "  All required permissions verified" -ForegroundColor Green
        Write-Host "  Ready to import data" -ForegroundColor Green
        Write-Host "" -ForegroundColor Green
        
        return $true
    }
    catch {
        $errorMessage = $_.Exception.Message
        $userMessage = ""
        $messageTitle = ""
        
        # Handle specific SQL errors with user-friendly messages
        if ($errorMessage -match "Login failed" -or $errorMessage -match "Cannot open database") {
            $messageTitle = "SQL Server - ACCESS DENIED"
            $userMessage = @"
Connection to SQL Server FAILED!

Server: $SqlServerName
Database: $DatabaseName

POSSIBLE CAUSES:
• Invalid username or password (SQL Authentication)
• Windows user doesn't have access (Windows Authentication)
• Database doesn't exist on this server
• User doesn't have permission to access the database

SOLUTIONS:
• Verify SQL Server name is correct
• Verify Database name exists  
• Check credentials (username/password)
• Contact DBA to grant access: db_owner or db_ddladmin + db_datawriter

Error Details:
$errorMessage
"@
            
            Write-Host "  ✗ SQL Server connection test FAILED: ACCESS DENIED" -ForegroundColor Red
            Write-Host "  Error: $errorMessage" -ForegroundColor Yellow
        }
        elseif ($errorMessage -match "network-related" -or $errorMessage -match "server was not found" -or $errorMessage -match "timeout") {
            $messageTitle = "SQL Server - CONNECTION ERROR"
            $userMessage = @"
Cannot connect to SQL Server!

Server: $SqlServerName
Database: $DatabaseName

POSSIBLE CAUSES:
• SQL Server name is incorrect
• SQL Server is not running
• Network connectivity issues
• Firewall blocking connection (port 1433)

SOLUTIONS:
• Verify server name (try: localhost, .\SQLEXPRESS, SERVER\INSTANCE)
• Check SQL Server is running (Services → SQL Server)
• Test connection with SSMS (SQL Server Management Studio)
• Check firewall settings

Error Details:
$errorMessage
"@
            
            Write-Host "  ✗ SQL Server connection test FAILED: CONNECTION ERROR" -ForegroundColor Red
            Write-Host "  Error: $errorMessage" -ForegroundColor Yellow
        }
        elseif ($errorMessage -match "permission" -or $errorMessage -match "denied") {
            $messageTitle = "SQL Server - PERMISSION DENIED"
            $userMessage = @"
Permission denied on SQL Server!

Server: $SqlServerName
Database: $DatabaseName

The user doesn't have sufficient permissions.

REQUIRED PERMISSIONS:
• CREATE TABLE
• INSERT
• TRUNCATE TABLE

SOLUTION:
Contact DBA to grant db_owner or (db_ddladmin + db_datawriter) role

Error Details:
$errorMessage
"@
            
            Write-Host "  ✗ SQL Server connection test FAILED: PERMISSION DENIED" -ForegroundColor Red
            Write-Host "  Error: $errorMessage" -ForegroundColor Yellow
        }
        else {
            $messageTitle = "SQL Server - CONNECTION TEST FAILED"
            $userMessage = @"
SQL Server connection test failed!

Server: $SqlServerName
Database: $DatabaseName

Error Details:
$errorMessage

Please verify your SQL Server configuration and try again.
"@
            
            Write-Host "  ✗ SQL Server connection test FAILED: $errorMessage" -ForegroundColor Red
        }
        
        # Show message box if requested
        if ($ShowMessageBox) {
            try {
                Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
                [System.Windows.Forms.MessageBox]::Show(
                    $userMessage,
                    $messageTitle,
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
            }
            catch {
                # Fallback if message box fails
                Write-Host "" -ForegroundColor Red
                Write-Host $userMessage -ForegroundColor Red
            }
        }
        
        if ($sqlConnection -and $sqlConnection.State -eq 'Open') {
            $sqlConnection.Close()
        }
        
        Write-Host "" -ForegroundColor Red
        Write-Host "  ⚠ Data extraction CANCELLED - fix SQL Server issues first" -ForegroundColor Yellow
        return $false
    }
}

function Import-ConnectionStringsToSql {
    <#
    .SYNOPSIS
    Imports connection strings data to SQL Server
    #>
    param(
        [Parameter(Mandatory=$true)]
        [array]$Data,
        [Parameter(Mandatory=$true)]
        [string]$SqlServerName,
        [Parameter(Mandatory=$true)]
        [string]$DatabaseName,
        [Parameter(Mandatory=$true)]
        [string]$TableName,
        [string]$SchemaName = "",
        [switch]$UseSqlServerAuth,
        [string]$SqlUsername = "",
        [SecureString]$SqlPassword
    )
    
    Write-Host "`n=== IMPORTING DATA TO SQL SERVER ===" -ForegroundColor Cyan
    Write-Host "Server: $SqlServerName" -ForegroundColor White
    Write-Host "Database: $DatabaseName" -ForegroundColor White
    Write-Host "Schema: $SchemaName" -ForegroundColor White
    Write-Host "Table: $TableName" -ForegroundColor White
    Write-Host "Records to import: $($Data.Count)" -ForegroundColor White
    
    try {
        # Build connection string
        if ($UseSqlServerAuth) {
            $credential = New-Object System.Management.Automation.PSCredential($SqlUsername, $SqlPassword)
            $plainPassword = $credential.GetNetworkCredential().Password
            $connectionString = "Server=$SqlServerName;Database=$DatabaseName;User Id=$SqlUsername;Password=$plainPassword;TrustServerCertificate=True;Connection Timeout=30;"
        } else {
            $connectionString = "Server=$SqlServerName;Database=$DatabaseName;Integrated Security=True;TrustServerCertificate=True;Connection Timeout=30;"
        }
        
        # Create SQL connection
        Write-Host "  → Connecting to SQL Server..." -ForegroundColor Gray
        $sqlConnection = New-Object System.Data.SqlClient.SqlConnection($connectionString)
        $sqlConnection.Open()
        Write-Host "  ✓ Connected successfully" -ForegroundColor Green
        
        # Check and migrate column name if needed (ReportServerUri -> ReportServerURL)
        try {
            $checkColumnQuery = @"
IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[$SchemaName].[$TableName]') AND name = 'ReportServerUri')
AND NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[$SchemaName].[$TableName]') AND name = 'ReportServerURL')
BEGIN
    EXEC sp_rename '[$SchemaName].[$TableName].[ReportServerUri]', 'ReportServerURL', 'COLUMN'
    SELECT 'COLUMN_RENAMED' AS Result
END
ELSE
BEGIN
    SELECT 'NO_CHANGE' AS Result
END
"@
            $migrateCmd = New-Object System.Data.SqlClient.SqlCommand($checkColumnQuery, $sqlConnection)
            $migrateResult = $migrateCmd.ExecuteScalar()
            if ($migrateResult -eq 'COLUMN_RENAMED') {
                Write-Host "  ✓ Column renamed from ReportServerUri to ReportServerURL" -ForegroundColor Green
            }
        }
        catch {
            Write-Host "  ⚠ Could not check/migrate column name: $($_.Exception.Message)" -ForegroundColor Yellow
        }
        
        # Truncate table before inserting to avoid duplicates
        try {
            $truncateQuery = "TRUNCATE TABLE [$SchemaName].[$TableName]"
            $truncateCmd = New-Object System.Data.SqlClient.SqlCommand($truncateQuery, $sqlConnection)
            $truncateCmd.ExecuteNonQuery() | Out-Null
            Write-Host "  ✓ Table truncated (old data removed)" -ForegroundColor Green
        }
        catch {
            Write-Host "  ⚠ Could not truncate table (may be first run): $($_.Exception.Message)" -ForegroundColor Yellow
        }
        
        # Use BULK INSERT for better performance
        Write-Host "  → Preparing bulk insert..." -ForegroundColor Gray
        
        # Create DataTable with matching schema
        $dataTable = New-Object System.Data.DataTable
        $dataTable.Columns.Add("ReportServerName", [string]) | Out-Null
        $dataTable.Columns.Add("ReportServerURL", [string]) | Out-Null
        $dataTable.Columns.Add("ReportType", [string]) | Out-Null
        $dataTable.Columns.Add("ReportName", [string]) | Out-Null
        $dataTable.Columns.Add("ReportPath", [string]) | Out-Null
        $dataTable.Columns.Add("ReportId", [string]) | Out-Null
        $dataTable.Columns.Add("ServerName", [string]) | Out-Null
        $dataTable.Columns.Add("DatabaseName", [string]) | Out-Null
        $dataTable.Columns.Add("ConnectionString", [string]) | Out-Null
        $dataTable.Columns.Add("AccessStatus", [string]) | Out-Null
        
        # Populate DataTable
        foreach ($row in $Data) {
            $dataRow = $dataTable.NewRow()
            $dataRow["ReportServerName"] = if ($row.ReportServerName) { $row.ReportServerName } else { [DBNull]::Value }
            $dataRow["ReportServerURL"] = if ($row.ReportServerURL) { $row.ReportServerURL } else { [DBNull]::Value }
            $dataRow["ReportType"] = if ($row.ReportType) { $row.ReportType } else { [DBNull]::Value }
            $dataRow["ReportName"] = if ($row.ReportName) { $row.ReportName } else { [DBNull]::Value }
            $dataRow["ReportPath"] = if ($row.ReportPath) { $row.ReportPath } else { [DBNull]::Value }
            $dataRow["ReportId"] = if ($row.ReportId) { $row.ReportId } else { [DBNull]::Value }
            $dataRow["ServerName"] = if ($row.ServerName) { $row.ServerName } else { [DBNull]::Value }
            $dataRow["DatabaseName"] = if ($row.DatabaseName) { $row.DatabaseName } else { [DBNull]::Value }
            $dataRow["ConnectionString"] = if ($row.ConnectionString) { $row.ConnectionString } else { [DBNull]::Value }
            $dataRow["AccessStatus"] = if ($row.AccessStatus) { $row.AccessStatus } else { [DBNull]::Value }
            $dataTable.Rows.Add($dataRow) | Out-Null
        }
        
        # Perform bulk insert
        try {
            $bulkCopy = New-Object System.Data.SqlClient.SqlBulkCopy($sqlConnection)
            $bulkCopy.DestinationTableName = "[$SchemaName].[$TableName]"
            $bulkCopy.BatchSize = 1000
            $bulkCopy.BulkCopyTimeout = 300
            
            # Map columns (excluding Id and ImportDate which are auto-generated)
            $bulkCopy.ColumnMappings.Add("ReportServerName", "ReportServerName") | Out-Null
            $bulkCopy.ColumnMappings.Add("ReportServerURL", "ReportServerURL") | Out-Null
            $bulkCopy.ColumnMappings.Add("ReportType", "ReportType") | Out-Null
            $bulkCopy.ColumnMappings.Add("ReportName", "ReportName") | Out-Null
            $bulkCopy.ColumnMappings.Add("ReportPath", "ReportPath") | Out-Null
            $bulkCopy.ColumnMappings.Add("ReportId", "ReportId") | Out-Null
            $bulkCopy.ColumnMappings.Add("ServerName", "ServerName") | Out-Null
            $bulkCopy.ColumnMappings.Add("DatabaseName", "DatabaseName") | Out-Null
            $bulkCopy.ColumnMappings.Add("ConnectionString", "ConnectionString") | Out-Null
            $bulkCopy.ColumnMappings.Add("AccessStatus", "AccessStatus") | Out-Null
            
            $bulkCopy.WriteToServer($dataTable)
            $insertedCount = $dataTable.Rows.Count
            Write-Host "  ✓ Bulk insert completed: $insertedCount records" -ForegroundColor Green
        }
        catch {
            Write-Host "  ✗ Bulk insert failed: $($_.Exception.Message)" -ForegroundColor Red
            Write-Host "  → Falling back to row-by-row insert..." -ForegroundColor Yellow
            
            # Fallback to row-by-row insert if bulk insert fails
            $insertedCount = 0
            $errorCount = 0
            
            foreach ($row in $Data) {
                try {
                    $insertQuery = @"
INSERT INTO [$SchemaName].[$TableName] 
    ([ReportServerName], [ReportServerURL], [ReportType], [ReportName], [ReportPath], [ReportId], 
     [ServerName], [DatabaseName], [ConnectionString], [AccessStatus], [ImportDate])
VALUES 
    (@ReportServerName, @ReportServerURL, @ReportType, @ReportName, @ReportPath, @ReportId, 
     @ServerName, @DatabaseName, @ConnectionString, @AccessStatus, GETDATE())
"@
                    
                    $insertCmd = New-Object System.Data.SqlClient.SqlCommand($insertQuery, $sqlConnection)
                    $insertCmd.Parameters.AddWithValue("@ReportServerName", $(if ($row.ReportServerName) { $row.ReportServerName } else { [DBNull]::Value })) | Out-Null
                    $insertCmd.Parameters.AddWithValue("@ReportServerURL", $(if ($row.ReportServerURL) { $row.ReportServerURL } else { [DBNull]::Value })) | Out-Null
                    $insertCmd.Parameters.AddWithValue("@ReportType", $(if ($row.ReportType) { $row.ReportType } else { [DBNull]::Value })) | Out-Null
                    $insertCmd.Parameters.AddWithValue("@ReportName", $(if ($row.ReportName) { $row.ReportName } else { [DBNull]::Value })) | Out-Null
                    $insertCmd.Parameters.AddWithValue("@ReportPath", $(if ($row.ReportPath) { $row.ReportPath } else { [DBNull]::Value })) | Out-Null
                    $insertCmd.Parameters.AddWithValue("@ReportId", $(if ($row.ReportId) { $row.ReportId } else { [DBNull]::Value })) | Out-Null
                    $insertCmd.Parameters.AddWithValue("@ServerName", $(if ($row.ServerName) { $row.ServerName } else { [DBNull]::Value })) | Out-Null
                    $insertCmd.Parameters.AddWithValue("@DatabaseName", $(if ($row.DatabaseName) { $row.DatabaseName } else { [DBNull]::Value })) | Out-Null
                    $insertCmd.Parameters.AddWithValue("@ConnectionString", $(if ($row.ConnectionString) { $row.ConnectionString } else { [DBNull]::Value })) | Out-Null
                    $insertCmd.Parameters.AddWithValue("@AccessStatus", $(if ($row.AccessStatus) { $row.AccessStatus } else { [DBNull]::Value })) | Out-Null
                    
                    $insertCmd.ExecuteNonQuery() | Out-Null
                    $insertedCount++
                }
                catch {
                    $errorCount++
                    Write-Host "  ⚠ Error inserting row: $($_.Exception.Message)" -ForegroundColor Yellow
                }
            }
            
            if ($errorCount -gt 0) {
                Write-Host "    Errors: $errorCount" -ForegroundColor Yellow
            }
        }
        
        $sqlConnection.Close()
        
        Write-Host "  ✓ Data import completed" -ForegroundColor Green
        Write-Host "    Records inserted: $insertedCount" -ForegroundColor White
        
        return @{
            Success = $true
            RecordsImported = $insertedCount
            ErrorMessage = ""
        }
    }
    catch {
        $errorMessage = $_.Exception.Message
        Write-Host "  ✗ SQL Server import failed: $errorMessage" -ForegroundColor Red
        
        if ($sqlConnection -and $sqlConnection.State -eq 'Open') {
            $sqlConnection.Close()
        }
        return @{
            Success = $false
            RecordsImported = 0
            ErrorMessage = $errorMessage
        }
    }
}

function Show-ConnectionStringsGUI {
    param(
        [string]$ConfigPath,
        [string]$ServerName = ""
    )
    
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Connection Strings SQL Importer"
    $form.Size = New-Object System.Drawing.Size(750, 900)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.BackColor = [System.Drawing.Color]::WhiteSmoke
    
    # Title
    $title = New-Object System.Windows.Forms.Label
    $title.Text = "Power BI Connection Strings to SQL Server"
    $title.Font = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)
    $title.ForeColor = [System.Drawing.Color]::MidnightBlue
    $title.Location = New-Object System.Drawing.Point(0, 15)
    $title.Size = New-Object System.Drawing.Size(750, 30)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $form.Controls.Add($title)
    
    # Server selection - ComboBox style with multiple selection dropdown
    $currentY = 55
    $lblServer = New-Object System.Windows.Forms.Label
    $lblServer.Text = "Select Server(s):"
    $lblServer.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblServer.Location = New-Object System.Drawing.Point(50, $currentY)
    $lblServer.Size = New-Object System.Drawing.Size(650, 20)
    $form.Controls.Add($lblServer)
    
    # Load servers from config
    $servers = @()
    if (Test-Path $ConfigPath) {
        try {
            $config = Import-Clixml -Path $ConfigPath
            $servers = $config.Servers | Where-Object { $_ -and $_.Name -and ( $_.ReportServerUrl -or $_.ReportServerUri ) }
        } catch {}
    }
    
    # Create ComboBox-like control (TextBox + Dropdown Button)
    $currentY += 25
    $panelServerCombo = New-Object System.Windows.Forms.Panel
    $panelServerCombo.Location = New-Object System.Drawing.Point(50, $currentY)
    $panelServerCombo.Size = New-Object System.Drawing.Size(650, 25)
    $panelServerCombo.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $panelServerCombo.BackColor = [System.Drawing.Color]::White
    $form.Controls.Add($panelServerCombo)
    
    # TextBox to display selected servers
    $tbServerDisplay = New-Object System.Windows.Forms.TextBox
    $tbServerDisplay.Location = New-Object System.Drawing.Point(0, 0)
    $tbServerDisplay.Size = New-Object System.Drawing.Size(625, 23)
    $tbServerDisplay.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $tbServerDisplay.ReadOnly = $true
    $tbServerDisplay.Text = "(All Servers)"
    $tbServerDisplay.BackColor = [System.Drawing.Color]::White
    $panelServerCombo.Controls.Add($tbServerDisplay)
    
    # Dropdown button
    $btnServerDropdown = New-Object System.Windows.Forms.Button
    $btnServerDropdown.Text = "▼"
    $btnServerDropdown.Location = New-Object System.Drawing.Point(625, 0)
    $btnServerDropdown.Size = New-Object System.Drawing.Size(25, 23)
    $btnServerDropdown.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnServerDropdown.FlatAppearance.BorderSize = 0
    $btnServerDropdown.BackColor = [System.Drawing.Color]::WhiteSmoke
    $btnServerDropdown.Font = New-Object System.Drawing.Font('Segoe UI', 7)
    $panelServerCombo.Controls.Add($btnServerDropdown)
    
    # Dropdown panel (shown/hidden)
    $panelDropdown = New-Object System.Windows.Forms.Panel
    $panelDropdown.Location = New-Object System.Drawing.Point(50, ($currentY + 25))
    $panelDropdown.Size = New-Object System.Drawing.Size(650, 150)
    $panelDropdown.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $panelDropdown.BackColor = [System.Drawing.Color]::White
    $panelDropdown.Visible = $false
    $form.Controls.Add($panelDropdown)
    
    # CheckedListBox inside dropdown panel
    $clbServers = New-Object System.Windows.Forms.CheckedListBox
    $clbServers.CheckOnClick = $true
    $clbServers.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $clbServers.Location = New-Object System.Drawing.Point(0, 0)
    $clbServers.Size = New-Object System.Drawing.Size(648, 148)
    $clbServers.Dock = [System.Windows.Forms.DockStyle]::Fill
    
    # Handle comma-separated server names for pre-selection
    $preSelectedServers = @()
    if (-not [string]::IsNullOrWhiteSpace($ServerName)) {
        $preSelectedServers = $ServerName -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }
    }
    $servers | ForEach-Object { 
        $index = $clbServers.Items.Add($_.Name)
        # Pre-select if ServerName matches (single or multiple)
        if ($preSelectedServers.Count -gt 0 -and ($preSelectedServers -contains $_.Name)) {
            $clbServers.SetItemChecked($index, $true)
        }
    }
    $panelDropdown.Controls.Add($clbServers)
    
    # Function to update display text
    $updateServerDisplay = {
        $selectedItems = @()
        for ($i = 0; $i -lt $clbServers.Items.Count; $i++) {
            if ($clbServers.GetItemChecked($i)) {
                $selectedItems += $clbServers.Items[$i]
            }
        }
        if ($selectedItems.Count -eq 0) {
            $tbServerDisplay.Text = "(All Servers)"
        } elseif ($selectedItems.Count -eq 1) {
            $tbServerDisplay.Text = $selectedItems[0]
        } elseif ($selectedItems.Count -le 3) {
            $tbServerDisplay.Text = ($selectedItems -join ", ")
        } else {
            $tbServerDisplay.Text = "$($selectedItems.Count) servers selected"
        }
    }
    
    # Toggle dropdown panel
    $toggleDropdown = {
        $panelDropdown.Visible = -not $panelDropdown.Visible
        if ($panelDropdown.Visible) {
            $btnServerDropdown.Text = "▲"
            # Bring dropdown to front
            $panelDropdown.BringToFront()
        } else {
            $btnServerDropdown.Text = "▼"
            & $updateServerDisplay
        }
    }
    
    $btnServerDropdown.Add_Click($toggleDropdown)
    $tbServerDisplay.Add_Click($toggleDropdown)
    $panelServerCombo.Add_Click($toggleDropdown)
    
    # Update display when checkboxes change
    $clbServers.Add_ItemCheck({
        param($s, $e)
        # Use BeginInvoke to update after the check state changes
        $form.BeginInvoke([Action]$updateServerDisplay)
    })
    
    # Close dropdown when clicking outside
    $form.Add_Deactivate({
        if ($panelDropdown.Visible) {
            $panelDropdown.Visible = $false
            $btnServerDropdown.Text = "▼"
            & $updateServerDisplay
        }
    })
    
    # Also close dropdown when form loses focus
    $form.Add_Leave({
        if ($panelDropdown.Visible) {
            $panelDropdown.Visible = $false
            $btnServerDropdown.Text = "▼"
            & $updateServerDisplay
        }
    })
    
    # Update initial display based on pre-selected servers
    & $updateServerDisplay
    
    # Report Access Summary Panel (shown when credentials exist)
    $currentY += 35
    $panelAccessSummary = New-Object System.Windows.Forms.Panel
    $panelAccessSummary.Location = New-Object System.Drawing.Point(50, $currentY)
    $panelAccessSummary.Size = New-Object System.Drawing.Size(650, 120)
    $panelAccessSummary.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $panelAccessSummary.BackColor = [System.Drawing.Color]::LightBlue
    $panelAccessSummary.Visible = $false
    $form.Controls.Add($panelAccessSummary)
    
    # Load access summary from config if credentials exist
    $accessSummary = $null
    $credentialUserName = ""
    if (Test-Path $ConfigPath) {
        try {
            $config = Import-Clixml -Path $ConfigPath
            if ($config -and $config.GlobalSettings -and $config.GlobalSettings.ReportAccessSummary) {
                $accessSummary = $config.GlobalSettings.ReportAccessSummary
            }
            # Get username from credentials
            if ($config -and $config.GlobalSettings -and $config.GlobalSettings.SharedCredentials) {
                $credentialUserName = $config.GlobalSettings.SharedCredentials.UserName
            }
        } catch {}
    }
    
    if ($accessSummary) {
        # Title label - show username if available
        $titleText = if (-not [string]::IsNullOrWhiteSpace($credentialUserName)) {
            "$credentialUserName Access Report Summary:"
        } else {
            "User Access:"
        }
        $lblServerAccess = New-Object System.Windows.Forms.Label
        $lblServerAccess.Text = $titleText
        $lblServerAccess.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
        $lblServerAccess.Location = New-Object System.Drawing.Point(10, 5)
        $lblServerAccess.Size = New-Object System.Drawing.Size(630, 20)
        $panelAccessSummary.Controls.Add($lblServerAccess)
        
        # Use RichTextBox for color-coded display
        $rtbAccessSummary = New-Object System.Windows.Forms.RichTextBox
        $rtbAccessSummary.Location = New-Object System.Drawing.Point(10, 28)
        $rtbAccessSummary.Size = New-Object System.Drawing.Size(630, 90)
        $rtbAccessSummary.ReadOnly = $true
        $rtbAccessSummary.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
        $rtbAccessSummary.BackColor = [System.Drawing.Color]::White
        $rtbAccessSummary.ForeColor = [System.Drawing.Color]::Black
        $rtbAccessSummary.Font = New-Object System.Drawing.Font('Consolas', 10)
        $rtbAccessSummary.ScrollBars = [System.Windows.Forms.RichTextBoxScrollBars]::Vertical
        
        # Function to append colored text
        $appendColored = {
            param($text, $color)
            if (-not $color) {
                $color = [System.Drawing.Color]::Black
            }
            $start = $rtbAccessSummary.TextLength
            $rtbAccessSummary.AppendText($text)
            $rtbAccessSummary.SelectionStart = $start
            $rtbAccessSummary.SelectionLength = $text.Length
            $rtbAccessSummary.SelectionColor = $color
            $rtbAccessSummary.SelectionLength = 0
            $rtbAccessSummary.SelectionStart = $rtbAccessSummary.TextLength
        }
        
        # Helper function to center-align numbers in a column (6 chars wide)
        $centerAlign = {
            param($value, $width)
            $str = $value.ToString()
            # Use PadLeft with total width, then PadRight to ensure exact width
            $result = $str.PadLeft($width - [Math]::Floor(($width - $str.Length) / 2))
            $result = $result.PadRight($width)
            return $result
        }
        
        # Display each server on a new line first
        if ($accessSummary.ServerBreakdown -and $accessSummary.ServerBreakdown.Count -gt 0) {
            foreach ($serverStat in $accessSummary.ServerBreakdown) {
                # Calculate totals for this server
                $serverTotal = $serverStat.TotalPBIX + $serverStat.TotalRDL
                $serverAccessible = $serverStat.AccessiblePBIX + $serverStat.AccessibleRDL
                $serverNotAccessible = $serverTotal - $serverAccessible
                
                # Server name (black/default) - padded to 20 chars for alignment
                & $appendColored $serverStat.ServerName.PadRight(20) ([System.Drawing.Color]::Black)
                
                # Total reports (blue) - center-aligned in 6 char column
                & $appendColored (& $centerAlign $serverTotal 6) ([System.Drawing.Color]::Blue)
                & $appendColored "     " ([System.Drawing.Color]::Black)  # Spacing (5 spaces)
                
                # Accessible count (green) - center-aligned in 6 char column
                & $appendColored (& $centerAlign $serverAccessible 6) ([System.Drawing.Color]::Green)
                & $appendColored "     " ([System.Drawing.Color]::Black)  # Spacing (5 spaces)
                
                # Not accessible count (red) - center-aligned in 6 char column
                & $appendColored (& $centerAlign $serverNotAccessible 6) ([System.Drawing.Color]::Red)
                & $appendColored "`n" ([System.Drawing.Color]::Black)  # New line
            }
        } else {
            & $appendColored "No server data available" ([System.Drawing.Color]::Gray)
        }
        
        # Calculate overall totals for display at the end
        $overallTotal = $accessSummary.TotalPBIX + $accessSummary.TotalRDL
        $overallAccessible = $accessSummary.AccessiblePBIX + $accessSummary.AccessibleRDL
        $overallNotAccessible = $overallTotal - $overallAccessible
        
        # Calculate percentage (accessible / total * 100)
        $percentage = if ($overallTotal -gt 0) {
            [Math]::Round(($overallAccessible / $overallTotal) * 100, 1)
        } else {
            0
        }
        
        # Determine percentage color based on range
        $percentageColor = if ($percentage -gt 75) {
            [System.Drawing.Color]::Green
        } elseif ($percentage -ge 50) {
            [System.Drawing.Color]::Yellow
        } else {
            [System.Drawing.Color]::Red
        }
        
        # Add separator line before total
        & $appendColored ("-" * 50) ([System.Drawing.Color]::Gray)
        & $appendColored "`n" ([System.Drawing.Color]::Black)  # New line
        
        # Display overall totals at the end with percentage
        & $appendColored "Total".PadRight(20) ([System.Drawing.Color]::Black)
        & $appendColored (& $centerAlign $overallTotal 6) ([System.Drawing.Color]::Blue)
        & $appendColored "     " ([System.Drawing.Color]::Black)  # Spacing
        & $appendColored (& $centerAlign $overallAccessible 6) ([System.Drawing.Color]::Green)
        & $appendColored "     " ([System.Drawing.Color]::Black)  # Spacing
        & $appendColored (& $centerAlign $overallNotAccessible 6) ([System.Drawing.Color]::Red)
        
        # Add extra space and show percentage only
        & $appendColored "          " ([System.Drawing.Color]::Black)  # Extra spacing (10 spaces)
        & $appendColored "$percentage%" ($percentageColor)
        & $appendColored "`n" ([System.Drawing.Color]::Black)  # New line
        
        # Store percentage in accessSummary for later use (for warning message)
        if (-not $accessSummary.PSObject.Properties['Percentage']) {
            Add-Member -InputObject $accessSummary -MemberType NoteProperty -Name "Percentage" -Value $percentage
        } else {
            $accessSummary.Percentage = $percentage
        }
        
        $panelAccessSummary.Controls.Add($rtbAccessSummary)
        
        # Adjust panel height based on number of servers
        # Add extra height for total row (1 line) and separator line (1 line) at the end
        $serversCount = if ($accessSummary.ServerBreakdown) { $accessSummary.ServerBreakdown.Count } else { 0 }
        $baseHeight = 35  # Title label height
        $lineHeight = 22  # Height per server line
        $totalRowsHeight = (2 * $lineHeight)  # Total row + separator line
        $serversRowsHeight = $serversCount * $lineHeight
        $rtbHeight = [Math]::Max(90, $serversRowsHeight + $totalRowsHeight + 10)
        $panelHeight = $baseHeight + $rtbHeight
        
        $rtbAccessSummary.Height = $rtbHeight
        $panelAccessSummary.Size = New-Object System.Drawing.Size(650, $panelHeight)
        $panelAccessSummary.Visible = $true
        $currentY += $panelHeight + 10
    }
    
    # Track access status checkbox - moved below summary panel
    $currentY += 10
    $cbTrackAccess = New-Object System.Windows.Forms.CheckBox
    $cbTrackAccess.Text = "Track and display report access status (shows which reports user can/cannot access)"
    $cbTrackAccess.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $cbTrackAccess.Location = New-Object System.Drawing.Point(50, $currentY)
    $cbTrackAccess.Size = New-Object System.Drawing.Size(650, 25)
    $cbTrackAccess.Checked = $true
    $form.Controls.Add($cbTrackAccess)
    
    # SQL Server Configuration Panel
    $currentY += 35
    $panelSqlConfig = New-Object System.Windows.Forms.GroupBox
    $panelSqlConfig.Text = "SQL Server Destination (Required)"
    $panelSqlConfig.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $panelSqlConfig.Location = New-Object System.Drawing.Point(50, $currentY)
    $panelSqlConfig.Size = New-Object System.Drawing.Size(650, 190)
    $panelSqlConfig.BackColor = [System.Drawing.Color]::WhiteSmoke
    $form.Controls.Add($panelSqlConfig)
    
    # Load saved SQL Server configuration
    $savedSqlConfig = Get-SqlServerConfig
    
    # SQL Server Name
    $lblSqlServer = New-Object System.Windows.Forms.Label
    $lblSqlServer.Text = "SQL Server:"
    $lblSqlServer.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblSqlServer.Location = New-Object System.Drawing.Point(15, 25)
    $lblSqlServer.Size = New-Object System.Drawing.Size(90, 20)
    $panelSqlConfig.Controls.Add($lblSqlServer)
    
    $tbSqlServer = New-Object System.Windows.Forms.TextBox
    $tbSqlServer.Location = New-Object System.Drawing.Point(110, 23)
    $tbSqlServer.Size = New-Object System.Drawing.Size(520, 25)
    $tbSqlServer.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $tbSqlServer.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    if ($savedSqlConfig -and $savedSqlConfig.SqlServerName) {
        $tbSqlServer.Text = $savedSqlConfig.SqlServerName
    }
    $panelSqlConfig.Controls.Add($tbSqlServer)
    
    # Database Name
    $lblDatabase = New-Object System.Windows.Forms.Label
    $lblDatabase.Text = "Database:"
    $lblDatabase.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblDatabase.Location = New-Object System.Drawing.Point(15, 55)
    $lblDatabase.Size = New-Object System.Drawing.Size(90, 20)
    $panelSqlConfig.Controls.Add($lblDatabase)
    
    $tbDatabase = New-Object System.Windows.Forms.TextBox
    $tbDatabase.Location = New-Object System.Drawing.Point(110, 53)
    $tbDatabase.Size = New-Object System.Drawing.Size(180, 25)
    $tbDatabase.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $tbDatabase.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    if ($savedSqlConfig -and $savedSqlConfig.SqlDatabaseName) {
        $tbDatabase.Text = $savedSqlConfig.SqlDatabaseName
    }
    $panelSqlConfig.Controls.Add($tbDatabase)
    
    # Schema Name
    $lblSchema = New-Object System.Windows.Forms.Label
    $lblSchema.Text = "Schema:"
    $lblSchema.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblSchema.Location = New-Object System.Drawing.Point(300, 55)
    $lblSchema.Size = New-Object System.Drawing.Size(50, 20)
    $panelSqlConfig.Controls.Add($lblSchema)
    
    $tbSchema = New-Object System.Windows.Forms.TextBox
    $tbSchema.Location = New-Object System.Drawing.Point(355, 53)
    $tbSchema.Size = New-Object System.Drawing.Size(80, 25)
    $tbSchema.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $tbSchema.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $tbSchema.Text = if ($savedSqlConfig -and $savedSqlConfig.SqlSchemaName) { $savedSqlConfig.SqlSchemaName } else { "" }
    $panelSqlConfig.Controls.Add($tbSchema)
    
    # Table Name
    $lblTable = New-Object System.Windows.Forms.Label
    $lblTable.Text = "Table:"
    $lblTable.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblTable.Location = New-Object System.Drawing.Point(445, 55)
    $lblTable.Size = New-Object System.Drawing.Size(45, 20)
    $panelSqlConfig.Controls.Add($lblTable)
    
    $tbTable = New-Object System.Windows.Forms.TextBox
    $tbTable.Location = New-Object System.Drawing.Point(495, 53)
    $tbTable.Size = New-Object System.Drawing.Size(135, 25)
    $tbTable.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $tbTable.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $tbTable.Text = if ($savedSqlConfig -and $savedSqlConfig.SqlTableName) { $savedSqlConfig.SqlTableName } else { "" }
    $panelSqlConfig.Controls.Add($tbTable)
    
    # Authentication Type
    $rbWindowsAuth = New-Object System.Windows.Forms.RadioButton
    $rbWindowsAuth.Text = "Windows Authentication"
    $rbWindowsAuth.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $rbWindowsAuth.Location = New-Object System.Drawing.Point(15, 85)
    $rbWindowsAuth.Size = New-Object System.Drawing.Size(180, 20)
    if ($savedSqlConfig) {
        $rbWindowsAuth.Checked = -not $savedSqlConfig.UseSqlServerAuth
    } else {
        $rbWindowsAuth.Checked = $true
    }
    $panelSqlConfig.Controls.Add($rbWindowsAuth)
    
    $rbSqlAuth = New-Object System.Windows.Forms.RadioButton
    $rbSqlAuth.Text = "SQL Server Authentication"
    $rbSqlAuth.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $rbSqlAuth.Location = New-Object System.Drawing.Point(200, 85)
    $rbSqlAuth.Size = New-Object System.Drawing.Size(190, 20)
    if ($savedSqlConfig) {
        $rbSqlAuth.Checked = $savedSqlConfig.UseSqlServerAuth
    }
    $panelSqlConfig.Controls.Add($rbSqlAuth)
    
    # SQL Username
    $lblSqlUser = New-Object System.Windows.Forms.Label
    $lblSqlUser.Text = "Username:"
    $lblSqlUser.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblSqlUser.Location = New-Object System.Drawing.Point(15, 115)
    $lblSqlUser.Size = New-Object System.Drawing.Size(90, 20)
    $lblSqlUser.Enabled = $rbSqlAuth.Checked
    $panelSqlConfig.Controls.Add($lblSqlUser)
    
    $tbSqlUser = New-Object System.Windows.Forms.TextBox
    $tbSqlUser.Location = New-Object System.Drawing.Point(110, 113)
    $tbSqlUser.Size = New-Object System.Drawing.Size(235, 25)
    $tbSqlUser.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $tbSqlUser.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $tbSqlUser.Enabled = $rbSqlAuth.Checked
    if ($savedSqlConfig -and $savedSqlConfig.SqlUsername) {
        $tbSqlUser.Text = $savedSqlConfig.SqlUsername
    }
    $panelSqlConfig.Controls.Add($tbSqlUser)
    
    # SQL Password
    $lblSqlPass = New-Object System.Windows.Forms.Label
    $lblSqlPass.Text = "Password:"
    $lblSqlPass.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblSqlPass.Location = New-Object System.Drawing.Point(355, 115)
    $lblSqlPass.Size = New-Object System.Drawing.Size(70, 20)
    $lblSqlPass.Enabled = $rbSqlAuth.Checked
    $panelSqlConfig.Controls.Add($lblSqlPass)
    
    $tbSqlPass = New-Object System.Windows.Forms.TextBox
    $tbSqlPass.Location = New-Object System.Drawing.Point(430, 113)
    $tbSqlPass.Size = New-Object System.Drawing.Size(150, 25)
    $tbSqlPass.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $tbSqlPass.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $tbSqlPass.PasswordChar = '*'
    $tbSqlPass.Enabled = $rbSqlAuth.Checked
    if ($savedSqlConfig -and $savedSqlConfig.SqlPassword) {
        $tbSqlPass.Text = $savedSqlConfig.SqlPassword
    }
    $panelSqlConfig.Controls.Add($tbSqlPass)
    
    # Enable/disable SQL auth fields based on radio button selection
    $rbSqlAuth.Add_CheckedChanged({
        $lblSqlUser.Enabled = $rbSqlAuth.Checked
        $tbSqlUser.Enabled = $rbSqlAuth.Checked
        $lblSqlPass.Enabled = $rbSqlAuth.Checked
        $tbSqlPass.Enabled = $rbSqlAuth.Checked
    })
    
    # Info label
    $currentY += 205
    $lblInfo = New-Object System.Windows.Forms.Label
    $lblInfo.Text = "This will extract connection strings from Power BI reports and import them to SQL Server."
    $lblInfo.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $lblInfo.ForeColor = [System.Drawing.Color]::DarkSlateGray
    $lblInfo.Location = New-Object System.Drawing.Point(50, $currentY)
    $lblInfo.Size = New-Object System.Drawing.Size(650, 20)
    $form.Controls.Add($lblInfo)
    
    # Warning label - show if access percentage is below 50%
    $currentY += 25
    $lblWarning = New-Object System.Windows.Forms.TextBox
    $warningText = ""
    $warningPercentage = $null
    
    # Check access percentage from summary
    if ($accessSummary) {
        $totalReports = $accessSummary.TotalPBIX + $accessSummary.TotalRDL
        $accessibleReports = $accessSummary.AccessiblePBIX + $accessSummary.AccessibleRDL
        if ($totalReports -gt 0) {
            $warningPercentage = [Math]::Round(($accessibleReports / $totalReports) * 100, 1)
            if ($warningPercentage -lt 50) {
                $warningText = "⚠ WARNING: Your credential has access to only $warningPercentage% of reports. " +
                              "It is better to change your user credential to improve access coverage."
            }
        }
    }
    
    $lblWarning.Text = $warningText
    $lblWarning.Font = New-Object System.Drawing.Font('Segoe UI', 8, [System.Drawing.FontStyle]::Bold)
    $lblWarning.ForeColor = [System.Drawing.Color]::Red
    $lblWarning.BackColor = $form.BackColor
    $lblWarning.BorderStyle = [System.Windows.Forms.BorderStyle]::None
    $lblWarning.Multiline = $true
    $lblWarning.ReadOnly = $true
    $lblWarning.Location = New-Object System.Drawing.Point(50, $currentY)
    $lblWarning.Size = New-Object System.Drawing.Size(650, 40)
    $lblWarning.ScrollBars = [System.Windows.Forms.ScrollBars]::None
    $lblWarning.Visible = (-not [string]::IsNullOrWhiteSpace($warningText))
    $form.Controls.Add($lblWarning)
    
    # Buttons - all at same height with auto-sized widths
    # Adjust button Y position based on warning visibility
    if ($lblWarning.Visible) {
        $currentY += 50
    } else {
        $currentY += 20
    }
    $currentY += 20
    $buttonHeight = 45
    $buttonSpacing = 15
    
    # Measure text sizes for buttons
    $tempGraphics = $form.CreateGraphics()
    $extractFont = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $cancelFont = New-Object System.Drawing.Font('Segoe UI', 10)
    $scheduleFont = New-Object System.Drawing.Font('Segoe UI', 9)
    
    $extractTextSize = $tempGraphics.MeasureString("Import to SQL Server", $extractFont)
    $cancelTextSize = $tempGraphics.MeasureString("Cancel", $cancelFont)
    $scheduleTextSize = $tempGraphics.MeasureString("Schedule Task", $scheduleFont)
    $tempGraphics.Dispose()
    
    # Calculate button widths with padding
    $btnScheduleWidth = [Math]::Max(140, [int]$scheduleTextSize.Width + 30)
    $btnExtractWidth = [Math]::Max(220, [int]$extractTextSize.Width + 40)
    $btnCancelWidth = [Math]::Max(100, [int]$cancelTextSize.Width + 30)
    
    # Position buttons from left, with spacing
    $startX = 50
    $btnScheduleX = $startX
    $btnExtractX = $btnScheduleX + $btnScheduleWidth + $buttonSpacing
    $btnCancelX = $btnExtractX + $btnExtractWidth + $buttonSpacing
    
    # Schedule Task button (leftmost)
    $btnSchedule = New-Object System.Windows.Forms.Button
    $btnSchedule.Text = "Schedule Task"
    $btnSchedule.Font = $scheduleFont
    $btnSchedule.Size = New-Object System.Drawing.Size($btnScheduleWidth, $buttonHeight)
    $btnSchedule.Location = New-Object System.Drawing.Point($btnScheduleX, $currentY)
    $btnSchedule.BackColor = [System.Drawing.Color]::ForestGreen
    $btnSchedule.ForeColor = [System.Drawing.Color]::White
    $btnSchedule.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $form.Controls.Add($btnSchedule)
    
    # Import to SQL Server button (center)
    $btnExtract = New-Object System.Windows.Forms.Button
    $btnExtract.Text = "Import to SQL Server"
    $btnExtract.Font = $extractFont
    $btnExtract.Size = New-Object System.Drawing.Size($btnExtractWidth, $buttonHeight)
    $btnExtract.Location = New-Object System.Drawing.Point($btnExtractX, $currentY)
    $btnExtract.BackColor = [System.Drawing.Color]::DodgerBlue
    $btnExtract.ForeColor = [System.Drawing.Color]::White
    $btnExtract.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $form.AcceptButton = $btnExtract
    $form.Controls.Add($btnExtract)
    
    # Cancel button (rightmost)
    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = "Cancel"
    $btnCancel.Font = $cancelFont
    $btnCancel.Size = New-Object System.Drawing.Size($btnCancelWidth, $buttonHeight)
    $btnCancel.Location = New-Object System.Drawing.Point($btnCancelX, $currentY)
    $btnCancel.BackColor = [System.Drawing.Color]::Gray
    $btnCancel.ForeColor = [System.Drawing.Color]::White
    $btnCancel.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $form.CancelButton = $btnCancel
    $form.Controls.Add($btnCancel)
    
    # Adjust form size based on content
    $currentY += $buttonHeight + 30
    $form.ClientSize = New-Object System.Drawing.Size(750, $currentY)
    
    $script:result = $null
    
    $btnExtract.Add_Click({
        # Close dropdown if open
        $panelDropdown.Visible = $false
        $btnServerDropdown.Text = "▼"
        
        # Get selected servers
        $selectedServers = @()
        for ($i = 0; $i -lt $clbServers.Items.Count; $i++) {
            if ($clbServers.GetItemChecked($i)) {
                $selectedServers += $clbServers.Items[$i]
            }
        }
        # If no servers selected, use empty string (means all servers)
        $selectedServer = if ($selectedServers.Count -eq 0) { "" } else { ($selectedServers -join ",") }
        
        # Get SQL Server configuration
        $sqlServerName = $tbSqlServer.Text.Trim()
        $sqlDatabaseName = $tbDatabase.Text.Trim()
        $sqlSchemaName = $tbSchema.Text.Trim()
        $sqlTableName = $tbTable.Text.Trim()
        $useSqlAuth = $rbSqlAuth.Checked
        $sqlUsername = $tbSqlUser.Text.Trim()
        $sqlPassword = $tbSqlPass.Text
        
        # Validate SQL Server configuration
        $validationErrors = @()
        
        if ([string]::IsNullOrWhiteSpace($sqlServerName)) {
            $validationErrors += "• SQL Server name is required"
        }
        
        if ([string]::IsNullOrWhiteSpace($sqlDatabaseName)) {
            $validationErrors += "• Database name is required"
        }
        
        if ([string]::IsNullOrWhiteSpace($sqlTableName)) {
            $validationErrors += "• Table name is required"
        }
        
        if ($useSqlAuth) {
            if ([string]::IsNullOrWhiteSpace($sqlUsername)) {
                $validationErrors += "• SQL Username is required (SQL Server Authentication)"
            }
            if ([string]::IsNullOrWhiteSpace($sqlPassword)) {
                $validationErrors += "• SQL Password is required (SQL Server Authentication)"
            }
        }
        
        if ($validationErrors.Count -gt 0) {
            $errorMessage = "Please fill in the required SQL Server fields:`n`n" + ($validationErrors -join "`n")
            [System.Windows.Forms.MessageBox]::Show(
                $errorMessage,
                "Missing SQL Server Configuration",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        
        # Save SQL Server configuration
        Save-SqlServerConfig -SqlServerName $sqlServerName -SqlDatabaseName $sqlDatabaseName -SqlSchemaName $sqlSchemaName -SqlTableName $sqlTableName -UseSqlServerAuth $useSqlAuth -SqlUsername $sqlUsername -SqlPassword $sqlPassword | Out-Null
        
        # TEST SQL SERVER CONNECTION BEFORE PROCEEDING
        # Show progress message
        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $btnExtract.Enabled = $false
        $btnExtract.Text = "Testing SQL Connection..."
        $form.Refresh()
        
        # Test SQL connection
        $sqlTestParams = @{
            SqlServerName = $sqlServerName
            DatabaseName = $sqlDatabaseName
            TableName = $sqlTableName
            SchemaName = $sqlSchemaName
            ShowMessageBox = $true
        }
        
        if ($useSqlAuth) {
            $sqlTestParams.UseSqlServerAuth = $true
            $sqlTestParams.SqlUsername = $sqlUsername
            $sqlTestParams.SqlPassword = $sqlPassword
        }
        
        $sqlTestPassed = Test-SqlServerConnection @sqlTestParams
        
        # Restore button state
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
        $btnExtract.Enabled = $true
        $btnExtract.Text = "Import to SQL Server"
        $form.Refresh()
        
        # If test failed, keep form open so user can correct the values
        if (-not $sqlTestPassed) {
            return
        }
        
        # Test passed - show success message and close form
        [System.Windows.Forms.MessageBox]::Show(
            "SQL Server connection test PASSED!`n`nAll permissions verified.`nReady to extract and import data.",
            "SQL Server - Connection OK",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
        
        $script:result = @{
            ServerName = $selectedServer
            TrackAccessStatus = $cbTrackAccess.Checked
            SqlServerName = $sqlServerName
            SqlDatabaseName = $sqlDatabaseName
            SqlSchemaName = $sqlSchemaName
            SqlTableName = $sqlTableName
            UseSqlServerAuth = $useSqlAuth
            SqlUsername = $sqlUsername
            SqlPassword = $sqlPassword
            Cancelled = $false
        }
        $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $form.Close()
    })
    
    $btnCancel.Add_Click({
        # Close dropdown if open
        $panelDropdown.Visible = $false
        $btnServerDropdown.Text = "▼"
        
        $script:result = @{
            Cancelled = $true
        }
        $form.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
        $form.Close()
    })
    
    $btnSchedule.Add_Click({
        # Close dropdown if open
        $panelDropdown.Visible = $false
        $btnServerDropdown.Text = "▼"
        
        # Get selected servers
        $selectedServers = @()
        for ($i = 0; $i -lt $clbServers.Items.Count; $i++) {
            if ($clbServers.GetItemChecked($i)) {
                $selectedServers += $clbServers.Items[$i]
            }
        }
        # If no servers selected, use empty string (means all servers)
        $selectedServer = if ($selectedServers.Count -eq 0) { "" } else { ($selectedServers -join ",") }
        
        # Get SQL Server configuration
        $sqlServerName = $tbSqlServer.Text.Trim()
        $sqlDatabaseName = $tbDatabase.Text.Trim()
        $sqlSchemaName = $tbSchema.Text.Trim()
        $sqlTableName = $tbTable.Text.Trim()
        $useSqlAuth = $rbSqlAuth.Checked
        $sqlUsername = $tbSqlUser.Text.Trim()
        $sqlPassword = $tbSqlPass.Text
        
        # Save SQL Server configuration
        Save-SqlServerConfig -SqlServerName $sqlServerName -SqlDatabaseName $sqlDatabaseName -SqlSchemaName $sqlSchemaName -SqlTableName $sqlTableName -UseSqlServerAuth $useSqlAuth -SqlUsername $sqlUsername -SqlPassword $sqlPassword | Out-Null
        
        # Build arguments - SECURITY: Do NOT pass SQL credentials as command-line arguments
        # Credentials are stored securely and will be loaded by the script when it runs
        $taskArgs = "-TrackAccessStatus"
        if (-not [string]::IsNullOrWhiteSpace($selectedServer)) {
            $taskArgs += " -ServerName `"$selectedServer`""
        }
        if (-not [string]::IsNullOrWhiteSpace($ConfigPath)) {
            $taskArgs += " -ConfigPath `"$ConfigPath`""
        }
        if (-not [string]::IsNullOrWhiteSpace($sqlServerName)) {
            $taskArgs += " -SqlServerName `"$sqlServerName`""
        }
        if (-not [string]::IsNullOrWhiteSpace($sqlDatabaseName)) {
            $taskArgs += " -SqlDatabaseName `"$sqlDatabaseName`""
        }
        if (-not [string]::IsNullOrWhiteSpace($sqlSchemaName)) {
            $taskArgs += " -SqlSchemaName `"$sqlSchemaName`""
        }
        if (-not [string]::IsNullOrWhiteSpace($sqlTableName)) {
            $taskArgs += " -SqlTableName `"$sqlTableName`""
        }
        # SECURITY: Only pass UseSqlServerAuth flag, NOT credentials
        # The script will load credentials securely from Windows Credential Manager or encrypted XML
        if ($useSqlAuth) {
            $taskArgs += " -UseSqlServerAuth"
            # DO NOT pass username/password - they are stored securely and will be loaded automatically
        }
        
        # Get script directory - try multiple methods
        $scriptDir = $null
        # Method 1: Try to get from current script's directory (most reliable)
        if ($PSScriptRoot) {
            $scriptDir = $PSScriptRoot
        } elseif ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) {
            $scriptDir = Split-Path -Parent $PSCommandPath
        } elseif ($MyInvocation.MyCommand.Path) {
            $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
        }
        # Method 2: Try to get from ConfigPath parent
        if (-not $scriptDir -and -not [string]::IsNullOrWhiteSpace($ConfigPath)) {
            $configDir = Split-Path -Parent $ConfigPath
            if (Test-Path (Join-Path $configDir "PowerBI-TaskScheduler.ps1")) {
                $scriptDir = $configDir
            }
        }
        # Method 3: Try common script locations (without hardcoded path)
        if (-not $scriptDir) {
            $commonPaths = @(
                (Join-Path $env:USERPROFILE "Documents"),
                (Get-Location).Path
            )
            foreach ($path in $commonPaths) {
                if (Test-Path (Join-Path $path "PowerBI-TaskScheduler.ps1")) {
                    $scriptDir = $path
                    break
                }
            }
        }
        # Method 4: Use current location as fallback
        if (-not $scriptDir) {
            $scriptDir = (Get-Location).Path
        }
        
        $taskScriptPath = Join-Path $scriptDir "PowerBI-TaskScheduler.ps1"
        # Try to find PowerBI-ConnectionStrings.ps1 in same directory as PowerBI-TaskScheduler.ps1
        $connectionScriptPath = Join-Path $scriptDir "PowerBI-ConnectionStrings.ps1"
        if (-not (Test-Path $connectionScriptPath)) {
            # Try current script location
            if ($PSScriptRoot) {
                $connectionScriptPath = Join-Path $PSScriptRoot "PowerBI-ConnectionStrings.ps1"
            } elseif ($MyInvocation.MyCommand.Path) {
                $connectionScriptPath = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "PowerBI-ConnectionStrings.ps1"
            }
        }
        
        if (-not (Test-Path $taskScriptPath)) {
            [System.Windows.Forms.MessageBox]::Show("Task Scheduler script not found: $taskScriptPath", "Error", 'OK', 'Error') | Out-Null
            return
        }
        
        if (-not (Test-Path $connectionScriptPath)) {
            [System.Windows.Forms.MessageBox]::Show("ConnectionStrings script not found: $connectionScriptPath", "Error", 'OK', 'Error') | Out-Null
            return
        }
        
        try {
            # Set a clean, secure task name (no SQL credentials or sensitive info)
            $cleanTaskName = "PBI Connection Strings Extraction"
            Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$taskScriptPath`" -Show -ScriptPath `"$connectionScriptPath`" -TaskName `"$cleanTaskName`" -Arguments `"$taskArgs`"" -WindowStyle Normal
            [System.Windows.Forms.MessageBox]::Show("Task Scheduler opened. Configure the schedule and click 'Create / Update Task'.", "Scheduling", 'OK', 'Information') | Out-Null
        } catch {
            [System.Windows.Forms.MessageBox]::Show("Failed to launch Task Scheduler: $($_.Exception.Message)", "Error", 'OK', 'Error') | Out-Null
        }
    })
    
    $dialogResult = $form.ShowDialog()
    
    if ($dialogResult -eq [System.Windows.Forms.DialogResult]::OK -and $null -ne $script:result) {
        return $script:result
    } else {
        return @{ Cancelled = $true }
    }
}

# ===================================================================
# EXPORT FUNCTIONS
# ===================================================================
Export-ModuleMember -Function Write-Host, Write-Error, Write-Warning, Get-SharedCredential, Get-ServerCredential, Get-ReportAccessSummary, Save-ReportAccessSummary, ConvertFrom-ConnectionString, Get-ConnectionStringsFromServer, Save-SqlServerConfig, Get-SqlServerConfig, Write-SqlImportLog, Test-SqlServerConnection, Import-ConnectionStringsToSql, Show-ConnectionStringsGUI
