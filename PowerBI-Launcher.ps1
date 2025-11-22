# ===================================================================
# Power BI Backup Launcher - GUI Dashboard
# ===================================================================
param(
    [switch]$Show
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ===================================================================
# CONSTANTS
# ===================================================================
$SCRIPT_DIR = if ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }
$TASK_SCHEDULER_SCRIPT = Join-Path $SCRIPT_DIR "PowerBI-TaskScheduler.ps1"
$PBI_DOWNLOAD_SCRIPT = Join-Path $SCRIPT_DIR "PowerBI-Backup.ps1"
$CONNECTION_STRINGS_SCRIPT = Join-Path $SCRIPT_DIR "PowerBI-ConnectionStrings.ps1"
$REPORT_PERMISSIONS_SCRIPT = Join-Path $SCRIPT_DIR "PowerBI-ReportPermissions.ps1"
$EMAIL_NOTIFICATION_SCRIPT = Join-Path $SCRIPT_DIR "PowerBI-EmailNotification.ps1"

# ===================================================================
# LOAD ENVIRONMENT VARIABLES FROM .env FILE
# ===================================================================
$ENV_LOADER = Join-Path $SCRIPT_DIR "PowerBI-EnvLoader.ps1"
if (Test-Path $ENV_LOADER) {
    . $ENV_LOADER
} else {
    Write-Warning "PowerBI-EnvLoader.ps1 not found. Some default values may not be loaded from .env file."
}

# Helper function to get environment variable with default
function Get-EnvValue {
    param(
        [Parameter(Mandatory=$true)]
        [string]$Key,
        [string]$DefaultValue = ""
    )
    $value = [System.Environment]::GetEnvironmentVariable($Key, [System.EnvironmentVariableTarget]::Process)
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $DefaultValue
    }
    return $value
}

# ===================================================================
# CONFIG PATH PERSISTENCE
# ===================================================================

function Get-LastUsedConfigPath {
    <#
    .SYNOPSIS
    Retrieves the last used config path from local user settings
    #>
    $localConfigDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
    $settingsFile = Join-Path $localConfigDir "last_config_path.txt"
    
    if (Test-Path $settingsFile) {
        try {
            $lastPath = Get-Content $settingsFile -Raw -ErrorAction Stop | ForEach-Object { $_.Trim() }
            if (![string]::IsNullOrWhiteSpace($lastPath) -and (Test-Path $lastPath)) {
                return $lastPath
            }
        }
        catch {
            # If file is corrupted or can't be read, return null to use default
        }
    }
    return $null
}

function Get-ConfigPath {
    <#
    .SYNOPSIS
    Gets the config path - uses persisted path if available, otherwise default from .env
    #>
    $lastUsedPath = Get-LastUsedConfigPath
    if ($lastUsedPath) {
        return $lastUsedPath
    } else {
        # Get default path from .env file (REQUIRED - no hardcoded fallback)
        $defaultConfigPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
        if ([string]::IsNullOrWhiteSpace($defaultConfigPath)) {
            Write-Error "DEFAULT_CONFIG_PATH is not set in .env file. Please create a .env file based on .env.example and set DEFAULT_CONFIG_PATH."
            return $null
        }
        return $defaultConfigPath
    }
}

# ===================================================================
# FUNCTIONS
# ===================================================================

function Test-IsAdministrator {
    try {
        $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Show-CredentialDialog {
    $credentialTarget = "PBI_Backup_Shared"
    $configPath = Get-ConfigPath

    # Read current state
    $currentUser = ""
    $lastUpdated = ""
    try {
        $stored = Get-Command -Name Get-StoredCredential -ErrorAction SilentlyContinue
        if ($stored) {
            $cred = Get-StoredCredential -Target $credentialTarget -ErrorAction SilentlyContinue
            if ($cred) { $currentUser = $cred.UserName }
        }
    } catch {}
    if (-not $currentUser -and (Test-Path $configPath)) {
        try {
            $cfg = Import-Clixml -Path $configPath
            if ($cfg -and $cfg.GlobalSettings -and $cfg.GlobalSettings.SharedCredentials) {
                $currentUser = $cfg.GlobalSettings.SharedCredentials.UserName
                $lastUpdated = $cfg.GlobalSettings.SharedCredentials.LastUpdated
            }
        } catch {}
    }

    # Build small GUI
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Manage Shared Credentials"
    $form.Size = New-Object System.Drawing.Size(520, 280)
    $form.StartPosition = 'CenterParent'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.BackColor = [System.Drawing.Color]::White

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "Shared credentials used for ALL Power BI servers"
    $lblTitle.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = New-Object System.Drawing.Point(20, 15)
    $lblTitle.Size = New-Object System.Drawing.Size(470, 20)
    $form.Controls.Add($lblTitle)

    $userDisplay = if ([string]::IsNullOrWhiteSpace($currentUser)) { "<none>" } else { $currentUser }
    $lblUser = New-Object System.Windows.Forms.Label
    $lblUser.Text = "Current user: " + $userDisplay
    $lblUser.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblUser.Location = New-Object System.Drawing.Point(20, 50)
    $lblUser.Size = New-Object System.Drawing.Size(470, 20)
    $form.Controls.Add($lblUser)

    $updatedDisplay = if ([string]::IsNullOrWhiteSpace($lastUpdated)) { "<unknown>" } else { $lastUpdated }
    $lblUpdated = New-Object System.Windows.Forms.Label
    $lblUpdated.Text = "Last updated: " + $updatedDisplay
    $lblUpdated.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblUpdated.Location = New-Object System.Drawing.Point(20, 75)
    $lblUpdated.Size = New-Object System.Drawing.Size(470, 20)
    $form.Controls.Add($lblUpdated)

    # Error status label
    $lblErrorStatus = New-Object System.Windows.Forms.Label
    $lblErrorStatus.Text = ""
    $lblErrorStatus.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Regular)
    $lblErrorStatus.Location = New-Object System.Drawing.Point(20, 100)
    $lblErrorStatus.Size = New-Object System.Drawing.Size(470, 30)
    $lblErrorStatus.ForeColor = [System.Drawing.Color]::Red
    $lblErrorStatus.BackColor = [System.Drawing.Color]::Transparent
    $lblErrorStatus.AutoSize = $false
    $lblErrorStatus.Visible = $false
    $form.Controls.Add($lblErrorStatus)

    $btnUpdate = New-Object System.Windows.Forms.Button
    $btnUpdate.Text = "Update Credentials"
    $btnUpdate.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnUpdate.Location = New-Object System.Drawing.Point(20, 140)
    $btnUpdate.Size = New-Object System.Drawing.Size(160, 35)
    $btnUpdate.BackColor = [System.Drawing.Color]::DodgerBlue
    $btnUpdate.ForeColor = [System.Drawing.Color]::White
    $btnUpdate.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $form.Controls.Add($btnUpdate)

    $btnRemove = New-Object System.Windows.Forms.Button
    $btnRemove.Text = "Remove Credentials"
    $btnRemove.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnRemove.Location = New-Object System.Drawing.Point(190, 140)
    $btnRemove.Size = New-Object System.Drawing.Size(160, 35)
    $btnRemove.BackColor = [System.Drawing.Color]::IndianRed
    $btnRemove.ForeColor = [System.Drawing.Color]::White
    $btnRemove.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $form.Controls.Add($btnRemove)

    $btnCloseDlg = New-Object System.Windows.Forms.Button
    $btnCloseDlg.Text = 'Close'
    $btnCloseDlg.Location = New-Object System.Drawing.Point(360, 140)
    $btnCloseDlg.Size = New-Object System.Drawing.Size(120, 35)
    $btnCloseDlg.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $form.Controls.Add($btnCloseDlg)

    # Handlers
    $btnCloseDlg.Add_Click({ $form.Close() })

    $btnUpdate.Add_Click({
        # Clear previous error message
        $lblErrorStatus.Text = ""
        $lblErrorStatus.Visible = $false
        
        $credential = $null
        try {
            $credential = Get-Credential -Message "Enter shared credentials for all Power BI servers"
            if (-not $credential) { 
                return 
            }

            $credentialSaved = $false
            $setCmd = Get-Command -Name Set-StoredCredential -ErrorAction SilentlyContinue
            $newCmd = Get-Command -Name New-StoredCredential -ErrorAction SilentlyContinue

            # Try LocalMachine persistence first
            if ($setCmd) {
                try {
                    Set-StoredCredential -Target $credentialTarget -Credential $credential -Persist LocalMachine -ErrorAction Stop
                    $credentialSaved = $true
                } catch {
                    $errorMessages += "LocalMachine: $($_.Exception.Message)"
                }
            } 
            
            if (-not $credentialSaved -and $newCmd) {
                try {
                    $net = $credential.GetNetworkCredential()
                    New-StoredCredential -Target $credentialTarget -UserName $net.UserName -Password $net.Password -Persist LocalMachine -ErrorAction Stop | Out-Null
                    $credentialSaved = $true
                } catch {
                    $errorMessages += "LocalMachine (New): $($_.Exception.Message)"
                }
            }

            # Try Enterprise persistence if LocalMachine failed
            if (-not $credentialSaved) {
                if ($setCmd) {
                    try {
                        Set-StoredCredential -Target $credentialTarget -Credential $credential -Persist Enterprise -ErrorAction Stop
                        $credentialSaved = $true
                    } catch {
                        $errorMessages += "Enterprise: $($_.Exception.Message)"
                    }
                } elseif ($newCmd) {
                    try {
                        $net = $credential.GetNetworkCredential()
                        New-StoredCredential -Target $credentialTarget -UserName $net.UserName -Password $net.Password -Persist Enterprise -ErrorAction Stop | Out-Null
                        $credentialSaved = $true
                    } catch {
                        $errorMessages += "Enterprise (New): $($_.Exception.Message)"
                    }
                }
            }

            # Fallback to XML file if credential manager failed
            if (-not $credentialSaved) {
                $localCredDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
                if (-not (Test-Path $localCredDir)) { 
                    try {
                        New-Item -ItemType Directory -Path $localCredDir -Force | Out-Null 
                    } catch {
                        $errorMsg = "Failed to create credential directory: $($_.Exception.Message)"
                        $lblErrorStatus.Text = $errorMsg
                        $lblErrorStatus.Visible = $true
                        $lblErrorStatus.ForeColor = [System.Drawing.Color]::Red
                        return
                    }
                }
                $credFile = Join-Path $localCredDir "shared.cred.xml"
                try {
                    $credential | Export-Clixml -Path $credFile -ErrorAction Stop
                    $credentialSaved = $true
                    $lblErrorStatus.Text = "Warning: Credentials saved to XML file (less secure than Credential Manager)"
                    $lblErrorStatus.ForeColor = [System.Drawing.Color]::Orange
                    $lblErrorStatus.Visible = $true
                } catch {
                    $errorMsg = "Failed to save credentials: $($_.Exception.Message)"
                    $lblErrorStatus.Text = $errorMsg
                    $lblErrorStatus.Visible = $true
                    $lblErrorStatus.ForeColor = [System.Drawing.Color]::Red
                    return
                }
            } else {
                # Success - show in green
                $lblErrorStatus.Text = "✓ Credentials saved successfully!"
                $lblErrorStatus.ForeColor = [System.Drawing.Color]::Green
                $lblErrorStatus.Visible = $true
            }

            # Update config file
            if ($credential -and (Test-Path $configPath)) {
                try {
                    $servers = Import-Clixml -Path $configPath
                    if (-not $servers.GlobalSettings) {
                        $servers.GlobalSettings = @{}
                    }
                    if (-not $servers.GlobalSettings.SharedCredentials) {
                        $servers.GlobalSettings.SharedCredentials = @{}
                    }
                    $servers.GlobalSettings.SharedCredentials.UserName = $credential.UserName
                    $servers.GlobalSettings.SharedCredentials.IsConfigured = $true
                    $servers.GlobalSettings.SharedCredentials.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                    $servers.GlobalSettings.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                    $servers | Export-Clixml -Path $configPath
                } catch {
                    $warningMsg = "Warning: Failed to update config file: $($_.Exception.Message)"
                    if ($lblErrorStatus.Visible -and $lblErrorStatus.ForeColor -eq [System.Drawing.Color]::Green) {
                        # If we already showed success, append the warning
                        $lblErrorStatus.Text = $lblErrorStatus.Text + "`n" + $warningMsg
                        $lblErrorStatus.ForeColor = [System.Drawing.Color]::Orange
                    } else {
                        $lblErrorStatus.Text = $warningMsg
                        $lblErrorStatus.ForeColor = [System.Drawing.Color]::Orange
                        $lblErrorStatus.Visible = $true
                    }
                }
            }

            # Update UI
            if ($credential) {
                $lblUser.Text = "Current user: " + $credential.UserName
                $lblUpdated.Text = "Last updated: " + (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            }
            
            # Calculate and save report access summary after credentials are saved
            if ($credentialSaved -and (Test-Path $configPath)) {
                try {
                    Write-Host "`n=== Calculating Report Access Summary ===" -ForegroundColor Cyan
                    $connectionScriptPath = Join-Path $SCRIPT_DIR "PowerBI-ConnectionStrings.ps1"
                    if (Test-Path $connectionScriptPath) {
                        # Dot-source to get the functions
                        . $connectionScriptPath -LoadFunctionsOnly
                        
                        # Calculate summary
                        $summary = Get-ReportAccessSummary -ConfigPath $configPath
                        if ($summary) {
                            Save-ReportAccessSummary -ConfigPath $configPath -Summary $summary
                        }
                    }
                } catch {
                    Write-Host "  ⚠ Could not calculate report access summary: $($_.Exception.Message)" -ForegroundColor Yellow
                }
            }

            # Refresh main form status labels
            if (Get-Command -Name "Update-AllStatusLabels" -ErrorAction SilentlyContinue) {
                Update-AllStatusLabels
            }
        }
        catch {
            $errorMsg = "Error: $($_.Exception.Message)"
            $lblErrorStatus.Text = $errorMsg
            $lblErrorStatus.Visible = $true
            $lblErrorStatus.ForeColor = [System.Drawing.Color]::Red
        }
    })

    $btnRemove.Add_Click({
        $confirm = [System.Windows.Forms.MessageBox]::Show("Remove shared credentials?\nThis will delete them from Credential Manager and local XML.", "Confirm", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
        if ($confirm -eq [System.Windows.Forms.DialogResult]::Yes) {
            Remove-SharedCredential
            $lblUser.Text = "Current user: <none>"
            $lblUpdated.Text = "Last updated: " + (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            # Refresh main form status labels
            if (Get-Command -Name "Update-AllStatusLabels" -ErrorAction SilentlyContinue) {
                Update-AllStatusLabels
            }
        }
    })

    [void]$form.ShowDialog()
}

function Test-CredentialExists {
    $credentialTarget = "PBI_Backup_Shared"
    $configPath = Get-ConfigPath
    $localCredDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
    $credFile = Join-Path $localCredDir "shared.cred.xml"

    # Check Windows Credential Manager
    try {
        $stored = Get-Command -Name Get-StoredCredential -ErrorAction SilentlyContinue
        if ($stored) {
            $cred = Get-StoredCredential -Target $credentialTarget -ErrorAction SilentlyContinue
            if ($cred -and -not [string]::IsNullOrWhiteSpace($cred.UserName)) {
                return $true
            }
        }
    } catch {}

    # Check config file
    if (Test-Path $configPath) {
        try {
            $cfg = Import-Clixml -Path $configPath
            if ($cfg -and $cfg.GlobalSettings -and $cfg.GlobalSettings.SharedCredentials) {
                if ($cfg.GlobalSettings.SharedCredentials.IsConfigured -and -not [string]::IsNullOrWhiteSpace($cfg.GlobalSettings.SharedCredentials.UserName)) {
                    return $true
                }
            }
        } catch {}
    }

    # Check local XML fallback
    if (Test-Path $credFile) {
        try {
            $localCred = Import-Clixml -Path $credFile
            if ($localCred -and -not [string]::IsNullOrWhiteSpace($localCred.UserName)) {
                return $true
            }
        } catch {}
    }

    return $false
}

function Test-ServersConfigured {
    <#
    .SYNOPSIS
    Checks if any Power BI servers are configured
    #>
    $configPath = Get-ConfigPath
    
    if (-not (Test-Path $configPath)) {
        return $false
    }
    
    try {
        $cfg = Import-Clixml -Path $configPath
        if ($cfg -and $cfg.Servers -and $cfg.Servers.Count -gt 0) {
            return $true
        }
    } catch {}
    
    return $false
}

function Test-BackupRootConfigured {
    <#
    .SYNOPSIS
    Checks if backup root path is configured
    #>
    $configPath = Get-ConfigPath
    
    if (-not (Test-Path $configPath)) {
        return $false
    }
    
    try {
        $cfg = Import-Clixml -Path $configPath
        if ($cfg -and $cfg.GlobalSettings -and $cfg.GlobalSettings.BackupRoot) {
            $backupRoot = $cfg.GlobalSettings.BackupRoot.Trim()
            if (-not [string]::IsNullOrWhiteSpace($backupRoot)) {
                return $true
            }
        }
    } catch {}
    
    return $false
}

function Test-TaskSchedulerConfigured {
    <#
    .SYNOPSIS
    Checks if Task Scheduler is configured for Power BI backup
    #>
    $taskName = "PBI Report Server Backup"
    
    try {
        $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
        if ($task) {
            return $true
        }
    } catch {}
    
    return $false
}

function Test-EmailConfigured {
    <#
    .SYNOPSIS
    Checks if email is configured
    #>
    try {
        $emailModulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Email\PowerBI-Email.psd1"
        if (-not (Test-Path $emailModulePath)) {
            $emailModulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Email\PowerBI-Email.psm1"
        }
        if (Test-Path $emailModulePath) {
            Import-Module $emailModulePath -Force -ErrorAction SilentlyContinue
            if (Get-Command -Name "Import-EmailConfig" -ErrorAction SilentlyContinue) {
                $emailConfig = Import-EmailConfig
                if ($emailConfig -and $emailConfig.Recipients.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($emailConfig.FromEmail)) {
                    return $true
                }
            }
        }
    } catch {}
    
    return $false
}

function Get-ConfigurationStatus {
    <#
    .SYNOPSIS
    Returns the overall configuration status with appropriate message
    .OUTPUTS
    PSCustomObject with Status (string) and Color (System.Drawing.Color)
    #>
    $credentialExists = Test-CredentialExists
    $serversConfigured = Test-ServersConfigured
    $backupRootConfigured = Test-BackupRootConfigured
    
    # Priority order: check if nothing is set, then check individual issues
    if (-not $credentialExists -and -not $serversConfigured -and -not $backupRootConfigured) {
        return @{
            Status = "Please set configuration Power BI"
            Color = [System.Drawing.Color]::MediumVioletRed
        }
    }
    
    if (-not $serversConfigured) {
        return @{
            Status = "Please add server in the configuration Power BI"
            Color = [System.Drawing.Color]::MediumVioletRed
        }
    }
    
    if (-not $backupRootConfigured) {
        return @{
            Status = "Please input the root path"
            Color = [System.Drawing.Color]::MediumVioletRed
        }
    }
    
    if (-not $credentialExists) {
        return @{
            Status = "Please add your credential in credential management"
            Color = [System.Drawing.Color]::MediumVioletRed
        }
    }
    
    # All checks passed
    return @{
        Status = "Power BI Backup Configuration set successfully"
        Color = [System.Drawing.Color]::Green
    }
}

function Remove-SharedCredential {
    Write-Host "`n=== REMOVE SHARED CREDENTIALS ===" -ForegroundColor Yellow
    $credentialTarget = "PBI_Backup_Shared"
    $configPath = Get-ConfigPath

    try {
        # Try to remove from Windows Credential Manager first
        $removeCmd = Get-Command -Name Remove-StoredCredential -ErrorAction SilentlyContinue
        if ($removeCmd) {
            Remove-StoredCredential -Target $credentialTarget -ErrorAction SilentlyContinue
            Write-Host "Removed credentials from Windows Credential Manager" -ForegroundColor Green
        } else {
            # Fallback to cmdkey if module cmdlets are not present
            cmdkey.exe /delete:$credentialTarget | Out-Null
            Write-Host "Removed credentials using cmdkey" -ForegroundColor Green
        }
    }
    catch {
        Write-Host "[WARNING] Could not remove from Credential Manager: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    # Remove XML fallback file if present
    try {
        $localCredDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
        $credFile = Join-Path $localCredDir "shared.cred.xml"
        if (Test-Path $credFile) {
            Remove-Item -Path $credFile -Force -ErrorAction SilentlyContinue
            Write-Host "Deleted local XML credential file: $credFile" -ForegroundColor Yellow
        }
    }
    catch {
        Write-Host "[WARNING] Could not delete local XML credential file: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    # Update config flags if config exists
    try {
        if (Test-Path $configPath) {
            $servers = Import-Clixml -Path $configPath
            if ($servers -and $servers.GlobalSettings -and $servers.GlobalSettings.SharedCredentials) {
                $servers.GlobalSettings.SharedCredentials.UserName = ""
                $servers.GlobalSettings.SharedCredentials.IsConfigured = $false
                $servers.GlobalSettings.SharedCredentials.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                $servers.GlobalSettings.LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                $servers | Export-Clixml -Path $configPath
                Write-Host "Updated configuration to reflect removed credentials" -ForegroundColor Green
            }
        }
    }
    catch {
        Write-Host "[WARNING] Could not update config after credential removal: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    [System.Windows.Forms.MessageBox]::Show("Shared credentials removed.", "Done", 'OK', 'Information') | Out-Null
}

# ===================================================================
# MAIN GUI
# ===================================================================

# ===================================================================
# THEME MANAGEMENT
# ===================================================================

function Get-SystemTheme {
    <#
    .SYNOPSIS
    Detects system theme preference (light/dark)
    #>
    try {
        # Check registry for system theme (Windows 10/11)
        $themeKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"
        if (Test-Path $themeKey) {
            $appsUseLightTheme = Get-ItemProperty -Path $themeKey -Name "AppsUseLightTheme" -ErrorAction SilentlyContinue
            if ($appsUseLightTheme -and $appsUseLightTheme.AppsUseLightTheme -eq 0) {
                return "Dark"
            }
        }
    }
    catch {
        # Fallback to light theme
    }
    return "Light"
}

function Get-ThemeColors {
    <#
    .SYNOPSIS
    Gets color scheme based on theme
    #>
    param([string]$Theme = "Light")
    
    if ($Theme -eq "Dark") {
        return @{
            Background = [System.Drawing.Color]::FromArgb(32, 32, 32)
            Foreground = [System.Drawing.Color]::White
            PanelBackground = [System.Drawing.Color]::FromArgb(45, 45, 45)
            ButtonHover = [System.Drawing.Color]::FromArgb(60, 60, 60)
        }
    }
    else {
        return @{
            Background = [System.Drawing.Color]::White
            Foreground = [System.Drawing.Color]::Black
            PanelBackground = [System.Drawing.Color]::WhiteSmoke
            ButtonHover = [System.Drawing.Color]::LightGray
        }
    }
}

# Load theme preference (check saved preference first, then system)
$themeFile = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config\theme.txt"
if (Test-Path $themeFile) {
    try {
        $savedTheme = Get-Content $themeFile -Raw -ErrorAction Stop | ForEach-Object { $_.Trim() }
        if ($savedTheme -eq "Dark" -or $savedTheme -eq "Light") {
            $script:CurrentTheme = $savedTheme
        } else {
            $script:CurrentTheme = Get-SystemTheme
        }
    }
    catch {
        $script:CurrentTheme = Get-SystemTheme
    }
} else {
    $script:CurrentTheme = Get-SystemTheme
}
$script:ThemeColors = Get-ThemeColors -Theme $script:CurrentTheme

# ===================================================================
# TOOLTIP MANAGEMENT
# ===================================================================

$script:ToolTip = New-Object System.Windows.Forms.ToolTip
$script:ToolTip.IsBalloon = $false
$script:ToolTip.ShowAlways = $true
$script:ToolTip.AutoPopDelay = 5000

function Add-ToolTip {
    <#
    .SYNOPSIS
    Adds a tooltip to a control
    #>
    param(
        [System.Windows.Forms.Control]$Control,
        [string]$Text
    )
    $script:ToolTip.SetToolTip($Control, $Text)
}

# ===================================================================
# ERROR MESSAGE IMPROVEMENTS
# ===================================================================

function Show-UserFriendlyError {
    <#
    .SYNOPSIS
    Shows a user-friendly error dialog with troubleshooting information
    #>
    param(
        [string]$Title,
        [string]$ErrorMessage,
        [string]$WhatWentWrong = "",
        [string]$HowToFix = "",
        [string]$TroubleshootingLink = ""
    )
    
    $errorForm = New-Object System.Windows.Forms.Form
    $errorForm.Text = $Title
    $errorForm.Size = New-Object System.Drawing.Size(600, 400)
    $errorForm.StartPosition = 'CenterParent'
    $errorForm.FormBorderStyle = 'FixedDialog'
    $errorForm.MaximizeBox = $false
    $errorForm.BackColor = $script:ThemeColors.Background
    $errorForm.ForeColor = $script:ThemeColors.Foreground
    
    # Error icon and message
    $lblError = New-Object System.Windows.Forms.Label
    $lblError.Text = "⚠ " + $ErrorMessage
    $lblError.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $lblError.Location = New-Object System.Drawing.Point(20, 20)
    $lblError.Size = New-Object System.Drawing.Size(560, 30)
    $lblError.ForeColor = [System.Drawing.Color]::Red
    $errorForm.Controls.Add($lblError)
    
    # What went wrong
    if ($WhatWentWrong) {
        $lblWhat = New-Object System.Windows.Forms.Label
        $lblWhat.Text = "What went wrong:"
        $lblWhat.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
        $lblWhat.Location = New-Object System.Drawing.Point(20, 60)
        $lblWhat.Size = New-Object System.Drawing.Size(560, 20)
        $errorForm.Controls.Add($lblWhat)
        
        $txtWhat = New-Object System.Windows.Forms.TextBox
        $txtWhat.Text = $WhatWentWrong
        $txtWhat.Multiline = $true
        $txtWhat.ReadOnly = $true
        $txtWhat.ScrollBars = 'Vertical'
        $txtWhat.Location = New-Object System.Drawing.Point(20, 85)
        $txtWhat.Size = New-Object System.Drawing.Size(560, 80)
        $errorForm.Controls.Add($txtWhat)
    }
    
    # How to fix
    if ($HowToFix) {
        $lblFix = New-Object System.Windows.Forms.Label
        $lblFix.Text = "How to fix:"
        $lblFix.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
        $lblFix.Location = New-Object System.Drawing.Point(20, 175)
        $lblFix.Size = New-Object System.Drawing.Size(560, 20)
        $errorForm.Controls.Add($lblFix)
        
        $txtFix = New-Object System.Windows.Forms.TextBox
        $txtFix.Text = $HowToFix
        $txtFix.Multiline = $true
        $txtFix.ReadOnly = $true
        $txtFix.ScrollBars = 'Vertical'
        $txtFix.Location = New-Object System.Drawing.Point(20, 200)
        $txtFix.Size = New-Object System.Drawing.Size(560, 100)
        $errorForm.Controls.Add($txtFix)
    }
    
    # Troubleshooting link
    if ($TroubleshootingLink) {
        $lblLink = New-Object System.Windows.Forms.Label
        $lblLink.Text = "For more help, see: $TroubleshootingLink"
        $lblLink.Location = New-Object System.Drawing.Point(20, 310)
        $lblLink.Size = New-Object System.Drawing.Size(560, 20)
        $lblLink.ForeColor = [System.Drawing.Color]::Blue
        $lblLink.Cursor = [System.Windows.Forms.Cursors]::Hand
        $errorForm.Controls.Add($lblLink)
    }
    
    # OK button
    $btnOK = New-Object System.Windows.Forms.Button
    $btnOK.Text = "OK"
    $btnOK.Location = New-Object System.Drawing.Point(260, 340)
    $btnOK.Size = New-Object System.Drawing.Size(80, 30)
    $btnOK.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $errorForm.Controls.Add($btnOK)
    $errorForm.AcceptButton = $btnOK
    
    $errorForm.ShowDialog() | Out-Null
}

# ===================================================================
# MAIN GUI
# ===================================================================

# Create main form
$form = New-Object System.Windows.Forms.Form
$form.Text = "Power BI Backup Launcher"
$form.Size = New-Object System.Drawing.Size(650, 560)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.BackColor = $script:ThemeColors.Background
$form.ForeColor = $script:ThemeColors.Foreground

# Title
$title = New-Object System.Windows.Forms.Label
$title.Text = "Power BI Backup and Schedule Manager"
$title.Font = New-Object System.Drawing.Font('Segoe UI', 16, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = [System.Drawing.Color]::MidnightBlue
$title.Location = New-Object System.Drawing.Point(0, 20)
$title.Size = New-Object System.Drawing.Size(650, 35)
$title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
$form.Controls.Add($title)

# Subtitle
<# $subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = "Quick Access to Backup Tools"
$subtitle.Font = New-Object System.Drawing.Font('Segoe UI', 10)
$subtitle.ForeColor = [System.Drawing.Color]::DarkSlateGray
$subtitle.Location = New-Object System.Drawing.Point(0, 60)
$subtitle.Size = New-Object System.Drawing.Size(600, 25)
$subtitle.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
$form.Controls.Add($subtitle) #>

# Theme toggle button (top right)
$btnTheme = New-Object System.Windows.Forms.Button
$btnTheme.Text = if ($script:CurrentTheme -eq "Dark") { "☀️ Light" } else { "🌙 Dark" }
$btnTheme.Location = New-Object System.Drawing.Point(550, 25)
$btnTheme.Size = New-Object System.Drawing.Size(80, 30)
$btnTheme.Font = New-Object System.Drawing.Font('Segoe UI', 8)
$form.Controls.Add($btnTheme)

$btnTheme.Add_Click({
    # Toggle theme
    if ($script:CurrentTheme -eq "Dark") {
        $script:CurrentTheme = "Light"
        $btnTheme.Text = "🌙 Dark"
    } else {
        $script:CurrentTheme = "Dark"
        $btnTheme.Text = "☀️ Light"
    }
    
    # Update theme colors
    $script:ThemeColors = Get-ThemeColors -Theme $script:CurrentTheme
    
    # Apply theme to form
    $form.BackColor = $script:ThemeColors.Background
    $form.ForeColor = $script:ThemeColors.Foreground
    $buttonPanel.BackColor = $script:ThemeColors.PanelBackground
    
    # Save theme preference
    $themeFile = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config\theme.txt"
    $script:CurrentTheme | Out-File -FilePath $themeFile -Encoding UTF8 -NoNewline -ErrorAction SilentlyContinue
})

# Buttons section
# Title ends at y=55, so button panel starts at y=75 (20px margin)
# 3 rows x 2 columns layout:
# Row 1: Credentials (30px from top) | Configuration (30px from top)
# Row 2: Connection Strings (100px from top) | Task Scheduler (100px from top)
# Row 3: Report Permissions (170px from top) | Email Configuration (170px from top)
# Each button: 55px height, 10px spacing between rows
# Button panel height: 170 + 55 + 30 = 255px (30px top margin, 30px bottom margin)
# Status labels start at y=350 (75+255+20)
$buttonPanel = New-Object System.Windows.Forms.Panel
$buttonPanel.Location = New-Object System.Drawing.Point(50, 75)
$buttonPanel.Size = New-Object System.Drawing.Size(550, 255)
$buttonPanel.BackColor = $script:ThemeColors.PanelBackground
$buttonPanel.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$form.Controls.Add($buttonPanel)

# Row 1: Credentials button (left) - First
$btnCredentials = New-Object System.Windows.Forms.Button
$btnCredentials.Text = "Manage Credentials"
$btnCredentials.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$btnCredentials.Location = New-Object System.Drawing.Point(30, 30)
$btnCredentials.Size = New-Object System.Drawing.Size(240, 55)
$btnCredentials.BackColor = [System.Drawing.Color]::DarkOrange
$btnCredentials.ForeColor = [System.Drawing.Color]::White
$btnCredentials.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnCredentials.FlatAppearance.BorderSize = 0
$buttonPanel.Controls.Add($btnCredentials)
Add-ToolTip -Control $btnCredentials -Text "Configure shared credentials for all Power BI servers. These credentials will be used to access all configured servers."

# Row 1: Configuration button (right) - Second
$btnConfiguration = New-Object System.Windows.Forms.Button
$btnConfiguration.Text = "Power BI Backup Configuration"
$btnConfiguration.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$btnConfiguration.Location = New-Object System.Drawing.Point(280, 30)
$btnConfiguration.Size = New-Object System.Drawing.Size(240, 55)
$btnConfiguration.BackColor = [System.Drawing.Color]::ForestGreen
$btnConfiguration.ForeColor = [System.Drawing.Color]::White
$btnConfiguration.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnConfiguration.FlatAppearance.BorderSize = 0
$buttonPanel.Controls.Add($btnConfiguration)
Add-ToolTip -Control $btnConfiguration -Text "Add Power BI servers and configure backup settings. Requires credentials to be set first."

# Row 2: Connection Strings button (left) - Third
$btnConnectionStrings = New-Object System.Windows.Forms.Button
$btnConnectionStrings.Text = "Connection Strings Extractor"
$btnConnectionStrings.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$btnConnectionStrings.Location = New-Object System.Drawing.Point(30, 100)
$btnConnectionStrings.Size = New-Object System.Drawing.Size(240, 55)
$btnConnectionStrings.BackColor = [System.Drawing.Color]::Purple
$btnConnectionStrings.ForeColor = [System.Drawing.Color]::White
$btnConnectionStrings.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnConnectionStrings.FlatAppearance.BorderSize = 0
$buttonPanel.Controls.Add($btnConnectionStrings)
Add-ToolTip -Control $btnConnectionStrings -Text "Extract connection strings from reports and import to SQL Server. Requires credentials and server configuration."

# Row 2: Task Scheduler button (right) - Fourth
$btnTaskScheduler = New-Object System.Windows.Forms.Button
$btnTaskScheduler.Text = "Task Scheduler"
$btnTaskScheduler.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$btnTaskScheduler.Location = New-Object System.Drawing.Point(280, 100)
$btnTaskScheduler.Size = New-Object System.Drawing.Size(240, 55)
$btnTaskScheduler.BackColor = [System.Drawing.Color]::DodgerBlue
$btnTaskScheduler.ForeColor = [System.Drawing.Color]::White
$btnTaskScheduler.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnTaskScheduler.FlatAppearance.BorderSize = 0
$buttonPanel.Controls.Add($btnTaskScheduler)
Add-ToolTip -Control $btnTaskScheduler -Text "Schedule automated backups using Windows Task Scheduler. Create daily, weekly, or hourly backup tasks."

# Row 3: Report Permissions button (left) - Fifth
$btnReportPermissions = New-Object System.Windows.Forms.Button
$btnReportPermissions.Text = "Report Permissions Manager"
$btnReportPermissions.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$btnReportPermissions.Location = New-Object System.Drawing.Point(30, 170)
$btnReportPermissions.Size = New-Object System.Drawing.Size(240, 55)
$btnReportPermissions.BackColor = [System.Drawing.Color]::DarkMagenta
$btnReportPermissions.ForeColor = [System.Drawing.Color]::White
$btnReportPermissions.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnReportPermissions.FlatAppearance.BorderSize = 0
$buttonPanel.Controls.Add($btnReportPermissions)
Add-ToolTip -Control $btnReportPermissions -Text "Manage user and group permissions for Power BI reports. Requires credentials and server configuration."

# Row 3: Email Configuration button (right) - Sixth
$btnEmail = New-Object System.Windows.Forms.Button
$btnEmail.Text = "Email Configuration"
$btnEmail.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$btnEmail.Location = New-Object System.Drawing.Point(280, 170)
$btnEmail.Size = New-Object System.Drawing.Size(240, 55)
$btnEmail.BackColor = [System.Drawing.Color]::Teal
$btnEmail.ForeColor = [System.Drawing.Color]::White
$btnEmail.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnEmail.FlatAppearance.BorderSize = 0
$buttonPanel.Controls.Add($btnEmail)
Add-ToolTip -Control $btnEmail -Text "Configure email notifications for backup summaries. Set recipients and email credentials."

# Status labels section (below button panel)
# Button panel ends at y=330 (75+255), so status labels start at y=350 (20px margin)
# Credential status label (first line)
$lblCredentialStatus = New-Object System.Windows.Forms.Label
$lblCredentialStatus.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Regular)
$lblCredentialStatus.Location = New-Object System.Drawing.Point(75, 350)
$lblCredentialStatus.Size = New-Object System.Drawing.Size(500, 25)
$lblCredentialStatus.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$form.Controls.Add($lblCredentialStatus)

# Configuration status label (second line)
$lblConfigurationStatus = New-Object System.Windows.Forms.Label
$lblConfigurationStatus.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Regular)
$lblConfigurationStatus.Location = New-Object System.Drawing.Point(75, 375)
$lblConfigurationStatus.Size = New-Object System.Drawing.Size(500, 25)
$lblConfigurationStatus.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$form.Controls.Add($lblConfigurationStatus)

# Task Scheduler status label (third line)
$lblTaskSchedulerStatus = New-Object System.Windows.Forms.Label
$lblTaskSchedulerStatus.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Regular)
$lblTaskSchedulerStatus.Location = New-Object System.Drawing.Point(75, 400)
$lblTaskSchedulerStatus.Size = New-Object System.Drawing.Size(500, 25)
$lblTaskSchedulerStatus.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$form.Controls.Add($lblTaskSchedulerStatus)

# Email status label (fourth line)
$lblEmailStatus = New-Object System.Windows.Forms.Label
$lblEmailStatus.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Regular)
$lblEmailStatus.Location = New-Object System.Drawing.Point(75, 425)
$lblEmailStatus.Size = New-Object System.Drawing.Size(500, 25)
$lblEmailStatus.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$form.Controls.Add($lblEmailStatus)

# Function to update credential status label
function Update-CredentialStatusLabel {
    $labelVar = Get-Variable -Name "lblCredentialStatus" -ErrorAction SilentlyContinue
    if (-not $labelVar) { return }
    
    $label = $labelVar.Value
    if (Test-CredentialExists) {
        $label.Text = ([char]0x2713) + " Credentials are configured"
        $label.ForeColor = [System.Drawing.Color]::Green
    } else {
        $label.Text = ([char]0x26A0) + " Please add your credential in credential management"
        $label.ForeColor = [System.Drawing.Color]::MediumVioletRed
    }
    
    $label.BackColor = [System.Drawing.Color]::Transparent
    $label.Padding = New-Object System.Windows.Forms.Padding(0, 0, 0, 0)
    $label.AutoSize = $false
}

# Function to update configuration status label
function Update-ConfigurationStatusLabel {
    $labelVar = Get-Variable -Name "lblConfigurationStatus" -ErrorAction SilentlyContinue
    if (-not $labelVar) { return }
    
    $label = $labelVar.Value
    $serversConfigured = Test-ServersConfigured
    $backupRootConfigured = Test-BackupRootConfigured
    
    if ($serversConfigured -and $backupRootConfigured) {
        $label.Text = ([char]0x2713) + " Power BI Backup Configuration set successfully"
        $label.ForeColor = [System.Drawing.Color]::Green
    } else {
        $label.Text = ([char]0x26A0) + " Please set configuration Power BI"
        $label.ForeColor = [System.Drawing.Color]::MediumVioletRed
    }
    
    $label.BackColor = [System.Drawing.Color]::Transparent
    $label.Padding = New-Object System.Windows.Forms.Padding(0, 0, 0, 0)
    $label.AutoSize = $false
}

# Function to update task scheduler status label
function Update-TaskSchedulerStatusLabel {
    $labelVar = Get-Variable -Name "lblTaskSchedulerStatus" -ErrorAction SilentlyContinue
    if (-not $labelVar) { return }
    
    $label = $labelVar.Value
    if (Test-TaskSchedulerConfigured) {
        $label.Text = ([char]0x2713) + " Task Scheduler is configured"
        $label.ForeColor = [System.Drawing.Color]::Green
    } else {
        $label.Text = ([char]0x26A0) + " Task Scheduler is not configured"
        $label.ForeColor = [System.Drawing.Color]::MediumVioletRed
    }
    
    $label.BackColor = [System.Drawing.Color]::Transparent
    $label.Padding = New-Object System.Windows.Forms.Padding(0, 0, 0, 0)
    $label.AutoSize = $false
}

# Function to update email status label
function Update-EmailStatusLabel {
    $labelVar = Get-Variable -Name "lblEmailStatus" -ErrorAction SilentlyContinue
    if (-not $labelVar) { return }
    
    $label = $labelVar.Value
    if (Test-EmailConfigured) {
        $label.Text = ([char]0x2713) + " Email notifications are configured"
        $label.ForeColor = [System.Drawing.Color]::Green
    } else {
        $label.Text = ([char]0x26A0) + " Email notifications are not configured (optional)"
        $label.ForeColor = [System.Drawing.Color]::Gray
    }
    
    $label.BackColor = [System.Drawing.Color]::Transparent
    $label.Padding = New-Object System.Windows.Forms.Padding(0, 0, 0, 0)
    $label.AutoSize = $false
}

# Function to enable/disable Report Permissions button based on credentials AND configuration
function Update-ReportPermissionsButtonState {
    $buttonVar = Get-Variable -Name "btnReportPermissions" -ErrorAction SilentlyContinue
    if (-not $buttonVar) { return }
    
    $button = $buttonVar.Value
    $credentialExists = Test-CredentialExists
    $serversConfigured = Test-ServersConfigured
    $backupRootConfigured = Test-BackupRootConfigured
    $configComplete = $serversConfigured -and $backupRootConfigured
    
    # Button is enabled only if BOTH credentials AND configuration are set
    if ($credentialExists -and $configComplete) {
        $button.Enabled = $true
        $button.BackColor = [System.Drawing.Color]::DarkMagenta
    } else {
        $button.Enabled = $false
        $button.BackColor = [System.Drawing.Color]::Gray
    }
}

# Function to update all status labels
function Update-AllStatusLabels {
    Update-CredentialStatusLabel
    Update-ConfigurationStatusLabel
    Update-TaskSchedulerStatusLabel
    Update-EmailStatusLabel
    Update-ConnectionStringsButtonState
    Update-ConfigurationButtonState
    Update-ReportPermissionsButtonState
}

# Function to enable/disable ConnectionStrings button based on credentials AND configuration
function Update-ConnectionStringsButtonState {
    $buttonVar = Get-Variable -Name "btnConnectionStrings" -ErrorAction SilentlyContinue
    if (-not $buttonVar) { return }
    
    $button = $buttonVar.Value
    $credentialExists = Test-CredentialExists
    $serversConfigured = Test-ServersConfigured
    $backupRootConfigured = Test-BackupRootConfigured
    $configComplete = $serversConfigured -and $backupRootConfigured
    
    # Button is enabled only if BOTH credentials AND configuration are set
    if ($credentialExists -and $configComplete) {
        $button.Enabled = $true
        $button.BackColor = [System.Drawing.Color]::Purple
    } else {
        $button.Enabled = $false
        $button.BackColor = [System.Drawing.Color]::Gray
    }
}

# Function to enable/disable Configuration button based on credentials
function Update-ConfigurationButtonState {
    $buttonVar = Get-Variable -Name "btnConfiguration" -ErrorAction SilentlyContinue
    if (-not $buttonVar) { return }
    
    $button = $buttonVar.Value
    if (Test-CredentialExists) {
        $button.Enabled = $true
        $button.BackColor = [System.Drawing.Color]::ForestGreen
    } else {
        $button.Enabled = $false
        $button.BackColor = [System.Drawing.Color]::Gray
    }
}

# Initialize status labels and button states
Update-AllStatusLabels

# Close button
# Last status label ends at y=450 (425+25), so close button at y=470 (20px margin)
$btnClose = New-Object System.Windows.Forms.Button
$btnClose.Text = 'Close'
$btnClose.Location = New-Object System.Drawing.Point(275, 470)
$btnClose.Size = New-Object System.Drawing.Size(100, 35)
$btnClose.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$btnClose.FlatStyle = [System.Windows.Forms.FlatStyle]::Standard
$form.Controls.Add($btnClose)

# ===================================================================
# EVENT HANDLERS
# ===================================================================

$btnTaskScheduler.Add_Click({
    try {
        if (-not (Test-Path $TASK_SCHEDULER_SCRIPT)) {
            [System.Windows.Forms.MessageBox]::Show("Task Scheduler script not found: $TASK_SCHEDULER_SCRIPT", "Error", 'OK', 'Error') | Out-Null
            return
        }
        Write-Host "`n=== Launching Task Scheduler ===" -ForegroundColor Green
        $process = Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$TASK_SCHEDULER_SCRIPT`" -Show" -WindowStyle Normal -PassThru
        # Wait for the process to exit before refreshing status
        if ($process) {
            $process.WaitForExit()
            # Small delay to ensure any file system changes are synced
            Start-Sleep -Milliseconds 300
        }
        # Refresh status after task scheduler dialog closes
        Update-AllStatusLabels
    }
    catch {
        Show-UserFriendlyError -Title "Task Scheduler Error" `
            -ErrorMessage "Failed to launch Task Scheduler" `
            -WhatWentWrong "The Task Scheduler script could not be executed. This may be due to script permissions, missing files, or execution policy restrictions." `
            -HowToFix "1. Verify the script exists at: $TASK_SCHEDULER_SCRIPT`n2. Check execution policy: Set-ExecutionPolicy RemoteSigned -Scope CurrentUser`n3. Ensure you have permissions to run PowerShell scripts`n4. Check that PowerShell is installed and accessible" `
            -TroubleshootingLink "Docs\troubleshooting.md"
    }
})

$btnConfiguration.Add_Click({
    try {
        if (-not (Test-Path $PBI_DOWNLOAD_SCRIPT)) {
            [System.Windows.Forms.MessageBox]::Show("PowerBI Backup script not found: $PBI_DOWNLOAD_SCRIPT", "Error", 'OK', 'Error') | Out-Null
            return
        }
        Write-Host "`n=== Launching Power BI Backup Configuration ===" -ForegroundColor Green
        # Use the persisted config path - PowerBI-Backup.ps1 will also use its own persistence if no ConfigPath is provided
        # Since PowerBI-Backup.ps1 now has its own persistence, we can let it load the last used path automatically
        # But we can also pass it explicitly to ensure consistency
        $configPathToUse = Get-ConfigPath
        $process = Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PBI_DOWNLOAD_SCRIPT`" -Configuration -ConfigPath `"$configPathToUse`"" -WindowStyle Normal -PassThru
        # Wait for the process to exit before refreshing status
        if ($process) {
            $process.WaitForExit()
            # Small delay to ensure any file system changes are synced
            Start-Sleep -Milliseconds 300
        }
        # Refresh status after configuration dialog closes
        Update-AllStatusLabels
    }
    catch {
        Show-UserFriendlyError -Title "Configuration Error" `
            -ErrorMessage "Failed to launch Power BI Backup Configuration" `
            -WhatWentWrong "The configuration script could not be executed. This may be due to script permissions, missing files, or execution policy restrictions." `
            -HowToFix "1. Verify the script exists at: $PBI_DOWNLOAD_SCRIPT`n2. Check execution policy: Set-ExecutionPolicy RemoteSigned -Scope CurrentUser`n3. Ensure credentials are configured first`n4. Check that PowerShell is installed and accessible" `
            -TroubleshootingLink "Docs\troubleshooting.md"
    }
})

$btnCredentials.Add_Click({
    Show-CredentialDialog
    Update-AllStatusLabels
})

$btnConnectionStrings.Add_Click({
    # Check if configuration is set before allowing access
    $serversConfigured = Test-ServersConfigured
    $backupRootConfigured = Test-BackupRootConfigured
    $configComplete = $serversConfigured -and $backupRootConfigured
    
    if (-not $configComplete) {
        [System.Windows.Forms.MessageBox]::Show("Power BI Configuration is not set up.`n`nPlease configure Power BI servers and backup root path first using the 'Power BI Backup Configuration' button.", "Configuration Required", 'OK', 'Warning') | Out-Null
        return
    }
    
    try {
        if (-not (Test-Path $CONNECTION_STRINGS_SCRIPT)) {
            [System.Windows.Forms.MessageBox]::Show("Connection Strings script not found: $CONNECTION_STRINGS_SCRIPT", "Error", 'OK', 'Error') | Out-Null
            return
        }
        Write-Host "`n=== Launching Connection Strings Extractor ===" -ForegroundColor Green
        $configPathToUse = Get-ConfigPath
        Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$CONNECTION_STRINGS_SCRIPT`" -Show -ConfigPath `"$configPathToUse`"" -WindowStyle Normal | Out-Null
    }
    catch {
        Show-UserFriendlyError -Title "Connection Strings Error" `
            -ErrorMessage "Failed to launch Connection Strings Extractor" `
            -WhatWentWrong "The connection strings script could not be executed. This may be due to missing configuration, script permissions, or execution policy restrictions." `
            -HowToFix "1. Ensure credentials and servers are configured first`n2. Verify the script exists at: $CONNECTION_STRINGS_SCRIPT`n3. Check execution policy: Set-ExecutionPolicy RemoteSigned -Scope CurrentUser`n4. Verify you have access to the configured Power BI servers" `
            -TroubleshootingLink "Docs\troubleshooting.md"
    }
})

$btnReportPermissions.Add_Click({
    # Check if configuration is set before allowing access
    $serversConfigured = Test-ServersConfigured
    $backupRootConfigured = Test-BackupRootConfigured
    $configComplete = $serversConfigured -and $backupRootConfigured
    
    if (-not $configComplete) {
        [System.Windows.Forms.MessageBox]::Show("Power BI Configuration is not set up.`n`nPlease configure Power BI servers and backup root path first using the 'Power BI Backup Configuration' button.", "Configuration Required", 'OK', 'Warning') | Out-Null
        return
    }
    
    try {
        if (-not (Test-Path $REPORT_PERMISSIONS_SCRIPT)) {
            [System.Windows.Forms.MessageBox]::Show("Report Permissions script not found: $REPORT_PERMISSIONS_SCRIPT", "Error", 'OK', 'Error') | Out-Null
            return
        }
        Write-Host "`n=== Launching Report Permissions Manager ===" -ForegroundColor Green
        $configPathToUse = Get-ConfigPath
        Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$REPORT_PERMISSIONS_SCRIPT`" -Show -ConfigPath `"$configPathToUse`"" -WindowStyle Normal | Out-Null
    }
    catch {
        Show-UserFriendlyError -Title "Report Permissions Error" `
            -ErrorMessage "Failed to launch Report Permissions Manager" `
            -WhatWentWrong "The permissions script could not be executed. This may be due to missing configuration, script permissions, or execution policy restrictions." `
            -HowToFix "1. Ensure credentials and servers are configured first`n2. Verify the script exists at: $REPORT_PERMISSIONS_SCRIPT`n3. Check execution policy: Set-ExecutionPolicy RemoteSigned -Scope CurrentUser`n4. Verify you have permissions to manage report permissions on the server" `
            -TroubleshootingLink "Docs\troubleshooting.md"
    }
})

$btnEmail.Add_Click({
    try {
        if (-not (Test-Path $EMAIL_NOTIFICATION_SCRIPT)) {
            [System.Windows.Forms.MessageBox]::Show("Email Notification script not found: $EMAIL_NOTIFICATION_SCRIPT", "Error", 'OK', 'Error') | Out-Null
            return
        }
        
        # Verify email module exists
        $emailModulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Email\PowerBI-Email.psd1"
        if (-not (Test-Path $emailModulePath)) {
            $emailModulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Email\PowerBI-Email.psm1"
            if (-not (Test-Path $emailModulePath)) {
                [System.Windows.Forms.MessageBox]::Show("PowerBI-Email module not found at: $emailModulePath`n`nPlease ensure the module exists in the Modules\PowerBI-Email\ directory.", "Module Not Found", 'OK', 'Error') | Out-Null
                return
            }
        }
        
        Write-Host "`n=== Launching Email Configuration ===" -ForegroundColor Green
        
        # Get absolute paths
        $emailScriptPath = (Resolve-Path $EMAIL_NOTIFICATION_SCRIPT -ErrorAction Stop).Path
        $scriptDirPath = (Resolve-Path $SCRIPT_DIR -ErrorAction Stop).Path
        
        # Create a wrapper script that properly sets up the environment and shows errors
        $tempScript = Join-Path $env:TEMP "PBI_Email_Launcher_$(Get-Random).ps1"
        $tempScriptContent = @"
# Temporary launcher script for Email Configuration
`$ErrorActionPreference = 'Stop'
try {
    # Change to script directory so modules can be found
    Set-Location '$scriptDirPath'
    
    # Run the email notification script
    & '$emailScriptPath' -ShowDialog
}
catch {
    # Show error in a message box so user can see it
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show(
        "Error launching Email Configuration:`n`n`$(`$_.Exception.Message)`n`nPlease check:`n- PowerBI-Email module exists in Modules\PowerBI-Email\`n- PowerBI-Common module exists in Modules\PowerBI-Common\`n- Execution policy allows script execution",
        "Email Configuration Error",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
    exit 1
}
"@
        $tempScriptContent | Out-File -FilePath $tempScript -Encoding UTF8 -Force
        
        try {
            # Launch the script and wait for it to complete
            $process = Start-Process -FilePath "powershell.exe" `
                -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$tempScript`"" `
                -WorkingDirectory $scriptDirPath `
                -WindowStyle Normal -PassThru -ErrorAction Stop
            
            # Wait for the process to exit (email dialog is modal, so this waits for it to close)
            if ($process) {
                $process.WaitForExit()
                # Small delay to ensure any file system changes are synced
                Start-Sleep -Milliseconds 300
            }
        }
        finally {
            # Clean up temporary script
            if (Test-Path $tempScript) {
                Remove-Item -Path $tempScript -Force -ErrorAction SilentlyContinue
            }
        }
        
        # Refresh status after email dialog closes
        Update-AllStatusLabels
    }
    catch {
        $errorMessage = $_.Exception.Message
        Write-Host "Error launching Email Configuration: $errorMessage" -ForegroundColor Red
        Show-UserFriendlyError -Title "Email Configuration Error" `
            -ErrorMessage "Failed to launch Email Configuration" `
            -WhatWentWrong "The email notification script could not be executed. Error: $errorMessage" `
            -HowToFix "1. Verify the script exists at: $EMAIL_NOTIFICATION_SCRIPT`n2. Check execution policy: Set-ExecutionPolicy RemoteSigned -Scope CurrentUser`n3. Ensure you have permissions to run PowerShell scripts`n4. Check that PowerShell is installed and accessible`n5. Verify the PowerBI-Email module exists in Modules\PowerBI-Email\" `
            -TroubleshootingLink "Docs\troubleshooting.md"
    }
})

# Function to show report access checker GUI
function Show-ReportAccessChecker {
    param(
        [string]$ConfigPath
    )
    
    # Load config and servers
    if (-not (Test-Path $ConfigPath)) {
        [System.Windows.Forms.MessageBox]::Show("Configuration file not found: $ConfigPath", "Error", 'OK', 'Error') | Out-Null
        return
    }
    
    $config = Import-Clixml -Path $ConfigPath
    $servers = $config.Servers | Where-Object { $_ -and $_.Name -and ( $_.ReportServerUrl -or $_.ReportServerUri ) }
    
    if ($servers.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("No servers configured.", "No Servers", 'OK', 'Information') | Out-Null
        return
    }
    
    # Create form
    $checkForm = New-Object System.Windows.Forms.Form
    $checkForm.Text = "Report Access Checker"
    $checkForm.Size = New-Object System.Drawing.Size(900, 600)
    $checkForm.StartPosition = 'CenterScreen'
    $checkForm.BackColor = [System.Drawing.Color]::White
    
    # Title
    $title = New-Object System.Windows.Forms.Label
    $title.Text = "Report Access Checker - Checking all servers..."
    $title.Font = New-Object System.Drawing.Font('Segoe UI', 12, [System.Drawing.FontStyle]::Bold)
    $title.ForeColor = [System.Drawing.Color]::MidnightBlue
    $title.Location = New-Object System.Drawing.Point(20, 15)
    $title.Size = New-Object System.Drawing.Size(860, 25)
    $checkForm.Controls.Add($title)
    
    # Progress label
    $lblProgress = New-Object System.Windows.Forms.Label
    $lblProgress.Text = "Initializing..."
    $lblProgress.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblProgress.Location = New-Object System.Drawing.Point(20, 50)
    $lblProgress.Size = New-Object System.Drawing.Size(860, 20)
    $checkForm.Controls.Add($lblProgress)
    
    # RichTextBox for color output
    $rtbOutput = New-Object System.Windows.Forms.RichTextBox
    $rtbOutput.Location = New-Object System.Drawing.Point(20, 80)
    $rtbOutput.Size = New-Object System.Drawing.Size(860, 450)
    $rtbOutput.Font = New-Object System.Drawing.Font('Consolas', 9)
    $rtbOutput.ReadOnly = $true
    $rtbOutput.BackColor = [System.Drawing.Color]::Black
    $rtbOutput.ForeColor = [System.Drawing.Color]::White
    $checkForm.Controls.Add($rtbOutput)
    
    # Close button
    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = "Close"
    $btnClose.Location = New-Object System.Drawing.Point(400, 540)
    $btnClose.Size = New-Object System.Drawing.Size(100, 35)
    $checkForm.Controls.Add($btnClose)
    $btnClose.Add_Click({ $checkForm.Close() })
    
    # Function to append colored text to RichTextBox
    $script:appendText = {
        param($text, $color)
        $start = $rtbOutput.TextLength
        $rtbOutput.AppendText($text)
        $rtbOutput.SelectionStart = $start
        $rtbOutput.SelectionLength = $text.Length
        $rtbOutput.SelectionColor = $color
        $rtbOutput.SelectionLength = 0
        $rtbOutput.SelectionStart = $rtbOutput.TextLength
        $rtbOutput.ScrollToCaret()
        [System.Windows.Forms.Application]::DoEvents()
    }
    
    # Show form and run check
    $checkForm.Add_Shown({
        $checkForm.Activate()
        
        # Run check synchronously but update UI
        try {
            # Load ConnectionStrings functions
            if (Test-Path $CONNECTION_STRINGS_SCRIPT) {
                . $CONNECTION_STRINGS_SCRIPT -LoadFunctionsOnly
            }
            
            # Get credentials
            $lblProgress.Text = "Loading credentials..."
            [System.Windows.Forms.Application]::DoEvents()
            $credential = Get-SharedCredential -ConfigPath $ConfigPath
            
            $headers = @{
                "Accept" = "application/json; charset=utf-8"
                "Accept-Charset" = "utf-8"
            }
            
            $rtbOutput.Clear()
            $rtbOutput.SelectionColor = [System.Drawing.Color]::White
            $rtbOutput.AppendText("=== REPORT ACCESS CHECKER ===`n")
            $rtbOutput.AppendText("Started: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`n`n")
            [System.Windows.Forms.Application]::DoEvents()
            
            $allResults = @()
            
            foreach ($server in $servers) {
                $serverName = $server.Name
                $reportServerUri = if ($server.ReportServerUrl) { $server.ReportServerUrl } else { $server.ReportServerUri }
                
                $lblProgress.Text = "Checking server: $serverName..."
                [System.Windows.Forms.Application]::DoEvents()
                
                $serverResult = @{
                    ServerName = $serverName
                    ServerUri = $reportServerUri
                    PBIXReports = @()
                    RDLReports = @()
                    PBIXAccessible = 0
                    PBIXNotAccessible = 0
                    RDLAccessible = 0
                    RDLNotAccessible = 0
                }
                
                # Display server header
                & $script:appendText "`n=== SERVER: $serverName ===`n" ([System.Drawing.Color]::Cyan)
                & $script:appendText "URI: $reportServerUri`n" ([System.Drawing.Color]::White)
                
                # Check PBIX reports
                & $script:appendText "`nPower BI Reports (PBIX):`n" ([System.Drawing.Color]::Yellow)
                
                try {
                    $powerBIReportsUri = "$reportServerUri/api/v2.0/PowerBIReports"
                    $powerBIReports = Invoke-RestMethod -Uri $powerBIReportsUri -Credential $credential -Headers $headers -ErrorAction Stop
                    
                    if ($powerBIReports.value.Count -eq 0) {
                        & $script:appendText "  No PBIX reports found`n" ([System.Drawing.Color]::Gray)
                    } else {
                        foreach ($report in $powerBIReports.value) {
                            try {
                                $dataSourcesUri = "$reportServerUri/api/v2.0/PowerBIReports($($report.Id))/DataSources"
                                Invoke-RestMethod -Uri $dataSourcesUri -Credential $credential -Headers $headers -ErrorAction Stop | Out-Null
                                
                                # Accessible - Green
                                & $script:appendText "  ✓ $($report.Path)/$($report.Name) - ACCESSIBLE`n" ([System.Drawing.Color]::Green)
                                
                                $serverResult.PBIXReports += @{
                                    Name = $report.Name
                                    Path = $report.Path
                                    Id = $report.Id
                                    Accessible = $true
                                }
                                $serverResult.PBIXAccessible++
                            } catch {
                                # Not accessible - Red
                                & $script:appendText "  ✗ $($report.Path)/$($report.Name) - NOT ACCESSIBLE`n" ([System.Drawing.Color]::Red)
                                
                                $serverResult.PBIXReports += @{
                                    Name = $report.Name
                                    Path = $report.Path
                                    Id = $report.Id
                                    Accessible = $false
                                    ErrorMessage = $_.Exception.Message
                                }
                                $serverResult.PBIXNotAccessible++
                            }
                            [System.Windows.Forms.Application]::DoEvents()
                        }
                    }
                } catch {
                    & $script:appendText "  ⚠ Could not access Power BI Reports endpoint: $($_.Exception.Message)`n" ([System.Drawing.Color]::Orange)
                }
                
                # Check RDL reports
                & $script:appendText "`nPaginated Reports (RDL):`n" ([System.Drawing.Color]::Yellow)
                
                try {
                    $reportsUri = "$reportServerUri/api/v2.0/Reports"
                    $reports = Invoke-RestMethod -Uri $reportsUri -Credential $credential -Headers $headers -ErrorAction Stop
                    
                    if ($reports.value.Count -eq 0) {
                        & $script:appendText "  No RDL reports found`n" ([System.Drawing.Color]::Gray)
                    } else {
                        foreach ($report in $reports.value) {
                            try {
                                $dataSourcesUri = "$reportServerUri/api/v2.0/Reports($($report.Id))/DataSources"
                                Invoke-RestMethod -Uri $dataSourcesUri -Credential $credential -Headers $headers -ErrorAction Stop | Out-Null
                                
                                # Accessible - Green
                                & $script:appendText "  ✓ $($report.Path)/$($report.Name) - ACCESSIBLE`n" ([System.Drawing.Color]::Green)
                                
                                $serverResult.RDLReports += @{
                                    Name = $report.Name
                                    Path = $report.Path
                                    Id = $report.Id
                                    Accessible = $true
                                }
                                $serverResult.RDLAccessible++
                            } catch {
                                # Not accessible - Red
                                & $script:appendText "  ✗ $($report.Path)/$($report.Name) - NOT ACCESSIBLE`n" ([System.Drawing.Color]::Red)
                                
                                $serverResult.RDLReports += @{
                                    Name = $report.Name
                                    Path = $report.Path
                                    Id = $report.Id
                                    Accessible = $false
                                    ErrorMessage = $_.Exception.Message
                                }
                                $serverResult.RDLNotAccessible++
                            }
                            [System.Windows.Forms.Application]::DoEvents()
                        }
                    }
                } catch {
                    & $script:appendText "  ⚠ Could not access Reports endpoint: $($_.Exception.Message)`n" ([System.Drawing.Color]::Orange)
                }
                
                # Summary for this server
                $totalPBIX = $serverResult.PBIXReports.Count
                $totalRDL = $serverResult.RDLReports.Count
                $totalReports = $totalPBIX + $totalRDL
                $accessibleTotal = $serverResult.PBIXAccessible + $serverResult.RDLAccessible
                $notAccessibleTotal = $serverResult.PBIXNotAccessible + $serverResult.RDLNotAccessible
                
                & $script:appendText "`nSUMMARY for $serverName :`n" ([System.Drawing.Color]::White)
                & $script:appendText "  Total Reports: $totalReports (PBIX: $totalPBIX, RDL: $totalRDL)`n" ([System.Drawing.Color]::Cyan)
                & $script:appendText "  ✓ Accessible: $accessibleTotal (PBIX: $($serverResult.PBIXAccessible), RDL: $($serverResult.RDLAccessible))`n" ([System.Drawing.Color]::Green)
                & $script:appendText "  ✗ Not Accessible: $notAccessibleTotal (PBIX: $($serverResult.PBIXNotAccessible), RDL: $($serverResult.RDLNotAccessible))`n" ([System.Drawing.Color]::Red)
                & $script:appendText ("`n" + ("=" * 80) + "`n") ([System.Drawing.Color]::Gray)
                
                $allResults += $serverResult
            }
            
            # Overall summary
            $overallTotalPBIX = ($allResults | ForEach-Object { $_.PBIXReports.Count } | Measure-Object -Sum).Sum
            $overallTotalRDL = ($allResults | ForEach-Object { $_.RDLReports.Count } | Measure-Object -Sum).Sum
            $overallAccessiblePBIX = ($allResults | ForEach-Object { $_.PBIXAccessible } | Measure-Object -Sum).Sum
            $overallAccessibleRDL = ($allResults | ForEach-Object { $_.RDLAccessible } | Measure-Object -Sum).Sum
            $overallNotAccessiblePBIX = ($allResults | ForEach-Object { $_.PBIXNotAccessible } | Measure-Object -Sum).Sum
            $overallNotAccessibleRDL = ($allResults | ForEach-Object { $_.RDLNotAccessible } | Measure-Object -Sum).Sum
            
            & $script:appendText "`n=== OVERALL SUMMARY ===`n" ([System.Drawing.Color]::White)
            & $script:appendText "Total Reports: $($overallTotalPBIX + $overallTotalRDL) (PBIX: $overallTotalPBIX, RDL: $overallTotalRDL)`n" ([System.Drawing.Color]::Cyan)
            & $script:appendText "✓ Total Accessible: $($overallAccessiblePBIX + $overallAccessibleRDL) (PBIX: $overallAccessiblePBIX, RDL: $overallAccessibleRDL)`n" ([System.Drawing.Color]::Green)
            & $script:appendText "✗ Total Not Accessible: $($overallNotAccessiblePBIX + $overallNotAccessibleRDL) (PBIX: $overallNotAccessiblePBIX, RDL: $overallNotAccessibleRDL)`n" ([System.Drawing.Color]::Red)
            
            $lblProgress.Text = "Completed! Checked $($servers.Count) server(s)"
            
        } catch {
            $lblProgress.Text = "Error occurred"
            & $script:appendText "`nERROR: $($_.Exception.Message)`n" ([System.Drawing.Color]::Red)
        }
    })
    
    [void]$checkForm.ShowDialog()
}



$btnClose.Add_Click({ $form.Close() })

# ===================================================================
# KEYBOARD SHORTCUTS
# ===================================================================

$form.Add_KeyDown({
    param([System.Windows.Forms.KeyEventArgs]$e)
    
    # Alt+C: Credentials
    if ($e.Alt -and $e.KeyCode -eq [System.Windows.Forms.Keys]::C) {
        $btnCredentials.PerformClick()
        $e.Handled = $true
    }
    # Alt+B: Backup Configuration
    elseif ($e.Alt -and $e.KeyCode -eq [System.Windows.Forms.Keys]::B) {
        if ($btnConfiguration.Enabled) {
            $btnConfiguration.PerformClick()
        }
        $e.Handled = $true
    }
    # Alt+S: Connection Strings
    elseif ($e.Alt -and $e.KeyCode -eq [System.Windows.Forms.Keys]::S) {
        if ($btnConnectionStrings.Enabled) {
            $btnConnectionStrings.PerformClick()
        }
        $e.Handled = $true
    }
    # Alt+T: Task Scheduler
    elseif ($e.Alt -and $e.KeyCode -eq [System.Windows.Forms.Keys]::T) {
        $btnTaskScheduler.PerformClick()
        $e.Handled = $true
    }
    # Alt+P: Report Permissions
    elseif ($e.Alt -and $e.KeyCode -eq [System.Windows.Forms.Keys]::P) {
        if ($btnReportPermissions.Enabled) {
            $btnReportPermissions.PerformClick()
        }
        $e.Handled = $true
    }
    # Alt+E: Email Configuration
    elseif ($e.Alt -and $e.KeyCode -eq [System.Windows.Forms.Keys]::E) {
        $btnEmail.PerformClick()
        $e.Handled = $true
    }
    # Escape: Close
    elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) {
        $form.Close()
        $e.Handled = $true
    }
    # F1: Help / Setup Wizard
    elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::F1) {
        $setupWizard = Join-Path $SCRIPT_DIR "PowerBI-SetupWizard.ps1"
        if (Test-Path $setupWizard) {
            Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$setupWizard`" -Show"
        }
        $e.Handled = $true
    }
})

# Update button text to show keyboard shortcuts (optional - can be removed if too cluttered)
# Update tooltips to include keyboard shortcuts
Add-ToolTip -Control $btnCredentials -Text "Configure shared credentials for all Power BI servers. Keyboard shortcut: Alt+C"
Add-ToolTip -Control $btnConfiguration -Text "Add Power BI servers and configure backup settings. Keyboard shortcut: Alt+B"
Add-ToolTip -Control $btnConnectionStrings -Text "Extract connection strings from reports and import to SQL Server. Keyboard shortcut: Alt+S"
Add-ToolTip -Control $btnTaskScheduler -Text "Schedule automated backups using Windows Task Scheduler. Keyboard shortcut: Alt+T"
Add-ToolTip -Control $btnReportPermissions -Text "Manage user and group permissions for Power BI reports. Keyboard shortcut: Alt+P"
Add-ToolTip -Control $btnEmail -Text "Configure email notifications for backup summaries. Set recipients and email credentials. Keyboard shortcut: Alt+E"
Add-ToolTip -Control $btnTheme -Text "Toggle between light and dark mode. Current theme: $($script:CurrentTheme). Press F1 for Setup Wizard"

# ===================================================================
# SHOW FORM
# ===================================================================

if ($Show) { [void]$form.ShowDialog() } else { [void]$form.ShowDialog() }

