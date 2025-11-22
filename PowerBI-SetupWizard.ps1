# ===================================================================
# Power BI Automation - Setup Wizard
# Step-by-step initial setup guide
# ===================================================================
[CmdletBinding()]
param(
    [switch]$Show
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ===================================================================
# LOAD POWERBI-COMMON MODULE
# ===================================================================
$SCRIPT_DIR = if ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }

$modulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Common\PowerBI-Common.psm1"
if (Test-Path $modulePath) {
    Import-Module $modulePath -Force -ErrorAction Stop
    Write-Verbose "PowerBI-Common module loaded successfully"
} else {
    Write-Warning "PowerBI-Common module not found. Some features may not work."
}

# ===================================================================
# SETUP WIZARD FUNCTIONS
# ===================================================================

function Show-SetupWizard {
    <#
    .SYNOPSIS
    Shows the setup wizard for initial Power BI Automation configuration
    #>
    
    $currentStep = 1
    $wizardData = @{
        CredentialsConfigured = $false
        ServerAdded = $false
        BackupPathSet = $false
        EmailConfigured = $false
        ConfigPath = ""
        BackupRoot = ""
        FromEmail = ""
    }
    
    # Step 1: Credentials
    $step1Result = Show-WizardStep1 -WizardData $wizardData
    if (-not $step1Result.Continue) {
        return
    }
    $wizardData = $step1Result.WizardData
    $currentStep++
    
    # Step 2: Server Configuration
    $step2Result = Show-WizardStep2 -WizardData $wizardData
    if (-not $step2Result.Continue) {
        return
    }
    $wizardData = $step2Result.WizardData
    $currentStep++
    
    # Step 3: Backup Path
    $step3Result = Show-WizardStep3 -WizardData $wizardData
    if (-not $step3Result.Continue) {
        return
    }
    $wizardData = $step3Result.WizardData
    $currentStep++
    
    # Step 4: Email (Optional)
    $step4Result = Show-WizardStep4 -WizardData $wizardData
    $wizardData = $step4Result.WizardData
    
    # Completion
    Show-WizardCompletion -WizardData $wizardData
}

function Show-WizardStep1 {
    param([hashtable]$WizardData)
    
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Setup Wizard - Step 1 of 4: Credentials"
    $form.Size = New-Object System.Drawing.Size(600, 400)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    
    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "Configure Shared Credentials"
    $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = New-Object System.Drawing.Point(20, 20)
    $lblTitle.Size = New-Object System.Drawing.Size(560, 30)
    $form.Controls.Add($lblTitle)
    
    $lblDescription = New-Object System.Windows.Forms.Label
    $lblDescription.Text = "Enter credentials that have access to all your Power BI servers.`nThese credentials will be used for all backup operations."
    $lblDescription.Location = New-Object System.Drawing.Point(20, 60)
    $lblDescription.Size = New-Object System.Drawing.Size(560, 50)
    $form.Controls.Add($lblDescription)
    
    $btnConfigure = New-Object System.Windows.Forms.Button
    $btnConfigure.Text = "Configure Credentials"
    $btnConfigure.Location = New-Object System.Drawing.Point(20, 130)
    $btnConfigure.Size = New-Object System.Drawing.Size(200, 35)
    $btnConfigure.BackColor = [System.Drawing.Color]::DodgerBlue
    $btnConfigure.ForeColor = [System.Drawing.Color]::White
    $btnConfigure.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $form.Controls.Add($btnConfigure)
    
    $lblStatus = New-Object System.Windows.Forms.Label
    $lblStatus.Text = "Status: Not configured"
    $lblStatus.Location = New-Object System.Drawing.Point(20, 180)
    $lblStatus.Size = New-Object System.Drawing.Size(560, 30)
    $form.Controls.Add($lblStatus)
    
    $btnNext = New-Object System.Windows.Forms.Button
    $btnNext.Text = "Next >"
    $btnNext.Location = New-Object System.Drawing.Point(480, 320)
    $btnNext.Size = New-Object System.Drawing.Size(100, 35)
    $btnNext.Enabled = $false
    $form.Controls.Add($btnNext)
    
    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = "Cancel"
    $btnCancel.Location = New-Object System.Drawing.Point(370, 320)
    $btnCancel.Size = New-Object System.Drawing.Size(100, 35)
    $form.Controls.Add($btnCancel)
    
    $result = @{ Continue = $false; WizardData = $WizardData }
    
    $btnConfigure.Add_Click({
        try {
            $credential = Get-Credential -Message "Enter shared credentials for Power BI servers"
            if ($credential) {
                # Save credentials using the backup script's function
                $backupScript = Join-Path $SCRIPT_DIR "PowerBI-Backup.ps1"
                if (Test-Path $backupScript) {
                    . $backupScript -LoadFunctionsOnly
                    $defaultConfigPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
                    if ([string]::IsNullOrWhiteSpace($defaultConfigPath)) {
                        Write-Warning "DEFAULT_CONFIG_PATH is not set in .env file. Please set it in your .env file."
                        $defaultConfigPath = ""
                    }
                    $cred = Get-SharedCredential -ConfigPath $defaultConfigPath -ForceRefresh
                    if ($cred) {
                        $lblStatus.Text = "Status: ✓ Credentials configured successfully"
                        $lblStatus.ForeColor = [System.Drawing.Color]::Green
                        $result.WizardData.CredentialsConfigured = $true
                        $result.WizardData.ConfigPath = $defaultConfigPath
                        $btnNext.Enabled = $true
                    }
                }
            }
        }
        catch {
            $lblStatus.Text = "Status: ✗ Error: $($_.Exception.Message)"
            $lblStatus.ForeColor = [System.Drawing.Color]::Red
        }
    })
    
    $btnNext.Add_Click({
        $result.Continue = $true
        $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $form.Close()
    })
    
    $btnCancel.Add_Click({
        $result.Continue = $false
        $form.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
        $form.Close()
    })
    
    $form.Add_Shown({ $form.Activate() })
    $form.ShowDialog() | Out-Null
    
    return $result
}

function Show-WizardStep2 {
    param([hashtable]$WizardData)
    
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Setup Wizard - Step 2 of 4: Server Configuration"
    $form.Size = New-Object System.Drawing.Size(700, 500)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    
    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "Add Power BI Server"
    $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = New-Object System.Drawing.Point(20, 20)
    $lblTitle.Size = New-Object System.Drawing.Size(660, 30)
    $form.Controls.Add($lblTitle)
    
    $lblServerUrl = New-Object System.Windows.Forms.Label
    $lblServerUrl.Text = "Server URL:"
    $lblServerUrl.Location = New-Object System.Drawing.Point(20, 70)
    $lblServerUrl.Size = New-Object System.Drawing.Size(100, 20)
    $form.Controls.Add($lblServerUrl)
    
    $txtServerUrl = New-Object System.Windows.Forms.TextBox
    $txtServerUrl.Location = New-Object System.Drawing.Point(130, 68)
    $txtServerUrl.Size = New-Object System.Drawing.Size(550, 25)
    $txtServerUrl.Text = "https://"
    $form.Controls.Add($txtServerUrl)
    
    $btnTest = New-Object System.Windows.Forms.Button
    $btnTest.Text = "Test Connection"
    $btnTest.Location = New-Object System.Drawing.Point(130, 100)
    $btnTest.Size = New-Object System.Drawing.Size(150, 30)
    $form.Controls.Add($btnTest)
    
    $lblTestResult = New-Object System.Windows.Forms.Label
    $lblTestResult.Text = ""
    $lblTestResult.Location = New-Object System.Drawing.Point(290, 105)
    $lblTestResult.Size = New-Object System.Drawing.Size(390, 20)
    $form.Controls.Add($lblTestResult)
    
    $btnAdd = New-Object System.Windows.Forms.Button
    $btnAdd.Text = "Add Server"
    $btnAdd.Location = New-Object System.Drawing.Point(130, 140)
    $btnAdd.Size = New-Object System.Drawing.Size(150, 30)
    $btnAdd.Enabled = $false
    $form.Controls.Add($btnAdd)
    
    $btnNext = New-Object System.Windows.Forms.Button
    $btnNext.Text = "Next >"
    $btnNext.Location = New-Object System.Drawing.Point(580, 430)
    $btnNext.Size = New-Object System.Drawing.Size(100, 35)
    $btnNext.Enabled = $false
    $form.Controls.Add($btnNext)
    
    $btnBack = New-Object System.Windows.Forms.Button
    $btnBack.Text = "< Back"
    $btnBack.Location = New-Object System.Drawing.Point(470, 430)
    $btnBack.Size = New-Object System.Drawing.Size(100, 35)
    $form.Controls.Add($btnBack)
    
    $result = @{ Continue = $false; WizardData = $WizardData }
    
    $btnTest.Add_Click({
        $url = $txtServerUrl.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($url)) {
            $lblTestResult.Text = "Please enter a server URL"
            $lblTestResult.ForeColor = [System.Drawing.Color]::Red
            return
        }
        
        if (-not (Test-UrlFormat -Url $url)) {
            $lblTestResult.Text = "Invalid URL format"
            $lblTestResult.ForeColor = [System.Drawing.Color]::Red
            return
        }
        
        $lblTestResult.Text = "Testing connection..."
        $lblTestResult.ForeColor = [System.Drawing.Color]::Blue
        
        try {
            $backupScript = Join-Path $SCRIPT_DIR "PowerBI-Backup.ps1"
            if (Test-Path $backupScript) {
                . $backupScript -LoadFunctionsOnly
                $cred = Get-SharedCredential -ConfigPath $WizardData.ConfigPath
                if ($cred) {
                    $testUri = "$url/api/v2.0/CatalogItems"
                    $headers = @{"Accept" = "application/json"}
                    Invoke-RestMethodWithRetry -Uri $testUri -Credential $cred -Headers $headers | Out-Null
                    $lblTestResult.Text = "✓ Connection successful!"
                    $lblTestResult.ForeColor = [System.Drawing.Color]::Green
                    $btnAdd.Enabled = $true
                }
            }
        }
        catch {
            $lblTestResult.Text = "✗ Connection failed: $($_.Exception.Message)"
            $lblTestResult.ForeColor = [System.Drawing.Color]::Red
            $btnAdd.Enabled = $false
        }
    })
    
    $btnAdd.Add_Click({
        $url = $txtServerUrl.Text.Trim()
        try {
            $backupScript = Join-Path $SCRIPT_DIR "PowerBI-Backup.ps1"
            if (Test-Path $backupScript) {
                . $backupScript -LoadFunctionsOnly
                $serverName = [System.Uri]::new($url).Host
                Add-PBIServer -ServerName $serverName -ReportServerUrl $url -ConfigPath $WizardData.ConfigPath
                $lblTestResult.Text = "✓ Server added successfully!"
                $lblTestResult.ForeColor = [System.Drawing.Color]::Green
                $result.WizardData.ServerAdded = $true
                $btnNext.Enabled = $true
            }
        }
        catch {
            $lblTestResult.Text = "✗ Error: $($_.Exception.Message)"
            $lblTestResult.ForeColor = [System.Drawing.Color]::Red
        }
    })
    
    $btnNext.Add_Click({
        $result.Continue = $true
        $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $form.Close()
    })
    
    $btnBack.Add_Click({
        $result.Continue = $true
        $form.DialogResult = [System.Windows.Forms.DialogResult]::Retry
        $form.Close()
    })
    
    $form.Add_Shown({ $form.Activate(); $txtServerUrl.Focus() })
    $form.ShowDialog() | Out-Null
    
    return $result
}

function Show-WizardStep3 {
    param([hashtable]$WizardData)
    
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Setup Wizard - Step 3 of 4: Backup Path"
    $form.Size = New-Object System.Drawing.Size(700, 400)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    
    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "Set Backup Root Directory"
    $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = New-Object System.Drawing.Point(20, 20)
    $lblTitle.Size = New-Object System.Drawing.Size(660, 30)
    $form.Controls.Add($lblTitle)
    
    $lblDescription = New-Object System.Windows.Forms.Label
    $lblDescription.Text = "Select the root directory where all backups will be stored.`nEach server will have its own subdirectory."
    $lblDescription.Location = New-Object System.Drawing.Point(20, 60)
    $lblDescription.Size = New-Object System.Drawing.Size(660, 40)
    $form.Controls.Add($lblDescription)
    
    $lblPath = New-Object System.Windows.Forms.Label
    $lblPath.Text = "Backup Root Path:"
    $lblPath.Location = New-Object System.Drawing.Point(20, 120)
    $lblPath.Size = New-Object System.Drawing.Size(120, 20)
    $form.Controls.Add($lblPath)
    
    $txtPath = New-Object System.Windows.Forms.TextBox
    $txtPath.Location = New-Object System.Drawing.Point(150, 118)
    $txtPath.Size = New-Object System.Drawing.Size(450, 25)
    $txtPath.Text = "C:\Backups\PowerBI"
    $form.Controls.Add($txtPath)
    
    $btnBrowse = New-Object System.Windows.Forms.Button
    $btnBrowse.Text = "Browse..."
    $btnBrowse.Location = New-Object System.Drawing.Point(610, 117)
    $btnBrowse.Size = New-Object System.Drawing.Size(70, 27)
    $form.Controls.Add($btnBrowse)
    
    $lblDiskSpace = New-Object System.Windows.Forms.Label
    $lblDiskSpace.Text = ""
    $lblDiskSpace.Location = New-Object System.Drawing.Point(150, 150)
    $lblDiskSpace.Size = New-Object System.Drawing.Size(530, 30)
    $form.Controls.Add($lblDiskSpace)
    
    $btnNext = New-Object System.Windows.Forms.Button
    $btnNext.Text = "Next >"
    $btnNext.Location = New-Object System.Drawing.Point(580, 330)
    $btnNext.Size = New-Object System.Drawing.Size(100, 35)
    $form.Controls.Add($btnNext)
    
    $btnBack = New-Object System.Windows.Forms.Button
    $btnBack.Text = "< Back"
    $btnBack.Location = New-Object System.Drawing.Point(470, 330)
    $btnBack.Size = New-Object System.Drawing.Size(100, 35)
    $form.Controls.Add($btnBack)
    
    $result = @{ Continue = $false; WizardData = $WizardData }
    
    $btnBrowse.Add_Click({
        $folderDialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $folderDialog.Description = "Select backup root directory"
        $folderDialog.ShowNewFolderButton = $true
        if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $txtPath.Text = $folderDialog.SelectedPath
            # Check disk space
            if (Test-DiskSpace -Path $txtPath.Text) {
                $drive = (Get-Item $txtPath.Text).PSDrive.Name
                $driveInfo = Get-PSDrive -Name $drive
                $freeGB = [Math]::Round($driveInfo.Free / 1GB, 2)
                $lblDiskSpace.Text = "✓ Available disk space: $freeGB GB"
                $lblDiskSpace.ForeColor = [System.Drawing.Color]::Green
            } else {
                $lblDiskSpace.Text = "⚠ Low disk space warning"
                $lblDiskSpace.ForeColor = [System.Drawing.Color]::Orange
            }
        }
    })
    
    $txtPath.Add_TextChanged({
        if (-not [string]::IsNullOrWhiteSpace($txtPath.Text)) {
            if (Test-PathFormat -Path $txtPath.Text) {
                $btnNext.Enabled = $true
            } else {
                $btnNext.Enabled = $false
            }
        }
    })
    
    $btnNext.Add_Click({
        $path = $txtPath.Text.Trim()
        if (-not [string]::IsNullOrWhiteSpace($path)) {
            try {
                if (-not (Test-Path $path)) {
                    New-Item -ItemType Directory -Path $path -Force | Out-Null
                }
                $result.WizardData.BackupRoot = $path
                $result.WizardData.BackupPathSet = $true
                
                # Save to config
                $backupScript = Join-Path $SCRIPT_DIR "PowerBI-Backup.ps1"
                if (Test-Path $backupScript) {
                    . $backupScript -LoadFunctionsOnly
                    $config = Get-PBIConfiguration -ConfigPath $WizardData.ConfigPath
                    $config.GlobalSettings.BackupRoot = $path
                    $config | Export-Clixml -Path $WizardData.ConfigPath
                }
                
                $result.Continue = $true
                $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
                $form.Close()
            }
            catch {
                [System.Windows.Forms.MessageBox]::Show("Error setting backup path: $($_.Exception.Message)", "Error", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
            }
        }
    })
    
    $btnBack.Add_Click({
        $result.Continue = $true
        $form.DialogResult = [System.Windows.Forms.DialogResult]::Retry
        $form.Close()
    })
    
    $form.Add_Shown({ $form.Activate(); $txtPath.Focus() })
    $form.ShowDialog() | Out-Null
    
    return $result
}

function Show-WizardStep4 {
    param([hashtable]$WizardData)
    
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Setup Wizard - Step 4 of 4: Email Configuration (Optional)"
    $form.Size = New-Object System.Drawing.Size(600, 350)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    
    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "Email Notifications (Optional)"
    $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = New-Object System.Drawing.Point(20, 20)
    $lblTitle.Size = New-Object System.Drawing.Size(560, 30)
    $form.Controls.Add($lblTitle)
    
    $lblDescription = New-Object System.Windows.Forms.Label
    $lblDescription.Text = "Configure email notifications for backup summaries.`nYou can skip this step and configure it later."
    $lblDescription.Location = New-Object System.Drawing.Point(20, 60)
    $lblDescription.Size = New-Object System.Drawing.Size(560, 40)
    $form.Controls.Add($lblDescription)
    
    $chkConfigureEmail = New-Object System.Windows.Forms.CheckBox
    $chkConfigureEmail.Text = "Configure email notifications now"
    $chkConfigureEmail.Location = New-Object System.Drawing.Point(20, 120)
    $chkConfigureEmail.Size = New-Object System.Drawing.Size(560, 20)
    $form.Controls.Add($chkConfigureEmail)
    
    $lblFromEmail = New-Object System.Windows.Forms.Label
    $lblFromEmail.Text = "From Email:"
    $lblFromEmail.Location = New-Object System.Drawing.Point(20, 160)
    $lblFromEmail.Size = New-Object System.Drawing.Size(100, 20)
    $lblFromEmail.Enabled = $false
    $form.Controls.Add($lblFromEmail)
    
    $txtFromEmail = New-Object System.Windows.Forms.TextBox
    $txtFromEmail.Location = New-Object System.Drawing.Point(130, 158)
    $txtFromEmail.Size = New-Object System.Drawing.Size(450, 25)
    $txtFromEmail.Enabled = $false
    $form.Controls.Add($txtFromEmail)
    
    $btnFinish = New-Object System.Windows.Forms.Button
    $btnFinish.Text = "Finish"
    $btnFinish.Location = New-Object System.Drawing.Point(480, 280)
    $btnFinish.Size = New-Object System.Drawing.Size(100, 35)
    $form.Controls.Add($btnFinish)
    
    $btnBack = New-Object System.Windows.Forms.Button
    $btnBack.Text = "< Back"
    $btnBack.Location = New-Object System.Drawing.Point(370, 280)
    $btnBack.Size = New-Object System.Drawing.Size(100, 35)
    $form.Controls.Add($btnBack)
    
    $result = @{ Continue = $false; WizardData = $WizardData }
    
    $chkConfigureEmail.Add_CheckedChanged({
        $txtFromEmail.Enabled = $chkConfigureEmail.Checked
        $lblFromEmail.Enabled = $chkConfigureEmail.Checked
    })
    
    $btnFinish.Add_Click({
        if ($chkConfigureEmail.Checked) {
            $email = $txtFromEmail.Text.Trim()
            if ([string]::IsNullOrWhiteSpace($email)) {
                [System.Windows.Forms.MessageBox]::Show("Please enter an email address or uncheck the option.", "Email Required", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
                return
            }
            if (-not (Test-EmailAddress -EmailAddress $email)) {
                [System.Windows.Forms.MessageBox]::Show("Invalid email address format.", "Invalid Email", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
                return
            }
            $result.WizardData.FromEmail = $email
            $result.WizardData.EmailConfigured = $true
        }
        $result.Continue = $true
        $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $form.Close()
    })
    
    $btnBack.Add_Click({
        $result.Continue = $true
        $form.DialogResult = [System.Windows.Forms.DialogResult]::Retry
        $form.Close()
    })
    
    $form.Add_Shown({ $form.Activate() })
    $form.ShowDialog() | Out-Null
    
    return $result
}

function Show-WizardCompletion {
    param([hashtable]$WizardData)
    
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Setup Complete!"
    $form.Size = New-Object System.Drawing.Size(500, 300)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    
    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "✓ Setup Complete!"
    $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = New-Object System.Drawing.Point(20, 20)
    $lblTitle.Size = New-Object System.Drawing.Size(460, 30)
    $lblTitle.ForeColor = [System.Drawing.Color]::Green
    $form.Controls.Add($lblTitle)
    
    $lblSummary = New-Object System.Windows.Forms.Label
    $summary = "Your Power BI Automation is now configured:`n`n"
    $summary += "✓ Credentials: Configured`n"
    if ($WizardData.ServerAdded) {
        $summary += "✓ Server: Added`n"
    }
    if ($WizardData.BackupPathSet) {
        $summary += "✓ Backup Path: $($WizardData.BackupRoot)`n"
    }
    if ($WizardData.EmailConfigured) {
        $summary += "✓ Email: $($WizardData.FromEmail)`n"
    } else {
        $summary += "○ Email: Not configured (optional)`n"
    }
    $summary += "`nYou can now run backups using PowerBI-Backup.ps1"
    
    $lblSummary.Text = $summary
    $lblSummary.Location = New-Object System.Drawing.Point(20, 60)
    $lblSummary.Size = New-Object System.Drawing.Size(460, 150)
    $form.Controls.Add($lblSummary)
    
    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = "Close"
    $btnClose.Location = New-Object System.Drawing.Point(390, 230)
    $btnClose.Size = New-Object System.Drawing.Size(100, 35)
    $form.Controls.Add($btnClose)
    
    $btnClose.Add_Click({
        $form.Close()
    })
    
    $form.Add_Shown({ $form.Activate() })
    $form.ShowDialog() | Out-Null
}

# ===================================================================
# MAIN EXECUTION
# ===================================================================

if ($Show -or $PSBoundParameters.Count -eq 0) {
    Show-SetupWizard
} else {
    Write-Host "Power BI Automation Setup Wizard"
    Write-Host "Run with -Show to launch the wizard"
}

