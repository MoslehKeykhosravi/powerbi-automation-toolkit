# ===================================================================
# Multi-Server Power BI Report Server Backup Script
# Professional Enterprise Solution
# ===================================================================
param(
    [string]$ConfigPath = "",
    [switch]$ListServers,
    [string]$ServerName = "",
    [switch]$LoadFunctionsOnly,
    [switch]$Configuration,
    [switch]$Background
)

# ===================================================================
# LOAD MODULES
# ===================================================================
$SCRIPT_DIR = if ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }

# Load PowerBI-Common module
$commonModulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Common\PowerBI-Common.psm1"
if (Test-Path $commonModulePath) {
    Import-Module $commonModulePath -Force -ErrorAction Stop -Global
    Write-Verbose "PowerBI-Common module loaded successfully"
} else {
    # Fallback: Load environment variables from .env file if module not found
    $ENV_LOADER = Join-Path $SCRIPT_DIR "PowerBI-EnvLoader.ps1"
    if (Test-Path $ENV_LOADER) {
        . $ENV_LOADER
    } else {
        Write-Warning "PowerBI-Common module and PowerBI-EnvLoader.ps1 not found. Some features may not work."
    }
}

# Load PowerBI-Backup module
$modulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Backup\PowerBI-Backup.psd1"
if (Test-Path $modulePath) {
    Import-Module $modulePath -Force -ErrorAction Stop
    Write-Verbose "PowerBI-Backup module loaded successfully"
} else {
    Write-Error "PowerBI-Backup module not found at: $modulePath"
    exit 1
}

# ===================================================================
# CONFIG PATH PERSISTENCE (using PowerBI-Common module functions)
# ===================================================================

# If ConfigPath not provided, try to load last used path, otherwise use default from .env
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $lastUsedPath = Get-LastUsedConfigPath
    if ($lastUsedPath) {
        $ConfigPath = $lastUsedPath
    } else {
        # Get default path from .env file (REQUIRED - no hardcoded fallback)
        $defaultConfigPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
        if ([string]::IsNullOrWhiteSpace($defaultConfigPath)) {
            Write-Error "DEFAULT_CONFIG_PATH is not set in .env file. Please create a .env file based on .env.example and set DEFAULT_CONFIG_PATH."
            Write-Host "`nTo fix this:" -ForegroundColor Yellow
            Write-Host "1. Copy .env.example to .env" -ForegroundColor Cyan
            Write-Host "2. Edit .env and set DEFAULT_CONFIG_PATH to your configuration file path" -ForegroundColor Cyan
            Write-Host "3. Example: DEFAULT_CONFIG_PATH=\\server\share\PBI_Backup_Config\servers.xml" -ForegroundColor Gray
            exit 1
        }
        $ConfigPath = $defaultConfigPath
    }
}

# ===================================================================
# BACKGROUND MODE HANDLING
# ===================================================================
if ($Background) {
    # Suppress all console output in background mode
    # Redirect output to log file instead
    $logDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config\Logs"
    if (-not (Test-Path $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    $logFile = Join-Path $logDir "PowerBI-Backup_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
    
    # Store log file path in script scope for access in functions
    $script:BackgroundLogFile = $logFile
    
    # Log startup information
    $startupInfo = @"
================================================================================
PowerBI-Backup.ps1 - Background Mode Started
Start Time: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
Log File: $logFile
Config Path: $ConfigPath
Server Name: $(if ($ServerName) { $ServerName } else { "All Servers" })
================================================================================
"@
    Add-Content -Path $logFile -Value $startupInfo -ErrorAction SilentlyContinue
    
    # Create wrapper functions to override Write-Host, Write-Error, Write-Warning
    # These will be called instead of the cmdlets when defined in script scope
    function Write-Host {
        param(
            [object]$Object,
            [ConsoleColor]$ForegroundColor = [ConsoleColor]::White,
            [ConsoleColor]$BackgroundColor = [ConsoleColor]::Black,
            [switch]$NoNewline
        )
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $logMessage = "[$timestamp] $Object"
        Add-Content -Path $script:BackgroundLogFile -Value $logMessage -ErrorAction SilentlyContinue
    }
    
    function Write-Error {
        param(
            [object]$Message,
            [string]$Category,
            [string]$ErrorId,
            [string]$TargetObject,
            [string]$RecommendedAction,
            [string]$CategoryActivity,
            [string]$CategoryReason,
            [string]$CategoryTargetName,
            [string]$CategoryTargetType,
            [string]$Exception
        )
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $errorMessage = if ($Message) { $Message.ToString() } else { $_.Exception.Message }
        $logMessage = "[$timestamp] [ERROR] $errorMessage"
        Add-Content -Path $script:BackgroundLogFile -Value $logMessage -ErrorAction SilentlyContinue
    }
    
    function Write-Warning {
        param([string]$Message)
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $logMessage = "[$timestamp] [WARNING] $Message"
        Add-Content -Path $script:BackgroundLogFile -Value $logMessage -ErrorAction SilentlyContinue
    }
    
    # Prevent GUI dialogs from showing in background mode
    # Configuration and ListServers should not run in background
    if ($Configuration -or $ListServers) {
        Write-Host "ERROR: -Configuration and -ListServers cannot be used with -Background mode" -ForegroundColor Red
        exit 1
    }
    
    Write-Host "Background mode enabled. All output will be logged to: $logFile" -ForegroundColor Green
}

# ===================================================================
# CONFIGURATION MANAGEMENT
# ===================================================================

# Add Windows Forms assembly for GUI
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing


# ===================================================================
# FUNCTIONS
# ===================================================================
# All functions are now in Modules/PowerBI-Backup/PowerBI-Backup.psm1
# ===================================================================

# ===================================================================
# MAIN EXECUTION
# ===================================================================

try {
    # Handle load functions only command
    if ($LoadFunctionsOnly) {
        Write-Host "Functions loaded successfully!" -ForegroundColor Green
        Write-Host "Available functions:" -ForegroundColor Cyan
        Write-Host "- Add-PBIServer" -ForegroundColor White
        Write-Host "- Remove-PBIServer" -ForegroundColor White
        Write-Host "- Show-ConfiguredServers" -ForegroundColor White
        Write-Host "- Get-ServerCredential" -ForegroundColor White
        Write-Host "- Test-ServerCredentials" -ForegroundColor White
        Write-Host "- Find-PBIServer" -ForegroundColor White
        Write-Host "`nUsage examples:" -ForegroundColor Yellow
        Write-Host "Add-PBIServer -ServerName 'Test' -ReportServerUrl 'https://example.com/power_bi'" -ForegroundColor Gray
        Write-Host "Add-PBIServer -ServerName 'Test2' -ReportServerUrl 'https://example2.com/power_bi' -SourceServerName 'Test'" -ForegroundColor Gray
        Write-Host "Show-ConfiguredServers" -ForegroundColor Gray
        return
    }
    
    # Handle add server command
    if ($Configuration) {
        Write-Host "=== ADD SERVER MODE ===" -ForegroundColor Green
        Write-Host "Opening server configuration dialog..." -ForegroundColor Cyan
        Write-Host "`n💡 TIP: Use " -NoNewline -ForegroundColor Gray
        Write-Host "-Configuration" -NoNewline -ForegroundColor Yellow
        Write-Host " parameter to quickly open this dialog!" -ForegroundColor Gray
        
        # Initialize configuration first
        $servers = Initialize-ServerConfig -ConfigPath $ConfigPath
        
        # Show the GUI dialog to add servers
        $addedServer = Show-AddServerDialog -ConfigPath $ConfigPath
        
        if ($addedServer) {
            Write-Host "✓ Server added successfully!" -ForegroundColor Green
            Write-Host "Server Name: $($addedServer.ServerName)" -ForegroundColor White
            Write-Host "Server URL: $($addedServer.ReportServerUrl)" -ForegroundColor White
            Write-Host "Backup Root: $($addedServer.BackupRoot)" -ForegroundColor White
        } else {
            Write-Host "No server was added." -ForegroundColor Yellow
        }
        return
    }
    
    # Handle list servers command
    if ($ListServers) {
        Show-ConfiguredServers -ConfigPath $ConfigPath
        return
    }
    
    # Start timing
    $startTime = Get-Date
    Write-Host "=== POWER BI BACKUP STARTED ===" -ForegroundColor Green
    Write-Host "Start Time: $startTime" -ForegroundColor Yellow
    
    # In background mode, log that we're starting
    if ($Background) {
        Write-Host "Running in background mode - all output logged to: $script:BackgroundLogFile" -ForegroundColor Cyan
    }
    
    # Initialize configuration (use Silent mode in background to avoid prompts)
    $servers = Initialize-ServerConfig -ConfigPath $ConfigPath -Silent:$Background
    
    # Create date-based download path
    $dateStamp = Get-Date -Format 'yyyyMMdd'
    
    # Check if BackupRoot is configured
    if ([string]::IsNullOrEmpty($servers.GlobalSettings.BackupRoot)) {
        Write-Host "`n=== BACKUP ROOT NOT CONFIGURED ===" -ForegroundColor Yellow
        Write-Host "No backup root path is configured. Please add a server first to set the backup root." -ForegroundColor Cyan
        
        if ($Background) {
            Write-Host "ERROR: Cannot run backup in background mode - backup root not configured." -ForegroundColor Red
            Write-Host "Please run the script without -Background to configure backup root first:" -ForegroundColor Yellow
            Write-Host "  .\PowerBI-Backup.ps1 -Configuration" -ForegroundColor Cyan
            exit 1
        }
        
        # (intentionally not echoing one-line usage here)
        Write-Host "" -ForegroundColor White
        Write-Host "USAGE EXAMPLES:" -ForegroundColor Cyan
        Write-Host "1) Open configuration dialog" -ForegroundColor White
        $scriptName = if ($PSCommandPath) { Split-Path -Leaf $PSCommandPath } else { 'PowerBI-Backup.ps1' }
        Write-Host ("   .\\{0} -Configuration" -f $scriptName) -ForegroundColor Yellow
        Write-Host "" -ForegroundColor White
        Write-Host "2) Add a new server via command" -ForegroundColor White
        Write-Host "   Add-PBIServer -ServerName 'MyServer' -ReportServerUrl 'https://myserver/power_bi' -BackupRoot '\\server\\share' -ConfigPath '\$env:DEFAULT_CONFIG_PATH'" -ForegroundColor Yellow
        Write-Host "" -ForegroundColor White
        Write-Host "3) List configured servers" -ForegroundColor White
        Write-Host ("   .\\{0} -ListServers" -f $scriptName) -ForegroundColor Yellow
        exit 1
    }
    
    $baseDownloadPath = Join-Path $servers.GlobalSettings.BackupRoot "PowerBI_Reports_$dateStamp"
    
    # Create base directory
    New-Item -Path $baseDownloadPath -ItemType Directory -Force | Out-Null
    Write-Host "✓ Base backup directory created: $baseDownloadPath" -ForegroundColor Green
    
    # Determine which servers to backup, filtering out invalid entries
    $validServers = @()
    if ($servers -and $servers.Servers) {
        $validServers = $servers.Servers | Where-Object { $_ -and $_.Name -and ( $_.ReportServerUrl -or $_.ReportServerUri ) }
    }
    $serversToBackup = if ($ServerName) {
        $validServers | Where-Object { $_.Name -eq $ServerName }
    } else {
        $validServers
    }
    
    if ($serversToBackup.Count -eq 0) {
        Write-Host "No servers found to backup." -ForegroundColor Yellow
        if ($ServerName) {
            Write-Host "Server '$ServerName' not found. Use -ListServers to see available servers." -ForegroundColor Red
            if ($Background) {
                Write-Host "ERROR: Cannot run backup in background mode - no servers configured or server not found." -ForegroundColor Red
            }
            exit 1
        }
        
        # No servers configured
        if ($Background) {
            # In background mode, cannot show GUI - exit with error
            Write-Host "ERROR: No servers configured. Cannot run backup in background mode without servers." -ForegroundColor Red
            Write-Host "Please run the script without -Background to configure servers first:" -ForegroundColor Yellow
            Write-Host "  .\PowerBI-Backup.ps1 -Configuration" -ForegroundColor Cyan
            exit 1
        }
        
        # Not in background mode - show dialog
        Write-Host "`n=== NO SERVERS CONFIGURED ===" -ForegroundColor Yellow
        Write-Host "Opening server configuration dialog..." -ForegroundColor Green
        
        # Show the GUI dialog to add servers
        $addedServer = Show-AddServerDialog -ConfigPath $ConfigPath
        
        if ($addedServer) {
            Write-Host "✓ Server added successfully!" -ForegroundColor Green
            Write-Host "`nReloading configuration and starting backup..." -ForegroundColor Cyan
            
            # If the dialog used a different config path, switch to it
            if ($addedServer.ConfigPath -and -not [string]::IsNullOrWhiteSpace($addedServer.ConfigPath)) {
                $ConfigPath = $addedServer.ConfigPath
            }

            # Reload configuration to get the newly added server from the selected config path without extra logs
            $servers = Initialize-ServerConfig -ConfigPath $ConfigPath -Silent
            $serversToBackup = $servers.Servers
            
            if ($serversToBackup.Count -eq 0) {
                Write-Host "Still no servers found after adding. Exiting." -ForegroundColor Red
                exit 1
            }
        } else {
            Write-Host "No server was added. Exiting." -ForegroundColor Yellow
            exit 1
        }
    }
    
    # Backup each server
    $backupResults = @()
    foreach ($server in $serversToBackup) {
        $result = Backup-PBIServer -Server $server -BaseDownloadPath $baseDownloadPath -ConfigPath $ConfigPath
        $backupResults += ,$result
    }
    
    # Create overall summary
    $endTime = Get-Date
    $totalTime = $endTime - $startTime
    
    $separatorLine = "=" * 80
    Write-Host "`n$separatorLine" -ForegroundColor Green
    Write-Host "MULTI-SERVER BACKUP COMPLETED!" -ForegroundColor Green
    Write-Host $separatorLine -ForegroundColor Green
    
    Write-Host "`n=== OVERALL PERFORMANCE SUMMARY ===" -ForegroundColor Cyan
    Write-Host "Start Time:    $startTime" -ForegroundColor White
    Write-Host "End Time:      $endTime" -ForegroundColor White
    Write-Host "Total Time:    $($totalTime.ToString('hh\:mm\:ss'))" -ForegroundColor Yellow
    
    $totalFiles = 0
    $totalSize = 0
    $totalFailed = 0
    
    if ($backupResults.Count -gt 0) {
        foreach ($result in $backupResults) {
            if ($result -and $null -ne $result.DownloadedCount) {
                $totalFiles += $result.DownloadedCount
            }
            if ($result -and $null -ne $result.TotalSizeMB) {
                $totalSize += $result.TotalSizeMB
            }
            if ($result -and $null -ne $result.FailedCount) {
                $totalFailed += $result.FailedCount
            }
        }
    }
    
    Write-Host "`n=== OVERALL DOWNLOAD SUMMARY ===" -ForegroundColor Cyan
    Write-Host "Total Files Downloaded: $totalFiles" -ForegroundColor White
    Write-Host "Total Size: $([math]::Round($totalSize, 2)) MB" -ForegroundColor White
    Write-Host "Total Failed: $totalFailed" -ForegroundColor $(if ($totalFailed -eq 0) { "Green" } else { "Red" })
    Write-Host "Backup Location: $baseDownloadPath" -ForegroundColor White
    
    Write-Host "`n=== SERVER BREAKDOWN ===" -ForegroundColor Cyan
    foreach ($result in $backupResults) {
        $serverUrl = if ($result.ReportServerUrl) { $result.ReportServerUrl } else { $result.ServerName }
        if ($result.Error) {
            Write-Host "❌ ${serverUrl}: FAILED - $($result.Error)" -ForegroundColor Red
        } else {
            Write-Host "✅ ${serverUrl}: $($result.DownloadedCount) files, $([math]::Round($result.TotalSizeMB, 2)) MB" -ForegroundColor Green
        }
    }
    
    # Check for SQL import log
    $sqlImportLogFile = Join-Path $baseDownloadPath "_SQL_Import_Log.txt"
    $sqlImportLogContent = ""
    if (Test-Path $sqlImportLogFile) {
        try {
            $sqlImportLogContent = Get-Content -Path $sqlImportLogFile -Raw -Encoding UTF8 -ErrorAction Stop
            if (-not [string]::IsNullOrWhiteSpace($sqlImportLogContent)) {
                Write-Host "✓ SQL import log found and will be included in summary" -ForegroundColor Green
            }
        }
        catch {
            Write-Host "⚠ Could not read SQL import log: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    
    # Create overall summary file
    $overallSummaryFile = Join-Path $baseDownloadPath "_Overall_Summary.txt"
    $overallSummaryContent = @"
Power BI Report Server Backup Summary
Generated: $(Get-Date)

=== OVERALL PERFORMANCE SUMMARY ===
Start Time: $startTime
End Time: $endTime
Total Time: $($totalTime.ToString('hh\:mm\:ss'))
Total Files Downloaded: $totalFiles
Total Data Downloaded: $([math]::Round($totalSize, 2)) MB
Total Failed Downloads: $totalFailed

=== SERVER BREAKDOWN ===
$(($backupResults | ForEach-Object { 
    $serverUrl = if ($_.ReportServerUrl) { $_.ReportServerUrl } else { $_.ServerName }
    if ($_.Error) {
        "❌ ${serverUrl}: FAILED - $($_.Error)"
    } else {
        "✅ ${serverUrl}: $($_.DownloadedCount) files, $([math]::Round($_.TotalSizeMB, 2)) MB"
    }
}) -join "`n")

$(if (-not [string]::IsNullOrWhiteSpace($sqlImportLogContent)) {
"=== SQL SERVER IMPORT LOG ===" + "`n" + $sqlImportLogContent + "`n"
} else {
""
})

=== CONFIGURATION ===
Backup Root: $($servers.GlobalSettings.BackupRoot)
Servers Configured: $($servers.Servers.Count)
"@

    $overallSummaryContent | Out-File -FilePath $overallSummaryFile -Encoding UTF8
    Write-Host "✓ Overall summary created: $overallSummaryFile" -ForegroundColor Green

} catch {
    $errorMessage = $_.Exception.Message
    $errorStackTrace = $_.ScriptStackTrace
    
    # In background mode, log to file; otherwise use normal error output
    if ($Background) {
        # Use direct file writing to ensure error is logged even if Write-Error override fails
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $errorLog = "[$timestamp] [FATAL ERROR] Multi-server backup failed: $errorMessage"
        if ($errorStackTrace) {
            $errorLog += "`n[$timestamp] [STACK TRACE] $errorStackTrace"
        }
        Add-Content -Path $script:BackgroundLogFile -Value $errorLog -ErrorAction SilentlyContinue
        Write-Host "FATAL ERROR: $errorMessage" -ForegroundColor Red
        Write-Host "Stack trace: $errorStackTrace" -ForegroundColor Red
    } else {
        Write-Error "Multi-server backup failed: $errorMessage"
    }
    
    exit 1
}

# ===================================================================
# USAGE EXAMPLES
# ===================================================================
<#
SECURE USAGE EXAMPLES:

1. List configured servers (shows credential status):
   .\PowerBI-Backup.ps1 -ListServers

2. Add a new server using GUI dialog:
   .\PowerBI-Backup.ps1 -Configuration

3. Add a new server via command line:
   Add-PBIServer -ServerName "Production" -ReportServerUri "https://prod.company.com/power_bi"

4. Backup all servers:
   .\PowerBI-Backup.ps1

5. Backup specific server:
   .\PowerBI-Backup.ps1 -ServerName "Production"

6. Remove a server (removes both config and credentials):
   Remove-PBIServer -ServerName "OldServer"

7. Use custom config path:
   .\PowerBI-Backup.ps1 -ConfigPath "C:\Custom\config.xml"

SECURITY FEATURES:
- No hardcoded server URIs in default configuration
- Credentials stored in Windows Credential Manager (encrypted)
- Fallback to XML files for backward compatibility
- Server URIs stored separately from credentials
- Easy credential management with Remove-PBIServer

SMART CREDENTIAL HANDLING:
- Automatic credential retry (up to 3 attempts)
- Real-time credential validation
- Automatic credential refresh on failure
- Option to save new credentials during backup
- Graceful handling of expired/changed credentials

REQUIREMENTS:
- Windows Credential Manager (for secure credential storage)
- PowerShell 5.1+ (for Get-StoredCredential/Set-StoredCredential)
- Windows Forms (for GUI dialogs)
#>
