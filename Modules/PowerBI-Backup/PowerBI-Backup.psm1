# ===================================================================
# PowerBI-Backup Module
# Extracted from PowerBI-Backup.ps1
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

function Initialize-ServerConfig {
    param(
        [string]$ConfigPath,
        [switch]$Silent
    )
    
    $configDir = Split-Path $ConfigPath -Parent
    if (-not (Test-Path $configDir)) {
        New-Item -ItemType Directory -Path $configDir -Force | Out-Null
        if (-not $Silent) { Write-Host "Configuration directory created: $configDir" -ForegroundColor Green }
    }
    
    if (-not (Test-Path $ConfigPath)) {
        # Check if we're in background mode (don't prompt for credentials)
        $isBackgroundMode = $false
        try {
            $isBackgroundMode = (Get-Variable -Name "Background" -Scope "Script" -ErrorAction Stop).Value
        } catch {
            if (Test-Path variable:script:BackgroundLogFile) {
                $isBackgroundMode = $true
            }
        }
        
        if (-not $Silent -and -not $isBackgroundMode) {
            Write-Host "=== FIRST-TIME SETUP ===" -ForegroundColor Yellow
            Write-Host "Setting up multi-server Power BI backup configuration" -ForegroundColor Cyan
        }
        
        # Default server configuration (no hardcoded servers)
        $servers = @{
            Servers = @()
            GlobalSettings = @{
                BackupRoot = ""
                ConfigVersion = "2.2"
                LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                SecurityNote = "Server URIs and shared credentials are stored separately for security"
                SharedCredentials = @{
                    UserName = ""
                    IsConfigured = $false
                    LastUpdated = ""
                }
            }
        }
        
        # Save configuration
        $servers | Export-Clixml -Path $ConfigPath
        if (-not $Silent -and -not $isBackgroundMode) { 
            Write-Host "? Default configuration created: $ConfigPath" -ForegroundColor Green 
        }
        
        # Only prompt for credentials if not in background mode and not silent
        if (-not $Silent -and -not $isBackgroundMode) {
            Write-Host "`n=== FIRST-TIME SETUP: SHARED CREDENTIALS ===" -ForegroundColor Yellow
            Write-Host "This script uses shared credentials for ALL Power BI servers" -ForegroundColor Cyan
            Write-Host "Please enter credentials that have access to all your Power BI servers" -ForegroundColor Gray
            
            try {
                $credential = Get-SharedCredential -ConfigPath $ConfigPath
                if ($credential) {
                    Write-Host "? Shared credentials configured successfully" -ForegroundColor Green
                    Write-Host "? You can now add servers using: Add-PBIServer" -ForegroundColor Yellow
                }
            }
            catch {
                Write-Host "? Shared credentials setup was cancelled" -ForegroundColor Yellow
                Write-Host "You can set up credentials later by running the script again" -ForegroundColor Gray
            }
        }
        
        return $servers
    }
    else {
        $servers = Import-Clixml -Path $ConfigPath
        if (-not $Silent) { Write-Host "? Configuration loaded from: $ConfigPath" -ForegroundColor Green }
        
        
        # Migrate old configuration to new shared credential structure
        if (-not $servers.GlobalSettings.ContainsKey("SharedCredentials")) {
            $servers.GlobalSettings.SharedCredentials = @{
                UserName = ""
                IsConfigured = $false
                LastUpdated = ""
            }
            $servers.GlobalSettings.ConfigVersion = "2.2"
            $servers.GlobalSettings.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            $servers | Export-Clixml -Path $ConfigPath
            if (-not $Silent) { Write-Host "? Configuration migrated to shared credential structure" -ForegroundColor Yellow }
        }
        
        return $servers
    }
}

function Test-ServerCredentials {
    param(
        [string]$ReportServerUrl,
        [PSCredential]$Credential,
        [switch]$Verbose
    )
    
    try {
        $testUri = "$ReportServerUrl/api/v2.0/CatalogItems"
        $headers = @{"Accept" = "application/json"}
        
        if ($Verbose) {
            Write-Host "  Testing URI: $testUri" -ForegroundColor Gray
        }
        
        Invoke-RestMethodWithRetry -Uri $testUri -Credential $Credential -Headers $headers | Out-Null
        return $true
    }
    catch {
        if ($Verbose) {
            Write-Host "  Authentication test failed: $($_.Exception.Message)" -ForegroundColor Yellow
        }
        return $false
    }
}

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
                Write-Host "? Using stored shared credentials" -ForegroundColor Green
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
                        Write-Host "? Using local shared credential file" -ForegroundColor Yellow
                        return $credential
                    }
                }
                catch {
                    Write-Host "? Could not read local shared credential file" -ForegroundColor Yellow
                }
            }
            # Backward compatibility: legacy file next to config
            $legacyCredFile = Join-Path (Split-Path $ConfigPath -Parent) "shared.cred.xml"
            if (Test-Path $legacyCredFile) {
                try {
                    $credential = Import-Clixml -Path $legacyCredFile
                    if ($credential -and ($credential -is [System.Management.Automation.PSCredential])) {
                        Write-Host "? Using legacy shared credential file (next to config)" -ForegroundColor Yellow
                        return $credential
                    }
                }
                catch {
                    Write-Host "? Could not read legacy shared credential file" -ForegroundColor Yellow
                }
            }
        }
    }
    
    # In background mode, cannot prompt for credentials - must exit with error
    # Check if Background parameter is set (check both script scope and parent scope)
    $isBackground = $false
    try {
        # Try script scope first (where parameter is defined)
        $bgVar = Get-Variable -Name "Background" -Scope "Script" -ErrorAction Stop
        $isBackground = $bgVar.Value
    } catch {
        # Try to get from parent scope or check if it exists as a parameter
        try {
            $isBackground = (Get-Variable -Name "Background" -ErrorAction Stop).Value
        } catch {
            # If still not found, check if BackgroundLogFile exists (indicates background mode is active)
            if (Test-Path variable:script:BackgroundLogFile) {
                $isBackground = $true
            }
        }
    }
    
    if ($isBackground) {
        Write-Host "ERROR: Shared credentials not found and cannot prompt in background mode." -ForegroundColor Red
        Write-Host "Please run the script without -Background to configure credentials first:" -ForegroundColor Yellow
        Write-Host "  .\PowerBI-Backup.ps1 -Configuration" -ForegroundColor Cyan
        Write-Host "Or use PowerBI-Launcher.ps1 to manage credentials." -ForegroundColor Cyan
        throw "Shared credentials required but not available in background mode. Cannot prompt for credentials."
    }
    
    Write-Host "`n=== SHARED CREDENTIALS REQUIRED ===" -ForegroundColor Yellow
    Write-Host "These credentials will be used for ALL configured Power BI servers" -ForegroundColor Cyan
    Write-Host "Make sure the account has access to all servers you want to backup" -ForegroundColor Gray
    
    $credential = Get-Credential -Message "Enter shared credentials for all Power BI servers"
    if (-not $credential) {
        throw "No shared credentials provided. Setup aborted."
    }
    
    try {
        $setCmd = Get-Command -Name Set-StoredCredential -ErrorAction SilentlyContinue
        $newCmd = Get-Command -Name New-StoredCredential -ErrorAction SilentlyContinue

        if ($setCmd) {
            Set-StoredCredential -Target $credentialTarget -Credential $credential -Persist LocalMachine
            Write-Host "? Shared credentials saved to Windows Credential Manager (LocalMachine)" -ForegroundColor Green
        }
        elseif ($newCmd) {
            $net = $credential.GetNetworkCredential()
            New-StoredCredential -Target $credentialTarget -UserName $net.UserName -Password $net.Password -Persist LocalMachine | Out-Null
            Write-Host "? Shared credentials saved to Windows Credential Manager (LocalMachine)" -ForegroundColor Green
        }
        else {
            throw "CredentialManager module not available (no Set-/New-StoredCredential)"
        }

        $servers = Import-Clixml -Path $ConfigPath
        $servers.GlobalSettings.SharedCredentials.UserName = $credential.UserName
        $servers.GlobalSettings.SharedCredentials.IsConfigured = $true
        $servers.GlobalSettings.SharedCredentials.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        $servers.GlobalSettings.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        $servers | Export-Clixml -Path $ConfigPath
        
        # Calculate and save report access summary after credentials are saved
        try {
            $connectionScriptPath = if ($PSCommandPath) { 
                Join-Path (Split-Path -Parent $PSCommandPath) "PowerBI-ConnectionStrings.ps1"
            } else {
                "PowerBI-ConnectionStrings.ps1"
            }
            if (Test-Path $connectionScriptPath) {
                Write-Host "`n=== Calculating Report Access Summary ===" -ForegroundColor Cyan
                # Dot-source to get the functions
                . $connectionScriptPath -LoadFunctionsOnly
                
                # Calculate summary
                $summary = Get-ReportAccessSummary -ConfigPath $ConfigPath
                if ($summary) {
                    Save-ReportAccessSummary -ConfigPath $ConfigPath -Summary $summary
                }
            }
        } catch {
            Write-Host "  ? Could not calculate report access summary: $($_.Exception.Message)" -ForegroundColor Yellow
        }

        return $credential
    }
    catch {
        # Try Enterprise scope with either available cmdlet, then fall back to XML
        try {
            $setCmd = Get-Command -Name Set-StoredCredential -ErrorAction SilentlyContinue
            $newCmd = Get-Command -Name New-StoredCredential -ErrorAction SilentlyContinue

            if ($setCmd) {
                Set-StoredCredential -Target $credentialTarget -Credential $credential -Persist Enterprise
                Write-Host "? Shared credentials saved to Windows Credential Manager (Enterprise)" -ForegroundColor Green
            }
            elseif ($newCmd) {
                $net = $credential.GetNetworkCredential()
                New-StoredCredential -Target $credentialTarget -UserName $net.UserName -Password $net.Password -Persist Enterprise | Out-Null
                Write-Host "? Shared credentials saved to Windows Credential Manager (Enterprise)" -ForegroundColor Green
            }
            else {
                throw "CredentialManager module not available (no Set-/New-StoredCredential)"
            }

            $servers = Import-Clixml -Path $ConfigPath
            $servers.GlobalSettings.SharedCredentials.UserName = $credential.UserName
            $servers.GlobalSettings.SharedCredentials.IsConfigured = $true
            $servers.GlobalSettings.SharedCredentials.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            $servers.GlobalSettings.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            $servers | Export-Clixml -Path $ConfigPath
            
            # Calculate and save report access summary after credentials are saved
            try {
                $connectionScriptPath = if ($PSCommandPath) { 
                    Join-Path (Split-Path -Parent $PSCommandPath) "PowerBI-ConnectionStrings.ps1"
                } else {
                    "PowerBI-ConnectionStrings.ps1"
                }
                if (Test-Path $connectionScriptPath) {
                    Write-Host "`n=== Calculating Report Access Summary ===" -ForegroundColor Cyan
                    # Dot-source to get the functions
                    . $connectionScriptPath -LoadFunctionsOnly
                    
                    # Calculate summary
                    $summary = Get-ReportAccessSummary -ConfigPath $ConfigPath
                    if ($summary) {
                        Save-ReportAccessSummary -ConfigPath $ConfigPath -Summary $summary
                    }
                }
            } catch {
                Write-Host "  ? Could not calculate report access summary: $($_.Exception.Message)" -ForegroundColor Yellow
            }

            return $credential
        }
        catch {
            Write-Host "? Windows Credential Manager not available, using XML file (less secure)" -ForegroundColor Yellow
            $localCredDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
            if (-not (Test-Path $localCredDir)) { New-Item -ItemType Directory -Path $localCredDir -Force | Out-Null }
            $credFile = Join-Path $localCredDir "shared.cred.xml"
            $credential | Export-Clixml -Path $credFile

            $servers = Import-Clixml -Path $ConfigPath
            $servers.GlobalSettings.SharedCredentials.UserName = $credential.UserName
            $servers.GlobalSettings.SharedCredentials.IsConfigured = $true
            $servers.GlobalSettings.SharedCredentials.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            $servers.GlobalSettings.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            $servers | Export-Clixml -Path $ConfigPath
            
            # Calculate and save report access summary after credentials are saved
            try {
                $connectionScriptPath = if ($PSCommandPath) { 
                    Join-Path (Split-Path -Parent $PSCommandPath) "PowerBI-ConnectionStrings.ps1"
                } else {
                    "PowerBI-ConnectionStrings.ps1"
                }
                if (Test-Path $connectionScriptPath) {
                    Write-Host "`n=== Calculating Report Access Summary ===" -ForegroundColor Cyan
                    # Dot-source to get the functions
                    . $connectionScriptPath -LoadFunctionsOnly
                    
                    # Calculate summary
                    $summary = Get-ReportAccessSummary -ConfigPath $ConfigPath
                    if ($summary) {
                        Save-ReportAccessSummary -ConfigPath $ConfigPath -Summary $summary
                    }
                }
            } catch {
                Write-Host "  ? Could not calculate report access summary: $($_.Exception.Message)" -ForegroundColor Yellow
            }

            Write-Host "? Shared credentials saved to LOCAL XML file: $credFile" -ForegroundColor Yellow
            return $credential
        }
    }
}

function Get-ServerCredential {
    param(
        [string]$ServerName, 
        [string]$ConfigPath,
        [string]$ReportServerUrl = "",
        [switch]$AllowRetry
    )
    
    # Use shared credentials for all servers
    try {
        $credential = Get-SharedCredential -ConfigPath $ConfigPath
        if ($credential) {
            # Test the shared credentials if we have a server URI
            if ($ReportServerUrl) {
                if (Test-ServerCredentials -ReportServerUrl $ReportServerUrl -Credential $credential -Verbose) {
                    Write-Host "? Shared credentials validated for server: $ServerName" -ForegroundColor Green
                    return $credential
                } else {
                    Write-Host "? Shared credentials failed authentication test for server: $ServerName" -ForegroundColor Yellow
                    Write-Host "The shared account may not have access to this server" -ForegroundColor Yellow
                    
                    if ($AllowRetry) {
                        Write-Host "Attempting to refresh shared credentials..." -ForegroundColor Cyan
                        $credential = Get-SharedCredential -ConfigPath $ConfigPath -ForceRefresh
                        if ($credential -and (Test-ServerCredentials -ReportServerUrl $ReportServerUrl -Credential $credential -Verbose)) {
                            Write-Host "? New shared credentials validated for server: $ServerName" -ForegroundColor Green
                            return $credential
                        }
                    }
                    
                    throw "Shared credentials do not have access to server '$ServerName'. Please ensure the shared account has access to all configured servers."
                }
            } else {
                # No server URI to test against, just return the credential
                Write-Host "? Using shared credentials for server: $ServerName (not tested - no server URI available)" -ForegroundColor Yellow
                return $credential
            }
        }
    }
    catch {
        Write-Error "Failed to obtain shared credentials: $($_.Exception.Message)"
        throw
    }
}

function Add-PBIServer {
    param(
        [string]$ServerName,
        [string]$ReportServerUrl,
        [string]$BackupRoot = "",
        [string]$ConfigPath = "",
        [string]$SourceServerName = ""
    )
    
    # Use default from .env if ConfigPath not provided
    if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
        $ConfigPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
        if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
            throw "DEFAULT_CONFIG_PATH is not set in .env file. Please create a .env file based on .env.example and set DEFAULT_CONFIG_PATH."
        }
    }
    
    Write-Host "=== ADDING NEW POWER BI SERVER ===" -ForegroundColor Yellow
    Write-Host "Server Name: $ServerName" -ForegroundColor Cyan
    Write-Host "Report Server URL: $ReportServerUrl" -ForegroundColor Cyan
    Write-Host "Backup Root: $BackupRoot" -ForegroundColor Cyan
    
    # Guard against empty or invalid inputs to avoid corrupt config entries
    if ([string]::IsNullOrWhiteSpace($ServerName) -or [string]::IsNullOrWhiteSpace($ReportServerUrl)) {
        Write-Host "? Server Name and Report Server URL are required. Skipping add." -ForegroundColor Yellow
        return
    }

    # Try to reuse credentials from existing server if specified
    $credential = $null
    if ($SourceServerName) {
        # Validate that the source server exists in configuration
        $sourceServer = $servers.Servers | Where-Object { $_.Name -eq $SourceServerName }
        if (-not $sourceServer) {
            Write-Host "? Source server '$SourceServerName' not found in configuration" -ForegroundColor Yellow
            Write-Host "Available servers: $($servers.Servers.Name -join ', ')" -ForegroundColor Gray
        } else {
            Write-Host "Attempting to reuse credentials from: $SourceServerName" -ForegroundColor Yellow
            try {
                $credential = Get-ServerCredential -ServerName $SourceServerName -ConfigPath $ConfigPath -ReportServerUrl $ReportServerUrl -AllowRetry:$false
                if ($credential) {
                    Write-Host "? Successfully reused credentials from $SourceServerName" -ForegroundColor Green
                }
            }
            catch {
                Write-Host "? Could not reuse credentials from $SourceServerName`: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
    }
    
    # If no credentials reused, use shared credentials
    if (-not $credential) {
        try {
            $credential = Get-SharedCredential -ConfigPath $ConfigPath
            if ($credential) {
                Write-Host "? Using shared credentials for server: $ServerName" -ForegroundColor Green
            }
        }
        catch {
            Write-Host "? Could not get shared credentials: $($_.Exception.Message)" -ForegroundColor Yellow
            Write-Host "Please run the main script first to set up shared credentials" -ForegroundColor Yellow
            throw "No shared credentials available. Please run the main script first to set up shared credentials."
        }
    }
    
    # Load existing configuration
    $servers = if (Test-Path $ConfigPath) { Import-Clixml -Path $ConfigPath } else { @{ Servers = @(); GlobalSettings = @{} } }
    
    # If this is the first server and BackupRoot is not set globally, set it from this server
    if ($servers.Servers.Count -eq 0 -and [string]::IsNullOrEmpty($servers.GlobalSettings.BackupRoot)) {
        if (-not [string]::IsNullOrEmpty($BackupRoot)) {
            $servers.GlobalSettings.BackupRoot = $BackupRoot
            Write-Host "? Setting global backup root to: $BackupRoot" -ForegroundColor Green
        } else {
            throw "Backup Root Path is required when adding the first server. Please provide a valid folder path."
        }
    }
    
    # Check if server already exists
    $existingServer = $servers.Servers | Where-Object { $_.Name -eq $ServerName }
    if ($existingServer) {
        Write-Host "Server '$ServerName' already exists. Updating..." -ForegroundColor Yellow
        $existingServer.ReportServerUrl = $ReportServerUrl
        $existingServer.ReportServerUri = $ReportServerUrl
        $existingServer.BackupRoot = $BackupRoot
        $existingServer.UserName = $credential.UserName
        $existingServer.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    }
    else {
        # Add new server
        $newServer = [PSCustomObject]@{
            Name = $ServerName
            ReportServerUrl = $ReportServerUrl
            ReportServerUri = $ReportServerUrl
            BackupRoot = $BackupRoot
            UserName = $credential.UserName
            ConfigCreated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        }
        if ($servers.Servers -is [array]) {
            $servers.Servers += $newServer
        } else {
            $servers.Servers = @($servers.Servers) + $newServer
        }
    }
    
    # Save configuration (without credentials)
    $servers.GlobalSettings.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $servers | Export-Clixml -Path $ConfigPath
    
    # Server added successfully (using shared credentials only)
    Write-Host "? Server '$ServerName' added successfully" -ForegroundColor Green
    Write-Host "? Using shared credentials for all servers" -ForegroundColor Green
}

function Show-ConfiguredServers {
    param([string]$ConfigPath = "")
    
    # Use default from .env if ConfigPath not provided
    if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
        $ConfigPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
        if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
            throw "DEFAULT_CONFIG_PATH is not set in .env file. Please create a .env file based on .env.example and set DEFAULT_CONFIG_PATH."
        }
    }
    
    if (-not (Test-Path $ConfigPath)) {
        Write-Host "No configuration found. Run Add-PBIServer to add servers." -ForegroundColor Yellow
        return
    }
    
    $servers = Import-Clixml -Path $ConfigPath
    Write-Host "`n=== CONFIGURED POWER BI SERVERS ===" -ForegroundColor Cyan
    Write-Host "Total Servers: $($servers.Servers.Count)" -ForegroundColor White
    Write-Host ""
    
    if ($servers.Servers.Count -eq 0) {
        Write-Host "? No Power BI servers configured yet!" -ForegroundColor Red
        Write-Host ""
        Write-Host "=== HOW TO ADD YOUR FIRST SERVER ===" -ForegroundColor Yellow
        Write-Host "Use the Add-PBIServer function to add your Power BI servers:" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "?? COMMAND EXAMPLES:" -ForegroundColor Green
        $scriptName = if ($PSCommandPath) { Split-Path -Leaf $PSCommandPath } else { 'PowerBI-Backup.ps1' }
        Write-Host (".\\{0} -Configuration" -f $scriptName) -ForegroundColor Yellow
        Write-Host "Add-PBIServer -ServerName 'MyServer' -ReportServerUrl 'https://myserver.company.com/power_bi' -BackupRoot '\\server\\share' -ConfigPath '\$env:DEFAULT_CONFIG_PATH'" -ForegroundColor Yellow
        Write-Host "Add-PBIServer -ServerName 'Production' -ReportServerUrl 'https://bi.company.com/Power_BI'" -ForegroundColor White
        Write-Host "Add-PBIServer -ServerName 'Development' -ReportServerUrl 'https://dev-bi.company.com/power_bi'" -ForegroundColor White
        Write-Host ""
        Write-Host "?? COMMON POWER BI SERVER URL PATTERNS:" -ForegroundColor Green
        Write-Host "• https://your-server.com/power_bi" -ForegroundColor Gray
        Write-Host "• https://your-server.com/Power_BI" -ForegroundColor Gray
        Write-Host "• https://your-server.com:8080/power_bi" -ForegroundColor Gray
        Write-Host "• https://your-server.com/Reports/power_bi" -ForegroundColor Gray
        Write-Host ""
        Write-Host "?? TIP: The script will use shared credentials for all servers!" -ForegroundColor Cyan
        Write-Host "   Make sure your account has access to all Power BI servers you want to backup." -ForegroundColor Gray
        Write-Host ""
        Write-Host "?? QUICK START:" -ForegroundColor Yellow
        Write-Host "1. Run: .\\PowerBI-Backup.ps1 -Configuration (set Backup Root)" -ForegroundColor White
        Write-Host "2. Add servers: Add-PBIServer -ServerName 'ServerName' -ReportServerUrl 'https://your-server.com/power_bi' -ConfigPath '\$env:DEFAULT_CONFIG_PATH'" -ForegroundColor White
        Write-Host ("3. Run backup: .\\{0}" -f $scriptName) -ForegroundColor Green
        return
    }
    
    foreach ($server in $servers.Servers) {
        Write-Host "Server Name: $($server.Name)" -ForegroundColor Green
        $uriDisplay = if ($server.ReportServerUrl) { $server.ReportServerUrl } else { $server.ReportServerUri }
        Write-Host "  URL: $uriDisplay" -ForegroundColor White
        Write-Host "  Backup Root: $($server.BackupRoot)" -ForegroundColor White
        Write-Host "  User: $($server.UserName)" -ForegroundColor White
        Write-Host "  Created: $($server.ConfigCreated)" -ForegroundColor Gray
        
        # Show credential status (shared credentials)
        Write-Host "  Credentials: ? Using shared credentials" -ForegroundColor Green
        Write-Host ""
    }
}

function Find-PBIServer {
    param(
        [string]$BaseUrl,
        [PSCredential]$Credential
    )
    
    Write-Host "=== SEARCHING FOR POWER BI SERVER ===" -ForegroundColor Yellow
    Write-Host "Base URL: $BaseUrl" -ForegroundColor Cyan
    Write-Host "Username: $($Credential.UserName)" -ForegroundColor White
    Write-Host ""
    
    $commonPaths = @(
        "/power_bi",
        "/powerbi", 
        "/PowerBI",
        "/reports",
        "/Reports",
        "/ReportServer",
        "/ReportServer/Pages",
        ""
    )
    
    foreach ($path in $commonPaths) {
        $testUrl = if ($path) { "$BaseUrl$path" } else { $BaseUrl }
        $apiUrl = "$testUrl/api/v2.0/CatalogItems"
        
        Write-Host "Testing: $testUrl" -ForegroundColor Cyan
        try {
            $response = Invoke-RestMethodWithRetry -Uri $apiUrl -Credential $Credential -Headers @{"Accept" = "application/json"}
            Write-Host "? SUCCESS! Found Power BI server at: $testUrl" -ForegroundColor Green
            Write-Host "  Items found: $($response.value.Count)" -ForegroundColor White
            return $testUrl
        }
        catch {
            Write-Host "? Failed: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
    
    Write-Host "`n? No Power BI server found at any common path" -ForegroundColor Red
    Write-Host "Please verify the server URL and ensure the Power BI service is running." -ForegroundColor Yellow
    return $null
}

function Remove-PBIServer {
    param(
        [string]$ServerName,
        [string]$ConfigPath = ""
    )
    
    # Use default from .env if ConfigPath not provided
    if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
        $ConfigPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
        if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
            throw "DEFAULT_CONFIG_PATH is not set in .env file. Please create a .env file based on .env.example and set DEFAULT_CONFIG_PATH."
        }
    }
    
    Write-Host "=== REMOVING POWER BI SERVER ===" -ForegroundColor Yellow
    Write-Host "Server Name: $ServerName" -ForegroundColor Cyan
    
    if (-not (Test-Path $ConfigPath)) {
        Write-Host "No configuration found." -ForegroundColor Yellow
        return
    }
    
    $servers = Import-Clixml -Path $ConfigPath
    $serverToRemove = $servers.Servers | Where-Object { $_.Name -eq $ServerName }
    
    if (-not $serverToRemove) {
        Write-Host "Server '$ServerName' not found in configuration." -ForegroundColor Red
        return
    }
    
    # Remove from configuration
    $servers.Servers = $servers.Servers | Where-Object { $_.Name -ne $ServerName }
    $servers.GlobalSettings.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $servers | Export-Clixml -Path $ConfigPath
    
    # Note: Using shared credentials, no individual credential files to remove
    
    Write-Host "? Server '$ServerName' removed successfully" -ForegroundColor Green
}

function Show-AddServerDialog {
    param(
        [string]$ConfigPath = ""
    )
    
    # Use default from .env if ConfigPath not provided
    if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
        $ConfigPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
        if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
            throw "DEFAULT_CONFIG_PATH is not set in .env file. Please create a .env file based on .env.example and set DEFAULT_CONFIG_PATH."
        }
    }
    
    # Load existing servers for display
    $existingServers = @()
    $config = $null
    $globalBackupRoot = ""
    if (Test-Path $ConfigPath) {
        try {
            $config = Import-Clixml -Path $ConfigPath
            $existingServers = $config.Servers
            if ($config -and $config.GlobalSettings -and $config.GlobalSettings.BackupRoot) {
                $globalBackupRoot = $config.GlobalSettings.BackupRoot
            }
        }
        catch {
            $existingServers = @()
        }
    }
    
    # Create the main form
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Add Power BI Server"
    $desiredHeight = if ($existingServers -and $existingServers.Count -gt 0) { 860 } else { 700 }
    $form.Size = New-Object System.Drawing.Size(674, $desiredHeight)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.BackColor = [System.Drawing.Color]::WhiteSmoke
    $form.MinimumSize = New-Object System.Drawing.Size(674, $desiredHeight)
    $form.MaximumSize = New-Object System.Drawing.Size(674, $desiredHeight)
    
    # Helper to toggle form height between "no servers" and "has servers"
    $script:applyFormHeight = {
        param($hasServers)
        try {
            $currentWidth = $form.Size.Width
            $targetHeight = if ($hasServers) { 860 } else { 700 }
            $form.MinimumSize = New-Object System.Drawing.Size($currentWidth, $targetHeight)
            $form.MaximumSize = New-Object System.Drawing.Size($currentWidth, $targetHeight)
            $form.Size         = New-Object System.Drawing.Size($currentWidth, $targetHeight)
        } catch {}
    }
    
    # Create title label
    $titleLabel = New-Object System.Windows.Forms.Label
    $titleLabel.Text = "Power BI Report Server Download Configuration"
    $titleLabel.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
    $titleLabel.Location = New-Object System.Drawing.Point(30, 25)
    $titleLabel.Size = New-Object System.Drawing.Size(($form.ClientSize.Width - 60), 30)
    $titleLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $titleLabel.ForeColor = [System.Drawing.Color]::DarkBlue
    $form.Controls.Add($titleLabel)
    
    # Subtitle label
    $subtitleLabel = New-Object System.Windows.Forms.Label
    $subtitleLabel.Text = ""
    $subtitleLabel.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $subtitleLabel.Location = New-Object System.Drawing.Point(30, 55)
    $subtitleLabel.Size = New-Object System.Drawing.Size(400, 20)
    $subtitleLabel.ForeColor = [System.Drawing.Color]::DarkSlateGray
    $form.Controls.Add($subtitleLabel)
    
    # Config path controls
    $configPathLabel = New-Object System.Windows.Forms.Label
    $configPathLabel.Text = "Config File Path (servers.xml):"
    $configPathLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $configPathLabel.Location = New-Object System.Drawing.Point(30, 80)
    $configPathLabel.Size = New-Object System.Drawing.Size(300, 20)
    $form.Controls.Add($configPathLabel)

    $configPathTextBox = New-Object System.Windows.Forms.TextBox
    $configPathTextBox.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $configPathTextBox.Location = New-Object System.Drawing.Point(30, 102)
    $configPathTextBox.Size = New-Object System.Drawing.Size(520, 24)
    $configPathTextBox.Text = $ConfigPath
    $configPathTextBox.Enabled = $true
    $configPathTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $configPathTextBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($configPathTextBox)

    $browseConfigButton = New-Object System.Windows.Forms.Button
    $browseConfigButton.Text = "Browse..."
    $browseConfigButton.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $browseConfigButton.Location = New-Object System.Drawing.Point(560, 100)
    $browseConfigButton.Size = New-Object System.Drawing.Size(70, 26)
    $browseConfigButton.Enabled = $true
    $browseConfigButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($browseConfigButton)

    # Store initial config path for comparison
    $script:currentConfigPath = $ConfigPath

    # Helper script block to migrate config when path changes
    $migrateConfigToNewPath = {
        param(
            [string]$NewConfigPath,
            [string]$OldConfigPath
        )
        
        if ([string]::IsNullOrWhiteSpace($NewConfigPath) -or $NewConfigPath -eq $OldConfigPath) { return }
        
        try {
            # Create directory if it doesn't exist
            $newConfigDir = Split-Path $NewConfigPath -Parent
            if (-not (Test-Path $newConfigDir)) {
                New-Item -ItemType Directory -Path $newConfigDir -Force | Out-Null
            }
            
            # If old config exists, load and migrate it
            if (Test-Path $OldConfigPath) {
                $existingConfig = Import-Clixml -Path $OldConfigPath
                # Save to new location with all existing data (servers, BackupRoot, etc.)
                $existingConfig | Export-Clixml -Path $NewConfigPath
                Write-Host "Configuration migrated to new location: $NewConfigPath" -ForegroundColor Green
            } else {
                # Create new config file with existing global BackupRoot if available
                $newConfig = @{
                    Servers = @()
                    GlobalSettings = @{
                        BackupRoot = if ($globalBackupRoot) { $globalBackupRoot } else { "" }
                        ConfigVersion = "2.2"
                        LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                        SecurityNote = "Server URIs and shared credentials are stored separately for security"
                        SharedCredentials = @{
                            UserName = ""
                            IsConfigured = $false
                            LastUpdated = ""
                        }
                    }
                }
                $newConfig | Export-Clixml -Path $NewConfigPath
            }
        }
        catch {
            Write-Warning "Failed to migrate configuration: $($_.Exception.Message)"
        }
    }

    $browseConfigButton.Add_Click({
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Title = "Select servers.xml location"
        $sfd.Filter = "XML files (*.xml)|*.xml|All files (*.*)|*.*"
        try { $sfd.InitialDirectory = [System.IO.Path]::GetDirectoryName($configPathTextBox.Text) } catch {}
        $sfd.FileName = "servers.xml"
        if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $oldPath = $configPathTextBox.Text
            $configPathTextBox.Text = $sfd.FileName
            # Migrate config immediately when path changes via browse
            & $migrateConfigToNewPath -NewConfigPath $configPathTextBox.Text -OldConfigPath $oldPath
            # Update current config path
            $script:currentConfigPath = $configPathTextBox.Text
            # Save the new path as last used for next time
            Save-LastUsedConfigPath -ConfigPath $configPathTextBox.Text
            # Reload config from new path and update globalBackupRoot
            if (Test-Path $configPathTextBox.Text) {
                $newConfig = Import-Clixml -Path $configPathTextBox.Text
                if ($newConfig -and $newConfig.GlobalSettings -and $newConfig.GlobalSettings.BackupRoot) {
                    $globalBackupRoot = $newConfig.GlobalSettings.BackupRoot
                    $backupTextBox.Text = $globalBackupRoot
                }
            }
        }
    })

    # Handle config path textbox change (when user types new path)
    $configPathTextBox.Add_Leave({
        $newPath = $configPathTextBox.Text.Trim()
        if (![string]::IsNullOrWhiteSpace($newPath) -and $newPath -ne $script:currentConfigPath) {
            & $migrateConfigToNewPath -NewConfigPath $newPath -OldConfigPath $script:currentConfigPath
            # Update current config path
            $script:currentConfigPath = $newPath
            # Save the new path as last used for next time
            Save-LastUsedConfigPath -ConfigPath $newPath
            # Reload config from new path and update globalBackupRoot
            if (Test-Path $newPath) {
                $newConfig = Import-Clixml -Path $newPath
                if ($newConfig -and $newConfig.GlobalSettings -and $newConfig.GlobalSettings.BackupRoot) {
                    $globalBackupRoot = $newConfig.GlobalSettings.BackupRoot
                    $backupTextBox.Text = $globalBackupRoot
                }
            }
        }
    })

    # Server Name input
    $serverNameLabel = New-Object System.Windows.Forms.Label
    $serverNameLabel.Text = "Server Name:"
    $serverNameLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $serverNameLabel.Location = New-Object System.Drawing.Point(30, 160)
    $serverNameLabel.Size = New-Object System.Drawing.Size(220, 25)
    $form.Controls.Add($serverNameLabel)
    
    $serverNameTextBox = New-Object System.Windows.Forms.TextBox
    $serverNameTextBox.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $serverNameTextBox.Location = New-Object System.Drawing.Point(30, 185)
    $serverNameTextBox.Size = New-Object System.Drawing.Size(600, 25)
    $serverNameTextBox.Text = ""
    $serverNameTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $serverNameTextBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($serverNameTextBox)
    
    # Report Server URL input
    $urlLabel = New-Object System.Windows.Forms.Label
    $urlLabel.Text = "Report Server URL:"
    $urlLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $urlLabel.Location = New-Object System.Drawing.Point(30, 230)
    $urlLabel.Size = New-Object System.Drawing.Size(220, 25)
    $form.Controls.Add($urlLabel)
    
    $urlTextBox = New-Object System.Windows.Forms.TextBox
    $urlTextBox.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $urlTextBox.Location = New-Object System.Drawing.Point(30, 255)
    $urlTextBox.Size = New-Object System.Drawing.Size(600, 25)
    $urlTextBox.Text = ""
    $urlTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $urlTextBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($urlTextBox)
    
    # Backup Root input
    $backupLabel = New-Object System.Windows.Forms.Label
    $backupLabel.Text = "Backup Root Path:"
    $backupLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $backupLabel.Location = New-Object System.Drawing.Point(30, 300)
    $backupLabel.Size = New-Object System.Drawing.Size(220, 25)
    $form.Controls.Add($backupLabel)
    
    $backupTextBox = New-Object System.Windows.Forms.TextBox
    $backupTextBox.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $backupTextBox.Location = New-Object System.Drawing.Point(30, 325)
    $backupTextBox.Size = New-Object System.Drawing.Size(520, 25)
    $backupTextBox.Text = $globalBackupRoot
    $backupTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $backupTextBox.Enabled = $true
    $backupTextBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left
    $form.Controls.Add($backupTextBox)
    
    # Helper script block to update all servers' BackupRoot path and config file immediately
    # Note: Uses Get-Variable/Set-Variable to access parent scope variables
    $updateAllServersBackupRoot = {
        param(
            [string]$NewPath,
            [string]$ConfigPath
        )
        
        if ([string]::IsNullOrWhiteSpace($NewPath)) { return }
        
        try {
            # Get current config path from textbox if available, otherwise use parameter
            $currentConfigPath = $ConfigPath
            if ($configPathTextBox -and $configPathTextBox.Text) {
                $currentConfigPath = $configPathTextBox.Text.Trim()
            }
            
            if (Test-Path $currentConfigPath) {
                $currentConfig = Import-Clixml -Path $currentConfigPath
                $updated = $false
                
                # Update global BackupRoot
                if ($currentConfig.GlobalSettings) {
                    $currentConfig.GlobalSettings.BackupRoot = $NewPath
                    $currentConfig.GlobalSettings.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                    $updated = $true
                }
                
                # Update all servers' BackupRoot
                if ($currentConfig.Servers -and $currentConfig.Servers.Count -gt 0) {
                    foreach ($server in $currentConfig.Servers) {
                        $server.BackupRoot = $NewPath
                        $server.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                        $updated = $true
                    }
                }
                
                if ($updated) {
                    $currentConfig | Export-Clixml -Path $currentConfigPath
                    # Update the parent scope variable
                    $parentScope = Get-Variable -Name "globalBackupRoot" -Scope 1 -ErrorAction SilentlyContinue
                    if ($parentScope) {
                        Set-Variable -Name "globalBackupRoot" -Value $NewPath -Scope 1
                    }
                    # Also update existingServers in parent scope if they exist
                    $parentServers = Get-Variable -Name "existingServers" -Scope 1 -ErrorAction SilentlyContinue
                    if ($parentServers -and $parentServers.Value.Count -gt 0) {
                        foreach ($server in $parentServers.Value) {
                            $server.BackupRoot = $NewPath
                        }
                    }
                }
            } else {
                # Config file doesn't exist yet, create it with the BackupRoot
                $newConfigDir = Split-Path $currentConfigPath -Parent
                if ($newConfigDir -and -not (Test-Path $newConfigDir)) {
                    New-Item -ItemType Directory -Path $newConfigDir -Force | Out-Null
                }
                $newConfig = @{
                    Servers = @()
                    GlobalSettings = @{
                        BackupRoot = $NewPath
                        ConfigVersion = "2.2"
                        LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                        SecurityNote = "Server URIs and shared credentials are stored separately for security"
                        SharedCredentials = @{
                            UserName = ""
                            IsConfigured = $false
                            LastUpdated = ""
                        }
                    }
                }
                $newConfig | Export-Clixml -Path $currentConfigPath
            }
        }
        catch {
            Write-Warning "Failed to update BackupRoot for all servers: $($_.Exception.Message)"
        }
    }
    
    $browseBackupButton = New-Object System.Windows.Forms.Button
    $browseBackupButton.Text = "Browse..."
    $browseBackupButton.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $browseBackupButton.Location = New-Object System.Drawing.Point(560, 323)
    $browseBackupButton.Size = New-Object System.Drawing.Size(70, 26)
    $browseBackupButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($browseBackupButton)

    $browseBackupButton.Add_Click({
        $fbd = New-Object System.Windows.Forms.FolderBrowserDialog
        $fbd.Description = "Select Backup Root Folder"
        try { $fbd.SelectedPath = if ($backupTextBox.Text) { $backupTextBox.Text } else { [Environment]::GetFolderPath('MyDocuments') } } catch {}
        if ($fbd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $backupTextBox.Text = $fbd.SelectedPath
            # Immediately update all servers and config file
            $configPathToUse = if ($configPathTextBox -and $configPathTextBox.Text) { $configPathTextBox.Text.Trim() } else { $ConfigPath }
            & $updateAllServersBackupRoot -NewPath $backupTextBox.Text -ConfigPath $configPathToUse
        }
    })
    
    # Update all servers immediately when BackupRoot textbox changes
    $backupTextBox.Add_Leave({
        $newPath = $backupTextBox.Text.Trim()
        if (![string]::IsNullOrWhiteSpace($newPath) -and $newPath -ne $globalBackupRoot) {
            $configPathToUse = if ($configPathTextBox -and $configPathTextBox.Text) { $configPathTextBox.Text.Trim() } else { $ConfigPath }
            & $updateAllServersBackupRoot -NewPath $newPath -ConfigPath $configPathToUse
        }
    })
    
    # Improved Existing servers panel with DataGridView
    # Filter $existingServers to only show valid servers with Name and ReportServerUri
    $displayServers = @()
    foreach ($s in $existingServers) {
        if ($s -and $s.Name -and ($s.ReportServerUrl -or $s.ReportServerUri)) {
            $displayServers += $s
        }
    }
    if ($displayServers.Count -gt 0) {
        $existingPanel = New-Object System.Windows.Forms.Panel
        $existingPanel.Location = New-Object System.Drawing.Point(30, 360)
        $existingPanel.Size = New-Object System.Drawing.Size(600, 130)
        $existingPanel.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
        $existingPanel.BackColor = [System.Drawing.Color]::LightYellow
        $existingPanel.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right

        $existingTitle = New-Object System.Windows.Forms.Label
        $existingTitle.Text = "Currently Configured Servers ($($displayServers.Count)):"
        $existingTitle.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
        $existingTitle.Location = New-Object System.Drawing.Point(10, 10)
        $existingTitle.Size = New-Object System.Drawing.Size(340, 20)
        $existingTitle.ForeColor = [System.Drawing.Color]::DarkBlue
        $existingPanel.Controls.Add($existingTitle)

        # Use DataGridView with flat icon for remove
        $dgv = New-Object System.Windows.Forms.DataGridView
        $dgv.Location = New-Object System.Drawing.Point(10, 35)
        $dgv.Size = New-Object System.Drawing.Size(580, 120)
        $dgv.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right -bor [System.Windows.Forms.AnchorStyles]::Bottom
        $dgv.BackgroundColor = [System.Drawing.Color]::White
        $dgv.RowHeadersVisible = $false
        $dgv.AllowUserToAddRows = $false
        $dgv.AllowUserToDeleteRows = $false
        $dgv.AllowUserToResizeColumns = $false
        $dgv.AllowUserToResizeRows = $false
        $dgv.AutoSizeColumnsMode = 'None'
        $dgv.SelectionMode = 'FullRowSelect'
        $dgv.ReadOnly = $false
        $dgv.EnableHeadersVisualStyles = $false
        $dgv.ColumnHeadersHeightSizeMode = 'DisableResizing'
        $dgv.RowHeadersWidthSizeMode = 'DisableResizing'
        $dgv.ColumnHeadersDefaultCellStyle.BackColor = [System.Drawing.Color]::WhiteSmoke
        $dgv.ColumnHeadersDefaultCellStyle.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
        $dgv.DefaultCellStyle.Font = New-Object System.Drawing.Font("Segoe UI", 9)
        $dgv.DefaultCellStyle.SelectionBackColor = [System.Drawing.Color]::White
        $dgv.DefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::Black
        $dgv.RowTemplate.Height = 28
        $dgv.BorderStyle = 'None'

        $dgv.Columns.Clear()
        $colName = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $colName.HeaderText = "Server Name"
        $colName.Width = 140
        $colName.MinimumWidth = 120
        $colName.AutoSizeMode = 'None'
        $colName.Resizable = 'False'
        $colName.ReadOnly = $false
        $dgv.Columns.Add($colName) | Out-Null
        $colUrl = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $colUrl.HeaderText = "URL"
        $colUrl.Width = 350
        $colUrl.MinimumWidth = 240
        $colUrl.AutoSizeMode = 'None'
        $colUrl.Resizable = 'False'
        $colUrl.ReadOnly = $false
        $dgv.Columns.Add($colUrl) | Out-Null

        # Create an in-memory bitmap '?' icon for remove
        $iconBitmap = New-Object System.Drawing.Bitmap 20, 20
        $g = [System.Drawing.Graphics]::FromImage($iconBitmap)
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
        $g.Clear([System.Drawing.Color]::White)
        $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::Red), 3
        $g.DrawLine($pen, 4, 4, 16, 16)
        $g.DrawLine($pen, 16, 4, 4, 16)
        $pen.Dispose(); $g.Dispose()

        $imgCol = New-Object System.Windows.Forms.DataGridViewImageColumn
        $imgCol.HeaderText = ""
        $imgCol.Width = 36
        $imgCol.ImageLayout = 'Zoom'
        $imgCol.ReadOnly = $true
        $dgv.Columns.Add($imgCol) | Out-Null

        $dgv.Rows.Clear()
        foreach ($s in $displayServers) {
            $displayUrl = if ($s.ReportServerUrl) { $s.ReportServerUrl } else { $s.ReportServerUri }
            $null = $dgv.Rows.Add($s.Name, $displayUrl, $iconBitmap)
        }
        # Enforce fixed widths
        $dgv.Columns[0].Width = 140
        $dgv.Columns[1].Width = 350
        $dgv.Refresh()

        # Fixed size grid/panel so the box stays the same size regardless of row count
        $script:resizeServersPanel = {
            $fixedGridHeight = 120
            $dgv.Size = New-Object System.Drawing.Size(580, $fixedGridHeight)

            # Panel height = fixed grid height + title space and padding
            $panelTopPadding = 35
            $panelBottomPadding = 15
            $fixedPanelHeight = $panelTopPadding + $fixedGridHeight + $panelBottomPadding
            $existingPanel.Size = New-Object System.Drawing.Size($existingPanel.Size.Width, $fixedPanelHeight)

            if ($script:updateLayout) { & $script:updateLayout }
        }
        & $script:resizeServersPanel

        $dgv.Add_CellMouseMove({
            param($grid, $e)
            # Set cursor as hand on icon column only
            if ($e.ColumnIndex -eq 2 -and $e.RowIndex -ge 0) {
                $dgv.Cursor = [System.Windows.Forms.Cursors]::Hand
            } else {
                $dgv.Cursor = [System.Windows.Forms.Cursors]::Default
            }
        })
        $dgv.Add_CellClick({
            param($gridCtrl, $e)
            if ($e.ColumnIndex -eq 2 -and $e.RowIndex -ge 0) {
                $serverName = $dgv.Rows[$e.RowIndex].Cells[0].Value
                $confirm = [System.Windows.Forms.MessageBox]::Show("Remove server '" + $serverName + "'?\nThis cannot be undone.", "Confirm Remove", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
                if ($confirm -eq [System.Windows.Forms.DialogResult]::Yes) {
                    try {
                        Remove-PBIServer -ServerName $serverName -ConfigPath $ConfigPath

                        # Reload configuration from disk and rebuild display list
                        $cfgAfterRemove = Import-Clixml -Path $ConfigPath
                        $newDisplayServers = @()
                        foreach ($sv in $cfgAfterRemove.Servers) {
                            if ($sv -and $sv.Name -and ($sv.ReportServerUrl -or $sv.ReportServerUri)) { $newDisplayServers += $sv }
                        }
                        $displayServers = $newDisplayServers

                        if ($displayServers.Count -gt 0) {
                            # Refresh grid rows
                            $dgv.Rows.Clear()
                            foreach ($s in $displayServers) { $displayUrl = if ($s.ReportServerUrl) { $s.ReportServerUrl } else { $s.ReportServerUri }; $null = $dgv.Rows.Add($s.Name, $displayUrl, $iconBitmap) }
                            $existingTitle.Text = "Currently Configured Servers ($($displayServers.Count)):"

                            # Keep fixed column widths and redraw
                            $dgv.Columns[0].Width = 140
                            $dgv.Columns[1].Width = 350
                            $dgv.Refresh()

                            # Resize using helper
                            if ($script:resizeServersPanel) { & $script:resizeServersPanel }
                            if ($script:applyFormHeight) { & $script:applyFormHeight $true }
                        } else {
                            # No servers left: remove panel and reset related controls
                            if ($form.Controls.Contains($existingPanel)) { $form.Controls.Remove($existingPanel) }
                            $existingPanel = $null
                            if ($backupTextBox) { $backupTextBox.Enabled = $true; if ([string]::IsNullOrWhiteSpace($backupTextBox.Text)) { $backupTextBox.Text = "" } }
                            # Resize the form back to the "no servers" size
                            if ($script:applyFormHeight) { & $script:applyFormHeight $false }
                            if ($script:updateLayout) { & $script:updateLayout }
                        }

                        [System.Windows.Forms.MessageBox]::Show("Server '" + $serverName + "' removed.", "Removed", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
                    } catch {
                        [System.Windows.Forms.MessageBox]::Show("Failed to remove server: $($_.Exception.Message)", "Error", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
                    }
                }
            }
        })
        
        # Save changes when editing Server Name or URL
        $dgv.add_CellEndEdit({
            param($grid, $e)
            $editedRow = $dgv.Rows[$e.RowIndex]
            $newName = $editedRow.Cells[0].Value
            $newUrl = $editedRow.Cells[1].Value
            $oldName = $displayServers[$e.RowIndex].Name
            $updateNeeded = $false
            
            # Re-load config to get current/latest
            $currentConfig = Import-Clixml -Path $ConfigPath
            foreach ($srv in $currentConfig.Servers) {
                if ($srv.Name -eq $oldName) {
                    if ($srv.Name -ne $newName) {
                        $srv.Name = $newName
                        $updateNeeded = $true
                    }
                    $currentUrl = if ($srv.ReportServerUrl) { $srv.ReportServerUrl } else { $srv.ReportServerUri }
                    if ($currentUrl -ne $newUrl) {
                        $srv.ReportServerUrl = $newUrl
                        $srv.ReportServerUri = $newUrl
                        $updateNeeded = $true
                    }
                }
            }
            if ($updateNeeded) {
                $currentConfig | Export-Clixml -Path $ConfigPath
                [System.Windows.Forms.MessageBox]::Show("Server configuration updated.", "Info", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            }

            # Keep fixed widths after edits and refresh
            $dgv.Columns[0].Width = 140
            $dgv.Columns[1].Width = 350
            $dgv.Refresh()

            if ($script:resizeServersPanel) { & $script:resizeServersPanel }
        })
        
        $existingPanel.Controls.Add($dgv)
        $form.Controls.Add($existingPanel)
        
        # Adjust other controls position based on dynamic panel height (initialized; will be finalized by updater)
        $instructionsY = $existingPanel.Location.Y + $existingPanel.Height + 20
    } else {
        $instructionsY = 360
    }
    
    # Instructions panel
    $instructionsPanel = New-Object System.Windows.Forms.Panel
    $instructionsPanel.Location = New-Object System.Drawing.Point(30, $instructionsY)
    $panelWidth = $urlTextBox.Width
    $instructionsPanel.Size = New-Object System.Drawing.Size($panelWidth, 130)
    $instructionsPanel.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $instructionsPanel.BackColor = [System.Drawing.Color]::LightBlue
    $instructionsPanel.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left
    
    $instructionsTitle = New-Object System.Windows.Forms.Label
    $instructionsTitle.Text = "Common Power BI Server URL Patterns:"
    $instructionsTitle.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $instructionsTitle.Location = New-Object System.Drawing.Point(10, 10)
    $instructionsTitle.Size = New-Object System.Drawing.Size(400, 20)
    $instructionsTitle.ForeColor = [System.Drawing.Color]::DarkBlue
    $instructionsPanel.Controls.Add($instructionsTitle)
    
    $instructionsText = New-Object System.Windows.Forms.Label
    $instructionsText.Text = "• https://your-server.com/power_bi`n• https://your-server.com/Power_BI`n• https://your-server.com:8080/power_bi`n• https://your-server.com/Reports/power_bi`n• https://your-server.com/ReportServer/power_bi"
    $instructionsText.Font = New-Object System.Drawing.Font("Segoe UI", 8)
    $instructionsText.Location = New-Object System.Drawing.Point(10, 30)
    $instructionsText.Size = New-Object System.Drawing.Size(570, 90)
    $instructionsText.ForeColor = [System.Drawing.Color]::DarkSlateGray
    $instructionsPanel.Controls.Add($instructionsText)
    
    $form.Controls.Add($instructionsPanel)
    
    # Add Another Server checkbox
    $addAnotherCheckbox = New-Object System.Windows.Forms.CheckBox
    $addAnotherCheckbox.Text = "Add another server after this one"
    $addAnotherCheckbox.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $addAnotherCheckbox.Location = New-Object System.Drawing.Point(30, ($instructionsY + 150))
    $addAnotherCheckbox.Size = New-Object System.Drawing.Size(300, 20)
    $addAnotherCheckbox.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left
    $form.Controls.Add($addAnotherCheckbox)
    
    # Buttons - Fixed positioning with more spacing
    $buttonY = ($instructionsY + $instructionsPanel.Height + 40)
    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = "Add Server"
    $okButton.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $okButton.Location = New-Object System.Drawing.Point(480, $buttonY)
    $okButton.Size = New-Object System.Drawing.Size(100, 35)
    $okButton.BackColor = [System.Drawing.Color]::DodgerBlue
    $okButton.ForeColor = [System.Drawing.Color]::White
    $okButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $okButton.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.AcceptButton = $okButton
    $form.Controls.Add($okButton)
    
    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = "Cancel"
    $cancelButton.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $cancelButton.Location = New-Object System.Drawing.Point(590, $buttonY)
    $cancelButton.Size = New-Object System.Drawing.Size(80, 35)
    $cancelButton.BackColor = [System.Drawing.Color]::LightGray
    $cancelButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $cancelButton.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.CancelButton = $cancelButton
    $form.Controls.Add($cancelButton)

    # Ensure both buttons have the exact same height
    $okButton.Size = New-Object System.Drawing.Size($okButton.Size.Width, $cancelButton.Size.Height)

    # Reusable layout updater to keep bottom controls visible and aligned under instructions
    $script:updateLayout = {
        # Position the existing servers panel directly below the Backup Root input
        $nextY = $backupTextBox.Location.Y + $backupTextBox.Height + 20

        # If the existing servers panel is visible, place it directly below the backup textbox
        if ($existingPanel) {
            $existingPanel.Location = New-Object System.Drawing.Point(30, $nextY)
            $nextY = $existingPanel.Location.Y + $existingPanel.Height + 20
        }

        # Place instructions panel below whichever element comes last
        $extraSpace = if ($existingPanel) { 20 } else { 40 }
        $instructionsYLocal = $nextY + $extraSpace
        $instructionsPanel.Location = New-Object System.Drawing.Point(30, $instructionsYLocal)
        # Keep instructions panel width exactly matching text boxes
        $instructionsPanel.Size = New-Object System.Drawing.Size($urlTextBox.Width, $instructionsPanel.Height)

        # Compute desired button Y and clamp to keep buttons within form bounds
        $desiredButtonY = $instructionsYLocal + $instructionsPanel.Height + 40
        $maxButtonY = [Math]::Max(20, ($form.ClientSize.Height - $cancelButton.Height - 40))
        $buttonBaseY = [Math]::Min($desiredButtonY, $maxButtonY)

        $addAnotherCheckbox.Location = New-Object System.Drawing.Point(30, $buttonBaseY)
        # Place buttons immediately after the label with 20px spacing, elevated by 3px
        $startX = $addAnotherCheckbox.Location.X + $addAnotherCheckbox.Size.Width + 25
        $maxOkX = [Math]::Max(30, [Math]::Min($startX, $form.ClientSize.Width - ($okButton.Size.Width + $cancelButton.Size.Width + 55)))
        $okButton.Location = New-Object System.Drawing.Point($maxOkX, ($buttonBaseY - 5))
        $cancelButton.Location = New-Object System.Drawing.Point(($okButton.Location.X + $okButton.Size.Width + 25), ($buttonBaseY - 5))
        
        # With fixed dialog, height is locked; no dynamic resize needed
    }

    & $script:updateLayout

    # Add resize event handler to prevent buttons from going under panels and keep layout
    # Form is fixed-size; resize handler not necessary
    
    # Show the form
    $result = $form.ShowDialog()
    
    if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
        $serverName = $serverNameTextBox.Text.Trim()
        $reportServerUrl = $urlTextBox.Text.Trim()
        $backupRoot = $backupTextBox.Text.Trim()
        $addAnother = $addAnotherCheckbox.Checked
        $selectedConfigPath = $configPathTextBox.Text.Trim()
        
        # Save the selected config path as last used for next time
        if (![string]::IsNullOrWhiteSpace($selectedConfigPath)) {
            Save-LastUsedConfigPath -ConfigPath $selectedConfigPath
        }
        
        # Proceed without blocking on empty inputs (user requested to remove validation message)
        
        try {
            # Ensure config path exists and is initialized (suppress extra logs)
            Initialize-ServerConfig -ConfigPath $selectedConfigPath -Silent | Out-Null

            # If config has no global BackupRoot and user didn't provide one, prompt and reopen dialog
            $cfgCheck = if (Test-Path $selectedConfigPath) { Import-Clixml -Path $selectedConfigPath } else { $null }
            $needsBackupRoot = (-not $cfgCheck) -or (-not $cfgCheck.GlobalSettings) -or [string]::IsNullOrWhiteSpace($cfgCheck.GlobalSettings.BackupRoot)
            if ($needsBackupRoot -and [string]::IsNullOrWhiteSpace($backupRoot)) {
                [System.Windows.Forms.MessageBox]::Show("Backup Root Path is required for first-time setup. Please select a folder.", "Backup Root Required", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                return Show-AddServerDialog -ConfigPath $selectedConfigPath
            }

            # Add the server using selected config path
            Add-PBIServer -ServerName $serverName -ReportServerUrl $reportServerUrl -BackupRoot $backupRoot -ConfigPath $selectedConfigPath
            
            # If user wants to add another server, show the dialog again
            if ($addAnother) {
                return Show-AddServerDialog -ConfigPath $selectedConfigPath
            }
            
            return @{
                ServerName = $serverName
                ReportServerUrl = $reportServerUrl
                BackupRoot = $backupRoot
                ConfigPath = $selectedConfigPath
            }
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show("Failed to add server: $($_.Exception.Message)", "Error", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
            return $null
        }
    }
    
    return $null
}

function Get-ReportFile {
    param(
        [string]$ItemId,
        [string]$ItemName,
        [string]$ItemPath,
        [string]$ItemType,
        [PSCredential]$Credential,
        [string]$ReportServerUrl,
        [string]$DownloadPath
    )
    
    try {
        # Clean the path and name for file system
        $invalidChars = [System.IO.Path]::GetInvalidFileNameChars()
        $cleanName = $ItemName
        foreach ($char in $invalidChars) {
            $cleanName = $cleanName -replace [regex]::Escape([string]$char), "_"
        }
        
        # Ensure ItemPath starts with '/'
        if (-not $ItemPath) { $ItemPath = "/$ItemName" }
        $cleanPath = $ItemPath.TrimStart('/')
        
        # Extract folder path without the report name (last segment)
        $pathParts = $cleanPath -split '/'
        if ($pathParts.Count -gt 1) {
            $folderPathOnly = $pathParts[0..($pathParts.Count-2)] -join '\'
        } else {
            $folderPathOnly = ""
        }
        
        # Create full local path (folder structure)
        if ($folderPathOnly -and $folderPathOnly -ne ".") {
            $localFolderPath = Join-Path $DownloadPath $folderPathOnly
        } else {
            $localFolderPath = $DownloadPath
        }
        New-Item -Path $localFolderPath -ItemType Directory -Force | Out-Null
        
        # Determine file extension
        $fileExtension = if ($ItemType -eq "PowerBIReport") { ".pbix" } else { ".rdl" }
        
        # Optimized URL patterns - try most likely first for better performance
        if ($ItemType -eq "PowerBIReport") {
            $downloadUrls = @(
                "$ReportServerUrl/api/v2.0/PowerBIReports($ItemId)/Content",
                "$ReportServerUrl/api/v2.0/PowerBIReports($ItemId)/Content/`$value",
                "$ReportServerUrl/api/v2.0/CatalogItems($ItemId)/Content",
                "$ReportServerUrl/api/v2.0/PowerBIReports($ItemId)/`$value"
            )
        } else {
            $downloadUrls = @(
                "$ReportServerUrl/api/v2.0/Reports($ItemId)/Content",
                "$ReportServerUrl/api/v2.0/Reports($ItemId)/Content/`$value",
                "$ReportServerUrl/api/v2.0/CatalogItems($ItemId)/Content",
                "$ReportServerUrl/api/v2.0/Reports($ItemId)/`$value"
            )
        }
        
        # Show downloading message
        $downloadMessage = "Downloading: $ItemPath/$ItemName"
        Write-Host $downloadMessage -NoNewline -ForegroundColor Cyan
        
        # Construct full file path
        $localFilePath = Join-Path $localFolderPath "$cleanName$fileExtension"
        
        # Avoid overwriting - add counter if file exists
        $counter = 1
        $originalFilePath = $localFilePath
        while (Test-Path $localFilePath) {
            $nameWithoutExt = [System.IO.Path]::GetFileNameWithoutExtension($originalFilePath)
            $ext = [System.IO.Path]::GetExtension($originalFilePath)
            $localFilePath = Join-Path $localFolderPath "$nameWithoutExt($counter)$ext"
            $counter++
        }
        
        $success = $false
        $fileSize = 0
        $usedUrl = $null
        
        # Use WebClient for faster downloads (more efficient than Invoke-WebRequest)
        $networkCred = $Credential.GetNetworkCredential()
        foreach ($downloadUrl in $downloadUrls) {
            try {
                $webClient = New-Object System.Net.WebClient
                $webClient.Credentials = New-Object System.Net.NetworkCredential($networkCred.UserName, $networkCred.Password, $networkCred.Domain)
                $webClient.Headers.Add("User-Agent", "PowerShell PBI Backup Script")
                $webClient.Headers.Add("Accept", "*/*")
                # Set timeout to prevent hanging (30 seconds)
                $webClient.Timeout = 30000
                
                $webClient.DownloadFile($downloadUrl, $localFilePath)
                $webClient.Dispose()
                
                if (Test-Path $localFilePath -PathType Leaf) {
                    $fileSize = (Get-Item $localFilePath).Length
                    if ($fileSize -gt 0) {
                        $success = $true
                        $usedUrl = $downloadUrl
                        break
                    } else {
                        Remove-Item $localFilePath -Force -ErrorAction SilentlyContinue
                    }
                }
            }
            catch {
                # Continue to next URL pattern
                if ($webClient) { $webClient.Dispose() }
            }
        }
        
        # Fallback to Invoke-WebRequest if WebClient failed
        if (-not $success) {
            foreach ($downloadUrl in $downloadUrls) {
                try {
                    $response = Invoke-WebRequestWithRetry -Uri $downloadUrl -Credential $Credential
                    $response.Content | Set-Content -Path $localFilePath -Encoding Byte
                    if (Test-Path $localFilePath -PathType Leaf) {
                        $fileSize = (Get-Item $localFilePath).Length
                        if ($fileSize -gt 0) {
                            $success = $true
                            $usedUrl = $downloadUrl
                            break
                        } else {
                            Remove-Item $localFilePath -Force -ErrorAction SilentlyContinue
                        }
                    }
                }
                catch {
                    # continue
                }
            }
        }
        
        if ($success) {
            Write-Host "  ✓ Download completed ($([math]::Round($fileSize/1KB, 2)) KB)" -ForegroundColor Green

            # Build server portal link (direct path in web portal)
            $portalPath = if ($ItemPath.StartsWith("/")) { $ItemPath } else { "/$ItemPath" }
            $serverLink = $ReportServerUrl.TrimEnd('/') + $portalPath

            # Relative path from download root for display
            $relative = (Resolve-Path -LiteralPath $localFilePath).Path.Replace((Resolve-Path -LiteralPath $DownloadPath).Path, '') -replace '^[\\\/]+', ''

            # Return metadata object
            return [pscustomobject]@{
                LocalPath = (Get-Item $localFilePath).FullName
                RelativePath = $relative
                SizeKB = [math]::Round($fileSize / 1KB, 2)
                ItemPath = $ItemPath
                ItemName = $ItemName
                ServerLink = $serverLink
                UsedDownloadUrl = $usedUrl
            }
        } else {
            Write-Host " - Download failed" -ForegroundColor Red
            return $null
        }
    }
    catch {
        Write-Host " - Download error" -ForegroundColor Red
        return $null
    }
}

function Backup-PBIServer {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [object]$Server,
        [string]$BaseDownloadPath,
        [string]$ConfigPath
    )
    
    $serverName = $Server.Name
    $reportServerUri = if ($Server.ReportServerUrl) { $Server.ReportServerUrl } else { $Server.ReportServerUri }
    $backupRoot = $Server.BackupRoot
    
    $separatorLine = "=" * 80
    Write-Host "`n$separatorLine" -ForegroundColor Cyan
    Write-Host "BACKING UP SERVER: $serverName" -ForegroundColor Cyan
    Write-Host "URI: $reportServerUri" -ForegroundColor White
    Write-Host $separatorLine -ForegroundColor Cyan
    
    try {
        # Get credentials for this server (with retry capability)
        $credential = Get-ServerCredential -ServerName $serverName -ConfigPath $ConfigPath -ReportServerUrl $reportServerUri -AllowRetry
        
        # Extract server name from URI for subfolder
        $serverFolderName = [System.Uri]::new($reportServerUri).Host
        $downloadPath = Join-Path $BaseDownloadPath $serverFolderName
        
        # Run health checks before starting backup
        Write-Host "`n=== Running Health Checks ===" -ForegroundColor Yellow
        $healthCheck = Invoke-HealthCheck -Servers @($reportServerUri) -Credential $credential -BackupPath $downloadPath
        if (-not $healthCheck.AllChecksPassed) {
            Write-Host "? Some health checks failed:" -ForegroundColor Yellow
            foreach ($check in $healthCheck.Checks) {
                if (-not $check.Passed) {
                    Write-Host "  ? $($check.Name)" -ForegroundColor Red
                }
            }
            Write-Host "Continuing with backup anyway..." -ForegroundColor Yellow
        } else {
            Write-Host "? All health checks passed" -ForegroundColor Green
        }
        
        # Create download directory
        if ($PSCmdlet.ShouldProcess($downloadPath, "Create backup directory")) {
            try {
                New-Item -Path $downloadPath -ItemType Directory -Force | Out-Null
                Write-Host "? Backup directory created: $downloadPath" -ForegroundColor Green
            }
            catch {
                Write-Error "Failed to create backup directory: $_"
                Write-Host "Please check network connectivity and permissions for: $backupRoot" -ForegroundColor Red
                throw
            }
        } else {
            Write-Host "What if: Would create backup directory: $downloadPath" -ForegroundColor Yellow
        }

        # Headers for API calls
        $headers = @{"Accept" = "application/json"}

        # Counters and collections
        $downloadedCount = 0
        $failedDownloads = @()
        $downloadedMeta = @()

        # Test API connectivity
        Write-Host "`n=== Testing API Connectivity ===" -ForegroundColor Yellow
        
        $testEndpoints = @(
            "$reportServerUri/api/v2.0/PowerBIReports",
            "$reportServerUri/api/v2.0/Reports", 
            "$reportServerUri/api/v2.0/CatalogItems"
        )
        
        $connectivitySuccess = $false
        foreach ($endpoint in $testEndpoints) {
            try {
                Invoke-RestMethodWithRetry -Uri $endpoint -Credential $credential -Headers $headers | Out-Null
                Write-Host "  ? $($endpoint.Split('/')[-1]) accessible" -ForegroundColor Green
                $connectivitySuccess = $true
            }
            catch {
                Write-Host "  ? $($endpoint.Split('/')[-1]) failed" -ForegroundColor Red
            }
        }
        
        # If no endpoints are accessible, try to get new credentials
        if (-not $connectivitySuccess) {
            Write-Host "`n? API connectivity test failed - credentials may be invalid" -ForegroundColor Yellow
            Write-Host "Attempting to get new credentials..." -ForegroundColor Cyan
            
            try {
                $credential = Get-ServerCredential -ServerName $serverName -ConfigPath $ConfigPath -ReportServerUrl $reportServerUri -AllowRetry
                Write-Host "? New credentials obtained, retrying connectivity test..." -ForegroundColor Green
                
                # Retry connectivity test
                foreach ($endpoint in $testEndpoints) {
                    try {
                        Invoke-RestMethodWithRetry -Uri $endpoint -Credential $credential -Headers $headers | Out-Null
                        Write-Host "  ? $($endpoint.Split('/')[-1]) accessible" -ForegroundColor Green
                        $connectivitySuccess = $true
                    }
                    catch {
                        Write-Host "  ? $($endpoint.Split('/')[-1]) failed" -ForegroundColor Red
                    }
                }
            }
            catch {
                Write-Host "? Failed to obtain valid credentials after retry" -ForegroundColor Red
                throw "Cannot proceed without valid credentials for server '$serverName'"
            }
        }

        # Optimized catalog scanning - use connectivity test results to reduce API calls
        Write-Host "`n=== Scanning for reports... ===" -ForegroundColor Yellow
        
        $pbixItems = @()
        $rdlItems = @()
        $catalogScanned = $false
        
        # Try CatalogItems endpoint first (most comprehensive - returns all items in one call)
        # This is the most efficient as it gets all items in a single API call
        $catalogUri = "$reportServerUri/api/v2.0/CatalogItems"
        try {
            $catalogResponse = Invoke-RestMethodWithRetry -Uri $catalogUri -Credential $credential -Headers $headers
            $allItems = $catalogResponse.value
            
            if ($allItems -and $allItems.Count -gt 0) {
                $pbixItems = $allItems | Where-Object { $_.Type -eq "PowerBIReport" }
                $rdlItems = $allItems | Where-Object { $_.Type -eq "Report" }
                $catalogScanned = $true
                Write-Host "Found: $($pbixItems.Count) PBIX files, $($rdlItems.Count) RDL files (via CatalogItems - single API call)" -ForegroundColor Cyan
            }
        }
        catch {
            Write-Host "CatalogItems endpoint failed, trying alternative endpoints..." -ForegroundColor Yellow
        }
        
        # Only use alternative endpoints if CatalogItems failed or returned no results
        if (-not $catalogScanned -or ($pbixItems.Count -eq 0 -and $rdlItems.Count -eq 0)) {
            # Try PowerBIReports endpoint only if we need PBIX files
            if ($pbixItems.Count -eq 0) {
                $powerBIReportsUri = "$reportServerUri/api/v2.0/PowerBIReports"
                try {
                    $powerBIResponse = Invoke-RestMethodWithRetry -Uri $powerBIReportsUri -Credential $credential -Headers $headers
                    $pbixItems = $powerBIResponse.value
                    if ($pbixItems -and $pbixItems.Count -gt 0) {
                        Write-Host "Found: $($pbixItems.Count) PBIX files (via PowerBIReports endpoint)" -ForegroundColor Cyan
                    }
                } catch {
                    Write-Host "PowerBIReports endpoint not available" -ForegroundColor Yellow
                }
            }
            
            # Try Reports endpoint only if we need RDL files
            if ($rdlItems.Count -eq 0) {
                $reportsUri = "$reportServerUri/api/v2.0/Reports"
                try {
                    $reportsResponse = Invoke-RestMethodWithRetry -Uri $reportsUri -Credential $credential -Headers $headers
                    $rdlItems = $reportsResponse.value
                    if ($rdlItems -and $rdlItems.Count -gt 0) {
                        Write-Host "Found: $($rdlItems.Count) RDL files (via Reports endpoint)" -ForegroundColor Cyan
                    }
                } catch {
                    Write-Host "Reports endpoint not available" -ForegroundColor Yellow
                }
            }
        }
        
        # Final summary
        if ($pbixItems.Count -eq 0 -and $rdlItems.Count -eq 0) {
            Write-Host "No reports found to download." -ForegroundColor Yellow
        }

        # Download PBIX - Optimized sequential downloads (removed delays, faster WebClient)
        if ($pbixItems.Count -gt 0) {
            # Filter for incremental backup if enabled
            $itemsToDownload = $pbixItems
            if ($Incremental -and -not $Full) {
                $itemsToDownload = Get-IncrementalBackupList -Reports $pbixItems -BackupPath $downloadPath
                $skippedCount = $pbixItems.Count - $itemsToDownload.Count
                if ($skippedCount -gt 0) {
                    Write-Host "`n=== Incremental Backup Mode ===" -ForegroundColor Cyan
                    Write-Host "Skipping $skippedCount unchanged reports (use -Full to backup all)" -ForegroundColor Gray
                }
            }
            
            Write-Host "`n=== Downloading Power BI Reports ($($itemsToDownload.Count) of $($pbixItems.Count) files) ===" -ForegroundColor Yellow
            Write-Host "Using optimized download method for maximum speed..." -ForegroundColor Cyan
            
            foreach ($item in $itemsToDownload) {
                if ($PSCmdlet.ShouldProcess("Report: $($item.Path)/$($item.Name)", "Download")) {
                    $meta = Get-ReportFile -ItemId $item.Id -ItemName $item.Name -ItemPath $item.Path -ItemType "PowerBIReport" -Credential $credential -ReportServerUrl $reportServerUri -DownloadPath $downloadPath
                    if ($meta) { 
                        $downloadedCount++
                        $downloadedMeta += $meta
                        Write-Verbose "Downloaded: $($item.Path)/$($item.Name)"
                        # Update backup metadata for incremental tracking
                        Update-BackupMetadata -BackupPath $downloadPath -ReportId $item.Id -ReportPath $item.Path -ReportName $item.Name -LocalFilePath $meta.LocalPath
                    } else {
                        $failedDownloads += "PBIX: $($item.Path)/$($item.Name)"
                    }
                }
            }
        } else {
            Write-Host "No PBIX files found to download." -ForegroundColor Yellow
        }

        # Download RDL - Optimized sequential downloads (removed delays, faster WebClient)
        if ($rdlItems.Count -gt 0) {
            # Filter for incremental backup if enabled
            $itemsToDownload = $rdlItems
            if ($Incremental -and -not $Full) {
                $itemsToDownload = Get-IncrementalBackupList -Reports $rdlItems -BackupPath $downloadPath
                $skippedCount = $rdlItems.Count - $itemsToDownload.Count
                if ($skippedCount -gt 0) {
                    Write-Host "Skipping $skippedCount unchanged RDL reports" -ForegroundColor Gray
                }
            }
            
            Write-Host "`n=== Downloading Paginated Reports ($($itemsToDownload.Count) of $($rdlItems.Count) files) ===" -ForegroundColor Yellow
            Write-Host "Using optimized download method for maximum speed..." -ForegroundColor Cyan
            
            foreach ($item in $itemsToDownload) {
                if ($PSCmdlet.ShouldProcess("Report: $($item.Path)/$($item.Name)", "Download")) {
                    $meta = Get-ReportFile -ItemId $item.Id -ItemName $item.Name -ItemPath $item.Path -ItemType "Report" -Credential $credential -ReportServerUrl $reportServerUri -DownloadPath $downloadPath
                    if ($meta) { 
                        $downloadedCount++
                        $downloadedMeta += $meta
                        Write-Verbose "Downloaded: $($item.Path)/$($item.Name)"
                        # Update backup metadata for incremental tracking
                        Update-BackupMetadata -BackupPath $downloadPath -ReportId $item.Id -ReportPath $item.Path -ReportName $item.Name -LocalFilePath $meta.LocalPath
                    } else {
                        $failedDownloads += "RDL: $($item.Path)/$($item.Name)"
                    }
                }
            }
        } else {
            Write-Host "No RDL files found to download." -ForegroundColor Yellow
        }

        # Create summary for this server
        Write-Host "`n=== Creating server summary... ===" -ForegroundColor Yellow
        $serverSummaryFile = Join-Path $downloadPath "_Server_Summary.txt"
        
        $downloadedFiles = Get-ChildItem -Path $downloadPath -Recurse -File | Where-Object { $_.Length -gt 0 } | Sort-Object FullName
        $totalSizeMB = 0
        if ($downloadedFiles.Count -gt 0) {
            $totalSizeMB = ($downloadedFiles | Measure-Object -Property Length -Sum).Sum / 1MB
        }

        $successfulDownloadsList = @()
        if ($downloadedFiles.Count -gt 0) {
            $successfulDownloadsList = $downloadedFiles | ForEach-Object { 
                $size = [math]::Round($_.Length/1KB, 2)
                "  - $($_.FullName.Replace($downloadPath, '').TrimStart('\')) ($size KB)"
            }
        }
        $failedDownloadsList = @()
        if ($failedDownloads.Count -gt 0) { $failedDownloadsList = $failedDownloads }

        $serverSummaryContent = @"
Power BI Report Server Backup Summary - $serverName
Generated: $(Get-Date)
Server URI: $reportServerUri
Backup Path: $downloadPath

=== PERFORMANCE SUMMARY ===
Files Successfully Downloaded: $downloadedCount
Total Data Downloaded: $([math]::Round($totalSizeMB, 2)) MB

=== FILES SUMMARY ===
POWER BI REPORTS (PBIX): $(@($pbixItems).Count)
PAGINATED REPORTS (RDL): $(@($rdlItems).Count)

SUCCESSFUL DOWNLOADS:
$(if ($successfulDownloadsList.Count -gt 0) { $successfulDownloadsList -join "`n" } else { "  None" })

FAILED DOWNLOADS:
$(if ($failedDownloadsList.Count -gt 0) { $failedDownloadsList -join "`n" } else { "  None" })
"@

        $serverSummaryContent | Out-File -FilePath $serverSummaryFile -Encoding UTF8
        Write-Host "? Server summary created: $serverSummaryFile" -ForegroundColor Green

        return @{
            ServerName = $serverName
            ReportServerUrl = $reportServerUri
            DownloadedCount = $downloadedCount
            TotalSizeMB = $totalSizeMB
            FailedCount = $failedDownloads.Count
            DownloadPath = $downloadPath
        }
    }
    catch {
        Write-Error "Backup failed for server '$serverName': $_"
        return @{
            ServerName = $serverName
            ReportServerUrl = $reportServerUri
            DownloadedCount = 0
            TotalSizeMB = 0
            FailedCount = 999
            DownloadPath = ""
            Error = $_.Exception.Message
        }
    }
}

# ===================================================================
# EXPORT FUNCTIONS
# ===================================================================
Export-ModuleMember -Function Write-Host, Write-Error, Write-Warning, Initialize-ServerConfig, Test-ServerCredentials, Get-SharedCredential, Get-ServerCredential, Add-PBIServer, Show-ConfiguredServers, Find-PBIServer, Remove-PBIServer, Show-AddServerDialog, Get-ReportFile, Backup-PBIServer
