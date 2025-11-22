# ===================================================================
# Power BI Connection Strings Extractor & SQL Importer
# Extracts connection strings from all configured Power BI servers
# and imports them directly to SQL Server
# Uses secure shared credentials from PowerBI-Backup.ps1 configuration
# ===================================================================
param(
    [string]$ConfigPath = "",
    [string]$ServerName = "",
    [string]$SqlServerName = "",
    [string]$SqlDatabaseName = "",
    [string]$SqlSchemaName = "",
    [string]$SqlTableName = "",
    [switch]$UseSqlServerAuth,
    [string]$SqlUsername = "",
    [string]$SqlPassword = "",
    [switch]$Show,
    [switch]$TrackAccessStatus,
    [switch]$LoadFunctionsOnly,
    [switch]$Background
)

# ===================================================================
# LOAD MODULES
# ===================================================================
$SCRIPT_DIR = if ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }

# Load PowerBI-Common module
$commonModulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Common\PowerBI-Common.psm1"
if (Test-Path $commonModulePath) {
    Import-Module $commonModulePath -Force -Global -ErrorAction Stop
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

# Load PowerBI-ConnectionStrings module
$modulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-ConnectionStrings\PowerBI-ConnectionStrings.psd1"
if (Test-Path $modulePath) {
    Import-Module $modulePath -Force -Global -ErrorAction Stop
    Write-Verbose "PowerBI-ConnectionStrings module loaded successfully"
} else {
    Write-Error "PowerBI-ConnectionStrings module not found at: $modulePath"
    exit 1
}

# ===================================================================
# CONFIG PATH PERSISTENCE (using PowerBI-Common module functions)
# ===================================================================
# Get-LastUsedConfigPath is now in PowerBI-Common module

# If ConfigPath not provided, try to load last used path, otherwise use default from .env
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $lastUsedPath = Get-LastUsedConfigPath
    if ($lastUsedPath) {
        $ConfigPath = $lastUsedPath
    } else {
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

# Save last used config path
if (-not [string]::IsNullOrWhiteSpace($ConfigPath)) {
    Save-LastUsedConfigPath -ConfigPath $ConfigPath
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
    $logFile = Join-Path $logDir "ConnectionStrings_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
    
    # Override Write-Host to write to log file instead
    function Write-Host {
        param(
            [object]$Object,
            [ConsoleColor]$ForegroundColor = [ConsoleColor]::White,
            [ConsoleColor]$BackgroundColor = [ConsoleColor]::Black,
            [switch]$NoNewline
        )
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $logMessage = "[$timestamp] $Object"
        Add-Content -Path $logFile -Value $logMessage -ErrorAction SilentlyContinue
    }
    
    # Override Write-Error and Write-Warning to also log to file
    function Write-Error {
        param([object]$Message, [string]$Category, [string]$ErrorId, [string]$TargetObject, [string]$RecommendedAction, [string]$CategoryActivity, [string]$CategoryReason, [string]$CategoryTargetName, [string]$CategoryTargetType, [string]$Exception)
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $errorMessage = if ($Message) { $Message.ToString() } else { $_.Exception.Message }
        $logMessage = "[$timestamp] [ERROR] $errorMessage"
        Add-Content -Path $logFile -Value $logMessage -ErrorAction SilentlyContinue
    }
    
    function Write-Warning {
        param([string]$Message)
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $logMessage = "[$timestamp] [WARNING] $Message"
        Add-Content -Path $logFile -Value $logMessage -ErrorAction SilentlyContinue
    }
    
    # Prevent GUI dialogs from showing in background mode
    if ($Show) {
        Write-Host "WARNING: -Show parameter ignored in -Background mode. Running silently." -ForegroundColor Yellow
        $Show = $false
    }
}

# ===================================================================
# FUNCTIONS
# ===================================================================
# All functions are now in Modules/PowerBI-ConnectionStrings/PowerBI-ConnectionStrings.psm1
# ===================================================================

# ===================================================================
# MAIN EXECUTION
# ===================================================================

# Handle load functions only command (for dot-sourcing)
if ($LoadFunctionsOnly) {
    return
}

try {
    Write-Host "=== POWER BI CONNECTION STRINGS EXTRACTOR ===" -ForegroundColor Green
    Write-Host "Start Time: $(Get-Date)" -ForegroundColor Yellow
    
    # Load configuration
    if (-not (Test-Path $ConfigPath)) {
        Write-Host "`n✗ Configuration file not found: $ConfigPath" -ForegroundColor Red
        Write-Host "Please run PowerBI-Backup.ps1 -Configuration first to set up servers." -ForegroundColor Yellow
        exit 1
    }
    
    $servers = Import-Clixml -Path $ConfigPath
    
    if (-not $servers -or -not $servers.Servers -or $servers.Servers.Count -eq 0) {
        Write-Host "`n✗ No servers configured in: $ConfigPath" -ForegroundColor Red
        Write-Host "Please add servers using PowerBI-Backup.ps1 -Configuration" -ForegroundColor Yellow
        exit 1
    }
    
    # Filter servers - handle both single and comma-separated server names
    $validServers = $servers.Servers | Where-Object { $_ -and $_.Name -and ( $_.ReportServerUrl -or $_.ReportServerUri ) }
    
    # Load saved SQL Server configuration if not provided via command line
    if ([string]::IsNullOrWhiteSpace($SqlServerName) -or [string]::IsNullOrWhiteSpace($SqlDatabaseName) -or [string]::IsNullOrWhiteSpace($SqlTableName)) {
        $savedSqlConfig = Get-SqlServerConfig
        if ($savedSqlConfig) {
            if ([string]::IsNullOrWhiteSpace($SqlServerName) -and $savedSqlConfig.SqlServerName) {
                $SqlServerName = $savedSqlConfig.SqlServerName
            }
            if ([string]::IsNullOrWhiteSpace($SqlDatabaseName) -and $savedSqlConfig.SqlDatabaseName) {
                $SqlDatabaseName = $savedSqlConfig.SqlDatabaseName
            }
            if ([string]::IsNullOrWhiteSpace($SqlSchemaName) -and $savedSqlConfig.SqlSchemaName) {
                $SqlSchemaName = $savedSqlConfig.SqlSchemaName
            }
            if ([string]::IsNullOrWhiteSpace($SqlTableName) -and $savedSqlConfig.SqlTableName) {
                $SqlTableName = $savedSqlConfig.SqlTableName
            }
            if (-not $UseSqlServerAuth -and $savedSqlConfig.UseSqlServerAuth) {
                $UseSqlServerAuth = $savedSqlConfig.UseSqlServerAuth
            }
            if ([string]::IsNullOrWhiteSpace($SqlUsername) -and $savedSqlConfig.SqlUsername) {
                $SqlUsername = $savedSqlConfig.SqlUsername
            }
            if ([string]::IsNullOrWhiteSpace($SqlPassword) -and $savedSqlConfig.SqlPassword) {
                $SqlPassword = $savedSqlConfig.SqlPassword
            }
        }
    }
    
    # Schema name must be provided
    if ([string]::IsNullOrWhiteSpace($SqlSchemaName)) {
        Write-Error "SqlSchemaName is required. Please provide a schema name."
        return
    }
    
    # Show GUI if requested (do this before processing to get selections)
    $selectedServerNames = $null
    if ($Show) {
        $guiResult = Show-ConnectionStringsGUI -ConfigPath $ConfigPath -ServerName $ServerName
        if ($null -eq $guiResult -or $guiResult.Cancelled) {
            Write-Host "Operation cancelled by user." -ForegroundColor Yellow
            return
        }
        # Use values from GUI
        $selectedServerNames = $guiResult.ServerName
        $TrackAccessStatus = $guiResult.TrackAccessStatus
        $SqlServerName = $guiResult.SqlServerName
        $SqlDatabaseName = $guiResult.SqlDatabaseName
        $SqlSchemaName = $guiResult.SqlSchemaName
        $SqlTableName = $guiResult.SqlTableName
        $UseSqlServerAuth = $guiResult.UseSqlServerAuth
        $SqlUsername = $guiResult.SqlUsername
        $SqlPassword = $guiResult.SqlPassword
    }
    
    # Handle multiple server selection (comma-separated) - from GUI or command line
    $serverNameToUse = if ($null -ne $selectedServerNames) { $selectedServerNames } else { $ServerName }
    if (-not [string]::IsNullOrWhiteSpace($serverNameToUse)) {
        $serverNameArray = $serverNameToUse -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }
        if ($serverNameArray.Count -gt 0) {
            $serversToProcess = $validServers | Where-Object { $serverNameArray -contains $_.Name }
        } else {
            $serversToProcess = $validServers
        }
    } else {
        $serversToProcess = $validServers
    }
    
    if ($serversToProcess.Count -eq 0) {
        Write-Host "`n✗ No valid servers found to process" -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($serverNameToUse)) {
            Write-Host "Selected server(s) not found. Available servers:" -ForegroundColor Yellow
            $validServers | ForEach-Object { Write-Host "  - $($_.Name)" -ForegroundColor Gray }
        }
        exit 1
    }
    
    Write-Host "`n=== PROCESSING $($serversToProcess.Count) SERVER(S) ===" -ForegroundColor Cyan
    if (-not [string]::IsNullOrWhiteSpace($serverNameToUse)) {
        Write-Host "Filter: $serverNameToUse" -ForegroundColor Gray
    } else {
        Write-Host "Processing all configured servers" -ForegroundColor Gray
    }
    Write-Host ""
    
    # TEST SQL SERVER CONNECTION FIRST (before extracting data)
    if (-not [string]::IsNullOrWhiteSpace($SqlServerName) -and 
        -not [string]::IsNullOrWhiteSpace($SqlDatabaseName) -and 
        -not [string]::IsNullOrWhiteSpace($SqlTableName)) {
        
        Write-Host "=== STEP 1: VERIFY SQL SERVER ACCESS ===" -ForegroundColor Magenta
        
        $sqlTestParams = @{
            SqlServerName = $SqlServerName
            DatabaseName = $SqlDatabaseName
            TableName = $SqlTableName
            SchemaName = $SqlSchemaName
            ShowMessageBox = $false
        }
        
        if ($UseSqlServerAuth) {
            $sqlTestParams.UseSqlServerAuth = $true
            $sqlTestParams.SqlUsername = $SqlUsername
            $sqlTestParams.SqlPassword = $SqlPassword
        }
        
        $sqlTestPassed = Test-SqlServerConnection @sqlTestParams
        
        if (-not $sqlTestPassed) {
            Write-Host "" -ForegroundColor Red
            Write-Host "════════════════════════════════════════════════════════════" -ForegroundColor Red
            Write-Host "  OPERATION CANCELLED" -ForegroundColor Red
            Write-Host "════════════════════════════════════════════════════════════" -ForegroundColor Red
            Write-Host "  SQL Server connection test failed." -ForegroundColor Red
            Write-Host "  Please fix the SQL Server issues above before continuing." -ForegroundColor Red
            Write-Host "  NO DATA was extracted from Power BI servers." -ForegroundColor Yellow
            Write-Host "════════════════════════════════════════════════════════════" -ForegroundColor Red
            exit 1
        }
        
        Write-Host "" -ForegroundColor Green
        Write-Host "=== STEP 2: EXTRACT CONNECTION STRINGS FROM POWER BI ===" -ForegroundColor Magenta
    }
    
    # Extract connection strings from all servers
    $allResults = @()
    $allAccessStatus = @{
        Accessible = @()
        NotAccessible = @()
        ErrorDetails = @()
    }
    
    foreach ($server in $serversToProcess) {
        $serverResult = Get-ConnectionStringsFromServer -Server $server -ConfigPath $ConfigPath -TrackAccessStatus:$TrackAccessStatus
        if ($serverResult.Results) {
            $allResults += $serverResult.Results
        }
        if ($serverResult.AccessStatus) {
            $allAccessStatus.Accessible += $serverResult.AccessStatus.Accessible
            $allAccessStatus.NotAccessible += $serverResult.AccessStatus.NotAccessible
            $allAccessStatus.ErrorDetails += $serverResult.AccessStatus.ErrorDetails
        }
    }
    
    # Show access status summary if tracking enabled
    if ($TrackAccessStatus -and ($allAccessStatus.Accessible.Count -gt 0 -or $allAccessStatus.NotAccessible.Count -gt 0)) {
        Write-Host "`n=== OVERALL ACCESS STATUS SUMMARY ===" -ForegroundColor Cyan
        Write-Host "Total Accessible Reports: $($allAccessStatus.Accessible.Count)" -ForegroundColor Green
        Write-Host "Total Not Accessible Reports: $($allAccessStatus.NotAccessible.Count)" -ForegroundColor $(if ($allAccessStatus.NotAccessible.Count -gt 0) { "Red" } else { "Green" })
        
        if ($allAccessStatus.NotAccessible.Count -gt 0) {
            Write-Host "`nNot Accessible Reports:" -ForegroundColor Yellow
            $allAccessStatus.NotAccessible | ForEach-Object {
                Write-Host "  ✗ $($_.ReportType): $($_.ReportPath)/$($_.ReportName) - $($_.Status)" -ForegroundColor Red
                if ($_.ErrorMessage) {
                    Write-Host "    Error: $($_.ErrorMessage)" -ForegroundColor Gray
                }
            }
        }
    }
    
    # Process and import results to SQL Server
    if ($allResults.Count -gt 0) {
        Write-Host "`n=== PROCESSING RESULTS ===" -ForegroundColor Yellow
        Write-Host "✓ Connection strings extracted successfully!" -ForegroundColor Green
        Write-Host "  Total records: $($allResults.Count)" -ForegroundColor White
        
        # Summary by server
        Write-Host "`n=== SUMMARY BY SERVER ===" -ForegroundColor Cyan
        $serverSummary = $allResults | Group-Object ReportServerName | ForEach-Object {
            [PSCustomObject]@{
                ReportServerName = $_.Name
                RecordCount = $_.Count
            }
        }
        $serverSummary | Format-Table -AutoSize | Out-String | Write-Host
        
        # Import to SQL Server if configured
        if (-not [string]::IsNullOrWhiteSpace($SqlServerName) -and 
            -not [string]::IsNullOrWhiteSpace($SqlDatabaseName) -and 
            -not [string]::IsNullOrWhiteSpace($SqlTableName)) {
            
            Write-Host "`n=== SQL SERVER IMPORT ===" -ForegroundColor Cyan
            
            $sqlImportParams = @{
                Data = $allResults
                SqlServerName = $SqlServerName
                DatabaseName = $SqlDatabaseName
                TableName = $SqlTableName
                SchemaName = $SqlSchemaName
            }
            
            if ($UseSqlServerAuth) {
                if (-not [string]::IsNullOrWhiteSpace($SqlUsername) -and -not [string]::IsNullOrWhiteSpace($SqlPassword)) {
                    $sqlImportParams.UseSqlServerAuth = $true
                    $sqlImportParams.SqlUsername = $SqlUsername
                    $sqlImportParams.SqlPassword = $SqlPassword
                } else {
                    Write-Host "⚠ SQL Server authentication selected but credentials not provided. Skipping SQL import." -ForegroundColor Yellow
                }
            }
            
            try {
                $sqlImported = Import-ConnectionStringsToSql @sqlImportParams
                if ($sqlImported.Success) {
                    Write-Host "✓ Data successfully imported to SQL Server" -ForegroundColor Green
                    # Log SQL import to backup directory
                    Write-SqlImportLog -ConfigPath $ConfigPath -SqlServerName $SqlServerName -DatabaseName $SqlDatabaseName -TableName $SqlTableName -SchemaName $SqlSchemaName -RecordsImported $sqlImported.RecordsImported -Success $true
                } else {
                    Write-Host "⚠ SQL Server import completed with warnings" -ForegroundColor Yellow
                    # Log failed import
                    Write-SqlImportLog -ConfigPath $ConfigPath -SqlServerName $SqlServerName -DatabaseName $SqlDatabaseName -TableName $SqlTableName -SchemaName $SqlSchemaName -RecordsImported $sqlImported.RecordsImported -Success $false -ErrorMessage $sqlImported.ErrorMessage
                }
            }
            catch {
                Write-Host "✗ SQL Server import failed: $($_.Exception.Message)" -ForegroundColor Red
                # Log failed import
                Write-SqlImportLog -ConfigPath $ConfigPath -SqlServerName $SqlServerName -DatabaseName $SqlDatabaseName -TableName $SqlTableName -SchemaName $SqlSchemaName -RecordsImported 0 -Success $false -ErrorMessage $_.Exception.Message
            }
        } else {
            Write-Host "`n⚠ WARNING: SQL Server not configured!" -ForegroundColor Yellow
            Write-Host "Please provide SQL Server details to import data." -ForegroundColor Yellow
        }
        
    } else {
        Write-Host "`n⚠ No connection strings found to process" -ForegroundColor Yellow
        Write-Host "The servers may not have any reports with data sources, or there may be permission issues." -ForegroundColor Gray
    }
    
    # Check access percentage and show warning if below 50%
    $accessPercentage = $null
    if (Test-Path $ConfigPath) {
        try {
            $config = Import-Clixml -Path $ConfigPath
            if ($config -and $config.GlobalSettings -and $config.GlobalSettings.ReportAccessSummary) {
                $accessSummary = $config.GlobalSettings.ReportAccessSummary
                $totalReports = $accessSummary.TotalPBIX + $accessSummary.TotalRDL
                $accessibleReports = $accessSummary.AccessiblePBIX + $accessSummary.AccessibleRDL
                if ($totalReports -gt 0) {
                    $accessPercentage = [Math]::Round(($accessibleReports / $totalReports) * 100, 1)
                }
            }
        } catch {}
    }
    
    Write-Host "`n=== EXTRACTION COMPLETED ===" -ForegroundColor Green
    Write-Host "End Time: $(Get-Date)" -ForegroundColor Yellow
    
    # Show warning if access percentage is below 50%
    if ($null -ne $accessPercentage -and $accessPercentage -lt 50) {
        Write-Host ""
        Write-Host "═══════════════════════════════════════════════════════" -ForegroundColor Red
        Write-Host "⚠ WARNING ⚠" -ForegroundColor Red
        Write-Host "═══════════════════════════════════════════════════════" -ForegroundColor Red
        Write-Host "Your current credential has access to only $accessPercentage% of the reports." -ForegroundColor Red
        Write-Host "It is better to change your user credential to improve access coverage." -ForegroundColor Red
        Write-Host "═══════════════════════════════════════════════════════" -ForegroundColor Red
        Write-Host ""
        
        # Always show message box warning (works even if console closes)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            $warningMessage = "⚠ WARNING ⚠`n`n" +
                            "Your current credential has access to only $accessPercentage% of the reports.`n`n" +
                            "It is better to change your user credential to improve access coverage."
            [System.Windows.Forms.MessageBox]::Show(
                $warningMessage,
                "Low Access Warning",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
        } catch {
            # If MessageBox fails, at least the console output is there
            Write-Host "Press any key to continue..." -ForegroundColor Yellow
            $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        }
    }
}
catch {
    Write-Error "Connection strings extraction failed: $_"
    exit 1
}
