# ===================================================================
# PowerBI-Email Module
# Extracted from PowerBI-EmailNotification.ps1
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
function Get-EmailConfigPath {
    <#
    .SYNOPSIS
    Gets the path to the email configuration file
    #>
    $localConfigDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
    if (-not (Test-Path $localConfigDir)) {
        New-Item -ItemType Directory -Path $localConfigDir -Force | Out-Null
    }
    return Join-Path $localConfigDir "email_recipients.xml"
}

function Import-EmailConfig {
    <#
    .SYNOPSIS
    Imports the email configuration (recipients and From address) from configuration file
    #>
    $configPath = Get-EmailConfigPath
    if (Test-Path $configPath) {
        try {
            $config = Import-Clixml -Path $configPath
            return @{
                Recipients = if ($config.Recipients) { $config.Recipients } else { @() }
                FromEmail = if ($config.FromEmail) { $config.FromEmail } else { "" }
            }
        }
        catch {
            Write-Warning "Failed to import email configuration: $($_.Exception.Message)"
            return @{
                Recipients = @()
                FromEmail = ""
            }
        }
    }
    return @{
        Recipients = @()
        FromEmail = ""
    }
}

function Export-EmailConfig {
    <#
    .SYNOPSIS
    Exports the email configuration (recipients and From address) to configuration file
    .PARAMETER Recipients
    Array of recipient objects with Domain and Username properties
    .PARAMETER FromEmail
    From email address
    #>
    param(
        [array]$Recipients,
        [string]$FromEmail = ""
    )
    
    $configPath = Get-EmailConfigPath
    try {
        $config = @{
            Recipients = $Recipients
            FromEmail = $FromEmail
            LastUpdated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        }
        $config | Export-Clixml -Path $configPath
        return $true
    }
    catch {
        Write-Error "Failed to export email configuration: $($_.Exception.Message)"
        return $false
    }
}

function Get-EmailAddress {
    <#
    .SYNOPSIS
    Constructs email address from domain and username
    #>
    param(
        [string]$Domain,
        [string]$Username
    )
    
    if ([string]::IsNullOrWhiteSpace($Domain) -or [string]::IsNullOrWhiteSpace($Username)) {
        return $null
    }
    
    $cleanDomain = $Domain.Trim().TrimStart('@')
    $cleanUsername = $Username.Trim()
    
    return "$cleanUsername@$cleanDomain"
}

function Get-FromEmailCredential {
    <#
    .SYNOPSIS
    Gets stored credentials for the From email address
    .PARAMETER FromEmail
    The email address to get credentials for
    .PARAMETER ForceRefresh
    Force refresh of credentials
    #>
    param(
        [string]$FromEmail,
        [switch]$ForceRefresh
    )
    
    if ([string]::IsNullOrWhiteSpace($FromEmail)) {
        return $null
    }
    
    $credentialTarget = "PBI_Email_Sender_$FromEmail"
    
    if (-not $ForceRefresh) {
        try {
            $credential = Get-StoredCredential -Target $credentialTarget -ErrorAction Stop
            if ($credential) {
                Write-Host "✓ Using stored credentials for: $FromEmail" -ForegroundColor Green
                return $credential
            }
        }
        catch {
            # Try local XML fallback
            $localCredDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
            $credFileName = "email_$($FromEmail.Replace('@', '_at_').Replace('.', '_'))_cred.xml"
            $credFile = Join-Path $localCredDir $credFileName
            if (Test-Path $credFile) {
                try {
                    $credential = Import-Clixml -Path $credFile
                    if ($credential -and ($credential -is [System.Management.Automation.PSCredential])) {
                        Write-Host "✓ Using local credential file for: $FromEmail" -ForegroundColor Yellow
                        return $credential
                    }
                }
                catch {
                    Write-Host "⚠ Could not read local credential file" -ForegroundColor Yellow
                }
            }
        }
    }
    
    return $null
}

function Set-FromEmailCredential {
    <#
    .SYNOPSIS
    Stores credentials for the From email address
    .PARAMETER FromEmail
    The email address to store credentials for
    .PARAMETER Credential
    The credentials to store (optional - will prompt if not provided)
    #>
    param(
        [string]$FromEmail,
        [PSCredential]$Credential = $null
    )
    
    if ([string]::IsNullOrWhiteSpace($FromEmail)) {
        throw "From email address is required"
    }
    
    if (-not $Credential) {
        Write-Host "`n=== EMAIL CREDENTIALS REQUIRED ===" -ForegroundColor Yellow
        Write-Host "Enter credentials for sending emails from: $FromEmail" -ForegroundColor Cyan
        Write-Host "This is typically your Office 365 email password or app-specific password" -ForegroundColor Gray
        
        $Credential = Get-Credential -Message "Enter SMTP credentials for $FromEmail" -UserName $FromEmail
        if (-not $Credential) {
            throw "No credentials provided. Setup aborted."
        }
    }
    
    $credentialTarget = "PBI_Email_Sender_$FromEmail"
    
    try {
        $setCmd = Get-Command -Name Set-StoredCredential -ErrorAction SilentlyContinue
        $newCmd = Get-Command -Name New-StoredCredential -ErrorAction SilentlyContinue

        if ($setCmd) {
            Set-StoredCredential -Target $credentialTarget -Credential $Credential -Persist LocalMachine
            Write-Host "✓ Credentials saved to Windows Credential Manager (LocalMachine)" -ForegroundColor Green
        }
        elseif ($newCmd) {
            $net = $Credential.GetNetworkCredential()
            New-StoredCredential -Target $credentialTarget -UserName $net.UserName -Password $net.Password -Persist LocalMachine | Out-Null
            Write-Host "✓ Credentials saved to Windows Credential Manager (LocalMachine)" -ForegroundColor Green
        }
        else {
            throw "CredentialManager module not available"
        }
        
        return $true
    }
    catch {
        # Fallback to XML storage
        try {
            $localCredDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
            if (-not (Test-Path $localCredDir)) {
                New-Item -ItemType Directory -Path $localCredDir -Force | Out-Null
            }
            $credFileName = "email_$($FromEmail.Replace('@', '_at_').Replace('.', '_'))_cred.xml"
            $credFile = Join-Path $localCredDir $credFileName
            $Credential | Export-Clixml -Path $credFile
            Write-Host "⚠ Credentials saved to local XML file (less secure): $credFile" -ForegroundColor Yellow
            return $true
        }
        catch {
            Write-Error "Failed to save credentials: $($_.Exception.Message)"
            return $false
        }
    }
}

function Find-LatestSummaryFile {
    <#
    .SYNOPSIS
    Finds the latest summary file from the backup directory
    #>
    param(
        [string]$BackupRoot = ""
    )
    
    # Try to find from config if BackupRoot not provided
    if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
        $defaultConfigPath = Get-EnvValue -Key "DEFAULT_CONFIG_PATH" -DefaultValue ""
        if ([string]::IsNullOrWhiteSpace($defaultConfigPath)) {
            Write-Warning "DEFAULT_CONFIG_PATH is not set in .env file. Cannot determine BackupRoot from config."
            return $null
        }
        $configPath = $defaultConfigPath
        if (Test-Path $configPath) {
            try {
                $config = Import-Clixml -Path $configPath
                if ($config -and $config.GlobalSettings -and $config.GlobalSettings.BackupRoot) {
                    $BackupRoot = $config.GlobalSettings.BackupRoot
                }
            }
            catch {
                # Config file exists but can't read it
            }
        }
    }
    
    if ([string]::IsNullOrWhiteSpace($BackupRoot) -or -not (Test-Path $BackupRoot)) {
        return $null
    }
    
    # Look for PowerBI_Reports_* directories
    $backupDirs = Get-ChildItem -Path $BackupRoot -Directory -Filter "PowerBI_Reports_*" -ErrorAction SilentlyContinue | 
                  Sort-Object LastWriteTime -Descending
    
    if ($backupDirs.Count -eq 0) {
        return $null
    }
    
    # Check the most recent directory for _Overall_Summary.txt
    $latestDir = $backupDirs[0]
    $overallSummary = Join-Path $latestDir.FullName "_Overall_Summary.txt"
    
    if (Test-Path $overallSummary) {
        return $overallSummary
    }
    
    # If no overall summary, look for any _Server_Summary.txt files
    $serverSummaries = Get-ChildItem -Path $latestDir.FullName -Recurse -Filter "_Server_Summary.txt" -ErrorAction SilentlyContinue |
                      Sort-Object LastWriteTime -Descending
    
    if ($serverSummaries.Count -gt 0) {
        return $serverSummaries[0].FullName
    }
    
    return $null
}

function Get-EmailFormat {
    <#
    .SYNOPSIS
    Gets the email format as a formatted string for preview
    #>
    param(
        [string]$SummaryFilePath,
        [string]$FromEmail
    )
    
    if (-not (Test-Path $SummaryFilePath)) {
        return "Summary file not found"
    }
    
    $summaryContent = Get-Content -Path $SummaryFilePath -Raw -Encoding UTF8
    $summaryFileName = Split-Path -Leaf $SummaryFilePath
    $subject = "Power BI Backup Summary - $summaryFileName"
    
    $preview = @"
═══════════════════════════════════════════════════════════════════
EMAIL PREVIEW
═══════════════════════════════════════════════════════════════════
From: $FromEmail
Subject: $subject
───────────────────────────────────────────────────────────────────
Body:
───────────────────────────────────────────────────────────────────
Power BI Backup Summary Report

Please find the backup summary below.

$summaryContent

---
This is an automated message from the Power BI Backup System.
Generated on: $(Get-Date)
═══════════════════════════════════════════════════════════════════
"@
    
    return $preview
}

function Send-SummaryEmail {
    <#
    .SYNOPSIS
    Sends email with summary file content
    #>
    param(
        [string]$SummaryFilePath,
        [array]$Recipients,
        [string]$FromEmail,
        [string]$SmtpServer = "",
        [int]$SmtpPort = 0,
        [switch]$UseSSL = $false
    )
    
    # Use .env values if not provided
    if ([string]::IsNullOrWhiteSpace($SmtpServer)) {
        $SmtpServer = Get-EnvValue -Key "SMTP_SERVER" -DefaultValue ""
        if ([string]::IsNullOrWhiteSpace($SmtpServer)) {
            Write-Error "SMTP_SERVER is required. Please set it in .env file or provide -SmtpServer parameter."
            return
        }
    }
    if ($SmtpPort -eq 0) {
        $portStr = Get-EnvValue -Key "SMTP_PORT" -DefaultValue ""
        if (-not [string]::IsNullOrWhiteSpace($portStr)) {
            $SmtpPort = [int]$portStr
        } else {
            Write-Error "SMTP_PORT is required. Please set it in .env file or provide -SmtpPort parameter."
            return
        }
    }
    if (-not $UseSSL) {
        $useSslStr = Get-EnvValue -Key "SMTP_USE_SSL" -DefaultValue "true"
        $UseSSL = ($useSslStr -eq "true" -or $useSslStr -eq "1" -or $useSslStr -eq "yes")
    }
    
    if (-not (Test-Path $SummaryFilePath)) {
        throw "Summary file not found: $SummaryFilePath"
    }
    
    # Read summary content
    $summaryContent = Get-Content -Path $SummaryFilePath -Raw -Encoding UTF8
    
    # Extract file name for subject
    $summaryFileName = Split-Path -Leaf $SummaryFilePath
    $emailSubject = "Power BI Backup Summary - $summaryFileName"
    
    # Build recipient list
    $emailRecipients = @()
    foreach ($recipient in $Recipients) {
        $email = Get-EmailAddress -Domain $recipient.Domain -Username $recipient.Username
        if ($email) {
            $emailRecipients += $email
        }
    }
    
    if ($emailRecipients.Count -eq 0) {
        throw "No valid email recipients found"
    }
    
    # Validate From email
    if ([string]::IsNullOrWhiteSpace($FromEmail)) {
        throw "From email address is required"
    }
    if (-not (Test-EmailAddress -EmailAddress $FromEmail)) {
        throw "Invalid From email address format: $FromEmail"
    }
    
    # Create email message
    $emailBody = @"
Power BI Backup Summary Report

Please find the backup summary below.

$summaryContent

---
This is an automated message from the Power BI Backup System.
Generated on: $(Get-Date)
"@
    
    # Get stored credentials for From email
    $credential = Get-FromEmailCredential -FromEmail $FromEmail
    
    # If no stored credentials, try to get and store them
    if (-not $credential) {
        Write-Host "`n=== EMAIL CREDENTIALS REQUIRED ===" -ForegroundColor Yellow
        Write-Host "No stored credentials found for: $FromEmail" -ForegroundColor Cyan
        Write-Host "To send emails, you need the password for this email account." -ForegroundColor Gray
        Write-Host "For Office 365, use your email password or app-specific password." -ForegroundColor Gray
        Write-Host ""
        
        $credential = Get-Credential -Message "Enter SMTP credentials for $FromEmail" -UserName $FromEmail
        if ($credential) {
            # Try to save credentials for future use
            try {
                Set-FromEmailCredential -FromEmail $FromEmail -Credential $credential
            }
            catch {
                Write-Host "⚠ Could not save credentials: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
        else {
            throw "Email sending cancelled - no credentials provided"
        }
    }
    
    try {
        # Send email with credentials
        $params = @{
            From = $FromEmail
            To = $emailRecipients
            Subject = $emailSubject
            Body = $emailBody
            BodyAsHtml = $false
            Encoding = [System.Text.Encoding]::UTF8
            SmtpServer = $SmtpServer
            Port = $SmtpPort
            UseSsl = $UseSSL
            Credential = $credential
        }
        
        try {
            Send-MailMessage @params -ErrorAction Stop
            Write-Host "✓ Email sent successfully from: $FromEmail" -ForegroundColor Green
            Write-Host "  To: $($emailRecipients -join ', ')" -ForegroundColor Green
            return $true
        }
        catch {
            # If credentials are invalid, try refreshing them
            if ($_.Exception.Message -match "authentication|credential|password|unauthorized|forbidden") {
                Write-Host "⚠ Authentication failed. Credentials may be expired or incorrect." -ForegroundColor Yellow
                Write-Host "Attempting to refresh credentials..." -ForegroundColor Cyan
                
                $credential = Get-FromEmailCredential -FromEmail $FromEmail -ForceRefresh
                if (-not $credential) {
                    $credential = Get-Credential -Message "Enter SMTP credentials for $FromEmail (previous credentials invalid)" -UserName $FromEmail
                    if ($credential) {
                        Set-FromEmailCredential -FromEmail $FromEmail -Credential $credential
                    }
                }
                
                if ($credential) {
                    $params.Credential = $credential
                    Send-MailMessage @params -ErrorAction Stop
                    Write-Host "✓ Email sent successfully from: $FromEmail" -ForegroundColor Green
                    Write-Host "  To: $($emailRecipients -join ', ')" -ForegroundColor Green
                    return $true
                }
                else {
                    throw "Email sending cancelled - no valid credentials provided"
                }
            }
            else {
                throw "Failed to send email: $($_.Exception.Message)"
            }
        }
    }
    catch {
        throw "Failed to send email: $($_.Exception.Message)"
    }
}

function Show-EmailSenderDialog {
    <#
    .SYNOPSIS
    Shows the GUI dialog for email sender configuration
    #>
    param(
        [string]$InitialSummaryPath = ""
    )
    
    # Import existing configuration
    $emailConfig = Import-EmailConfig
    # Use script scope so all event handlers can access the same variable
    $script:recipients = if ($emailConfig.Recipients) { $emailConfig.Recipients } else { @() }
    $fromEmail = $emailConfig.FromEmail
    
    # Create the main form
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Power BI Backup Summary Email Sender"
    $form.Size = New-Object System.Drawing.Size(900, 850)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.BackColor = [System.Drawing.Color]::WhiteSmoke
    
    # Title label
    $titleLabel = New-Object System.Windows.Forms.Label
    $titleLabel.Text = "Power BI Backup Summary Email Sender"
    $titleLabel.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
    $titleLabel.Location = New-Object System.Drawing.Point(20, 20)
    $titleLabel.Size = New-Object System.Drawing.Size(700, 30)
    $titleLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $titleLabel.ForeColor = [System.Drawing.Color]::DarkBlue
    $form.Controls.Add($titleLabel)
    
    # Summary File Path section
    $summaryLabel = New-Object System.Windows.Forms.Label
    $summaryLabel.Text = "Summary File Path:"
    $summaryLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $summaryLabel.Location = New-Object System.Drawing.Point(20, 70)
    $summaryLabel.Size = New-Object System.Drawing.Size(150, 20)
    $form.Controls.Add($summaryLabel)
    
    $summaryTextBox = New-Object System.Windows.Forms.TextBox
    $summaryTextBox.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $summaryTextBox.Location = New-Object System.Drawing.Point(20, 95)
    $summaryTextBox.Size = New-Object System.Drawing.Size(470, 24)
    $summaryTextBox.Text = if ($InitialSummaryPath) { $InitialSummaryPath } else { "" }
    $summaryTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $summaryTextBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left
    $form.Controls.Add($summaryTextBox)
    
    # Try to find latest summary automatically if not provided
    if ([string]::IsNullOrWhiteSpace($InitialSummaryPath)) {
        $latestSummary = Find-LatestSummaryFile
        if ($latestSummary) {
            $summaryTextBox.Text = $latestSummary
        }
    }
    
    $browseSummaryButton = New-Object System.Windows.Forms.Button
    $browseSummaryButton.Text = "Browse..."
    $browseSummaryButton.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $browseSummaryButton.Location = New-Object System.Drawing.Point(500, 93)
    $browseSummaryButton.Size = New-Object System.Drawing.Size(75, 28)
    $browseSummaryButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($browseSummaryButton)
    
    $findLatestButton = New-Object System.Windows.Forms.Button
    $findLatestButton.Text = "Find Latest"
    $findLatestButton.Font = New-Object System.Drawing.Font("Segoe UI", 8)
    $findLatestButton.Location = New-Object System.Drawing.Point(585, 93)
    $findLatestButton.Size = New-Object System.Drawing.Size(75, 28)
    $findLatestButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($findLatestButton)
    
    $browseSummaryButton.Add_Click({
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Title = "Select Summary File"
        $ofd.Filter = "Text files (*.txt)|*.txt|All files (*.*)|*.*"
        $ofd.CheckFileExists = $true
        try { 
            if ($summaryTextBox.Text) {
                $ofd.InitialDirectory = [System.IO.Path]::GetDirectoryName($summaryTextBox.Text)
            }
        } catch {}
        if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $summaryTextBox.Text = $ofd.FileName
        }
    })
    
    $findLatestButton.Add_Click({
        $latestSummary = Find-LatestSummaryFile
        if ($latestSummary) {
            $summaryTextBox.Text = $latestSummary
            [System.Windows.Forms.MessageBox]::Show("Latest summary file found: `n$latestSummary", "Found Latest Summary", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            # Refresh email preview when summary changes
            if ($previewTextBox) {
                $previewTextBox.Text = Get-EmailFormat -SummaryFilePath $latestSummary -FromEmail $fromEmailTextBox.Text
            }
        }
        else {
            [System.Windows.Forms.MessageBox]::Show("No summary files found. Please run the backup script first or browse to select a summary file.", "No Summary Found", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
    })
    
    # From Email section
    $fromLabel = New-Object System.Windows.Forms.Label
    $fromLabel.Text = "From Email Address:"
    $fromLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $fromLabel.Location = New-Object System.Drawing.Point(20, 130)
    $fromLabel.Size = New-Object System.Drawing.Size(180, 20)
    $form.Controls.Add($fromLabel)
    
    $fromEmailTextBox = New-Object System.Windows.Forms.TextBox
    $fromEmailTextBox.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $fromEmailTextBox.Location = New-Object System.Drawing.Point(20, 153)
    $fromEmailTextBox.Size = New-Object System.Drawing.Size(350, 24)
    $fromEmailTextBox.Text = $fromEmail
    $fromEmailTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $fromEmailTextBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left
    $form.Controls.Add($fromEmailTextBox)
    
    $fromHintLabel = New-Object System.Windows.Forms.Label
    $fromHintLabel.Text = "e.g. noreply@company.com or your.email@company.com"
    $fromHintLabel.Font = New-Object System.Drawing.Font("Segoe UI", 8)
    $fromHintLabel.Location = New-Object System.Drawing.Point(20, 177)
    $fromHintLabel.Size = New-Object System.Drawing.Size(450, 16)
    $fromHintLabel.ForeColor = [System.Drawing.Color]::Gray
    $form.Controls.Add($fromHintLabel)
    
    # Set Credentials button for From email
    $setCredentialsButton = New-Object System.Windows.Forms.Button
    $setCredentialsButton.Text = "Set Password"
    $setCredentialsButton.Font = New-Object System.Drawing.Font("Segoe UI", 8)
    $setCredentialsButton.Location = New-Object System.Drawing.Point(380, 152)
    $setCredentialsButton.Size = New-Object System.Drawing.Size(100, 26)
    $setCredentialsButton.BackColor = [System.Drawing.Color]::SteelBlue
    $setCredentialsButton.ForeColor = [System.Drawing.Color]::White
    $setCredentialsButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $form.Controls.Add($setCredentialsButton)
    
    $setCredentialsButton.Add_Click({
        $fromEmail = $fromEmailTextBox.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($fromEmail)) {
            [System.Windows.Forms.MessageBox]::Show("Please enter a From email address first.", "Missing Email", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
            return
        }
        
        try {
            Set-FromEmailCredential -FromEmail $fromEmail
            [System.Windows.Forms.MessageBox]::Show("Password saved successfully for: $fromEmail`n`nCredentials are stored securely in Windows Credential Manager.", "Credentials Saved", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show("Failed to save credentials: $($_.Exception.Message)", "Error", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    })
    
    # Info label about credentials
    $credInfoLabel = New-Object System.Windows.Forms.Label
    $credInfoLabel.Text = "💡 Click 'Set Password' to store the password for sending emails"
    $credInfoLabel.Font = New-Object System.Drawing.Font("Segoe UI", 7)
    $credInfoLabel.Location = New-Object System.Drawing.Point(490, 177)
    $credInfoLabel.Size = New-Object System.Drawing.Size(380, 16)
    $credInfoLabel.ForeColor = [System.Drawing.Color]::DarkBlue
    $form.Controls.Add($credInfoLabel)
    
    # Recipients section
    $recipientsLabel = New-Object System.Windows.Forms.Label
    $recipientsLabel.Text = "Email Recipients:"
    $recipientsLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $recipientsLabel.Location = New-Object System.Drawing.Point(20, 210)
    $recipientsLabel.Size = New-Object System.Drawing.Size(150, 20)
    $form.Controls.Add($recipientsLabel)
    
    # Domain input
    $domainLabel = New-Object System.Windows.Forms.Label
    $domainLabel.Text = "Domain:"
    $domainLabel.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $domainLabel.Location = New-Object System.Drawing.Point(20, 240)
    $domainLabel.Size = New-Object System.Drawing.Size(80, 20)
    $form.Controls.Add($domainLabel)
    
    $domainTextBox = New-Object System.Windows.Forms.TextBox
    $domainTextBox.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $domainTextBox.Location = New-Object System.Drawing.Point(100, 238)
    $domainTextBox.Size = New-Object System.Drawing.Size(200, 24)
    $domainTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $form.Controls.Add($domainTextBox)
    
    # Add hint label for domain
    $domainHintLabel = New-Object System.Windows.Forms.Label
    $domainHintLabel.Text = "e.g. @company.com"
    $domainHintLabel.Font = New-Object System.Drawing.Font("Segoe UI", 8)
    $domainHintLabel.Location = New-Object System.Drawing.Point(100, 262)
    $domainHintLabel.Size = New-Object System.Drawing.Size(200, 16)
    $domainHintLabel.ForeColor = [System.Drawing.Color]::Gray
    $form.Controls.Add($domainHintLabel)
    
    # Username input
    $usernameLabel = New-Object System.Windows.Forms.Label
    $usernameLabel.Text = "Username:"
    $usernameLabel.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $usernameLabel.Location = New-Object System.Drawing.Point(320, 240)
    $usernameLabel.Size = New-Object System.Drawing.Size(80, 20)
    $form.Controls.Add($usernameLabel)
    
    $usernameTextBox = New-Object System.Windows.Forms.TextBox
    $usernameTextBox.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $usernameTextBox.Location = New-Object System.Drawing.Point(400, 238)
    $usernameTextBox.Size = New-Object System.Drawing.Size(200, 24)
    $usernameTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $form.Controls.Add($usernameTextBox)
    
    # Add hint label for username
    $usernameHintLabel = New-Object System.Windows.Forms.Label
    $usernameHintLabel.Text = "e.g. john.doe"
    $usernameHintLabel.Font = New-Object System.Drawing.Font("Segoe UI", 8)
    $usernameHintLabel.Location = New-Object System.Drawing.Point(400, 262)
    $usernameHintLabel.Size = New-Object System.Drawing.Size(200, 16)
    $usernameHintLabel.ForeColor = [System.Drawing.Color]::Gray
    $form.Controls.Add($usernameHintLabel)
    
    # Add button
    $addButton = New-Object System.Windows.Forms.Button
    $addButton.Text = "Add Recipient"
    $addButton.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $addButton.Location = New-Object System.Drawing.Point(610, 237)
    $addButton.Size = New-Object System.Drawing.Size(100, 28)
    $addButton.BackColor = [System.Drawing.Color]::DodgerBlue
    $addButton.ForeColor = [System.Drawing.Color]::White
    $addButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $addButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($addButton)
    
    # Recipients list (DataGridView)
    $dgv = New-Object System.Windows.Forms.DataGridView
    $dgv.Location = New-Object System.Drawing.Point(20, 300)
    $dgv.Size = New-Object System.Drawing.Size(690, 200)
    $dgv.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right -bor [System.Windows.Forms.AnchorStyles]::Bottom
    $dgv.BackgroundColor = [System.Drawing.Color]::White
    $dgv.RowHeadersVisible = $false
    $dgv.AllowUserToAddRows = $false
    $dgv.AllowUserToDeleteRows = $false
    $dgv.AllowUserToResizeColumns = $false
    $dgv.AllowUserToResizeRows = $false
    $dgv.AutoSizeColumnsMode = 'Fill'
    $dgv.SelectionMode = 'FullRowSelect'
    $dgv.ReadOnly = $false
    $dgv.EnableHeadersVisualStyles = $false
    $dgv.ColumnHeadersDefaultCellStyle.BackColor = [System.Drawing.Color]::WhiteSmoke
    $dgv.ColumnHeadersDefaultCellStyle.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $dgv.DefaultCellStyle.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $dgv.DefaultCellStyle.SelectionBackColor = [System.Drawing.Color]::LightBlue
    $dgv.DefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::Black
    $dgv.RowTemplate.Height = 28
    $dgv.BorderStyle = 'None'
    
    # Add columns
    $colDomain = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colDomain.HeaderText = "Domain"
    $colDomain.Name = "Domain"
    $colDomain.Width = 250
    $colDomain.AutoSizeMode = 'Fill'
    $dgv.Columns.Add($colDomain) | Out-Null
    
    $colUsername = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colUsername.HeaderText = "Username"
    $colUsername.Name = "Username"
    $colUsername.Width = 250
    $colUsername.AutoSizeMode = 'Fill'
    $dgv.Columns.Add($colUsername) | Out-Null
    
    $colEmail = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $colEmail.HeaderText = "Email Address"
    $colEmail.Name = "EmailAddress"
    $colEmail.Width = 300
    $colEmail.ReadOnly = $true
    $colEmail.AutoSizeMode = 'Fill'
    $dgv.Columns.Add($colEmail) | Out-Null
    
    # Create remove icon bitmap
    $iconBitmap = New-Object System.Drawing.Bitmap 20, 20
    $g = [System.Drawing.Graphics]::FromImage($iconBitmap)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
    $g.Clear([System.Drawing.Color]::White)
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::Red), 3
    $g.DrawLine($pen, 4, 4, 16, 16)
    $g.DrawLine($pen, 16, 4, 4, 16)
    $pen.Dispose()
    $g.Dispose()
    
    $imgCol = New-Object System.Windows.Forms.DataGridViewImageColumn
    $imgCol.HeaderText = ""
    $imgCol.Name = "Remove"
    $imgCol.Width = 40
    $imgCol.ImageLayout = 'Zoom'
    $imgCol.ReadOnly = $true
    $dgv.Columns.Add($imgCol) | Out-Null
    
    # Function to refresh the grid
    $refreshGrid = {
        $dgv.Rows.Clear()
        foreach ($recipient in $script:recipients) {
            $email = Get-EmailAddress -Domain $recipient.Domain -Username $recipient.Username
            $null = $dgv.Rows.Add($recipient.Domain, $recipient.Username, $email, $iconBitmap)
        }
        $dgv.Refresh()
    }
    
    # Load existing recipients into grid
    & $refreshGrid
    
    # Add button click handler
    $addButton.Add_Click({
        $domain = $domainTextBox.Text.Trim()
        $username = $usernameTextBox.Text.Trim()
        
        if ([string]::IsNullOrWhiteSpace($domain) -or [string]::IsNullOrWhiteSpace($username)) {
            [System.Windows.Forms.MessageBox]::Show("Please enter both Domain and Username.", "Validation Error", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
            return
        }
        
        # Check for duplicates
        $exists = $script:recipients | Where-Object { $_.Domain -eq $domain -and $_.Username -eq $username }
        if ($exists) {
            [System.Windows.Forms.MessageBox]::Show("This recipient already exists in the list.", "Duplicate Entry", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
            return
        }
        
        # Add to list (use ArrayList or ensure proper array addition)
        if ($script:recipients.Count -eq 0) {
            $script:recipients = @([PSCustomObject]@{
                Domain = $domain
                Username = $username
            })
        } else {
            $script:recipients = $script:recipients + [PSCustomObject]@{
                Domain = $domain
                Username = $username
            }
        }
        
        # Save to config
        Export-EmailConfig -Recipients $script:recipients -FromEmail $fromEmailTextBox.Text
        
        # Refresh grid
        & $refreshGrid
        
        # Clear input fields
        $domainTextBox.Text = ""
        $usernameTextBox.Text = ""
        
        Write-Host "✓ Recipient added: $username@$domain" -ForegroundColor Green
    })
    
    # Remove button handler (click on icon column)
    $dgv.Add_CellMouseMove({
        param($grid, $e)
        if ($e.ColumnIndex -eq 3 -and $e.RowIndex -ge 0) {
            $dgv.Cursor = [System.Windows.Forms.Cursors]::Hand
        } else {
            $dgv.Cursor = [System.Windows.Forms.Cursors]::Default
        }
    })
    
    $dgv.Add_CellClick({
        param($gridCtrl, $e)
        if ($e.ColumnIndex -eq 3 -and $e.RowIndex -ge 0) {
            $domain = $dgv.Rows[$e.RowIndex].Cells[0].Value
            $username = $dgv.Rows[$e.RowIndex].Cells[1].Value
            $email = Get-EmailAddress -Domain $domain -Username $username
            
            $confirm = [System.Windows.Forms.MessageBox]::Show("Remove recipient '$email'?", "Confirm Remove", [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($confirm -eq [System.Windows.Forms.DialogResult]::Yes) {
                $recipients = $recipients | Where-Object { -not ($_.Domain -eq $domain -and $_.Username -eq $username) }
                Export-EmailRecipients -Recipients $recipients
                & $refreshGrid
                Write-Host "✓ Recipient removed: $email" -ForegroundColor Yellow
            }
        }
    })
    
    # Allow editing domain/username directly in grid
    $dgv.add_CellEndEdit({
        param($grid, $e)
        $editedRow = $dgv.Rows[$e.RowIndex]
        $newDomain = $editedRow.Cells[0].Value
        $newUsername = $editedRow.Cells[1].Value
        
        if ([string]::IsNullOrWhiteSpace($newDomain) -or [string]::IsNullOrWhiteSpace($newUsername)) {
            [System.Windows.Forms.MessageBox]::Show("Domain and Username cannot be empty.", "Validation Error", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
            & $refreshGrid
            return
        }
        
        # Update the recipient
        $oldRecipient = $script:recipients[$e.RowIndex]
        $oldRecipient.Domain = $newDomain
        $oldRecipient.Username = $newUsername
        
        # Update email column
        $newEmail = Get-EmailAddress -Domain $newDomain -Username $newUsername
        $editedRow.Cells[2].Value = $newEmail
        
        # Save to config
        Export-EmailConfig -Recipients $script:recipients -FromEmail $fromEmailTextBox.Text
    })
    
    $form.Controls.Add($dgv)
    
    # Email Preview section
    $previewLabel = New-Object System.Windows.Forms.Label
    $previewLabel.Text = "Email Format Preview:"
    $previewLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $previewLabel.Location = New-Object System.Drawing.Point(20, 520)
    $previewLabel.Size = New-Object System.Drawing.Size(200, 20)
    $previewLabel.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left
    $form.Controls.Add($previewLabel)
    
    $previewTextBox = New-Object System.Windows.Forms.TextBox
    $previewTextBox.Font = New-Object System.Drawing.Font("Consolas", 8)
    $previewTextBox.Location = New-Object System.Drawing.Point(20, 545)
    $previewTextBox.Size = New-Object System.Drawing.Size(690, 120)
    $previewTextBox.Multiline = $true
    $previewTextBox.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $previewTextBox.ReadOnly = $true
    $previewTextBox.BackColor = [System.Drawing.Color]::White
    $previewTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $previewTextBox.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($previewTextBox)
    
    # Update preview function
    $updatePreview = {
        $summaryPath = $summaryTextBox.Text.Trim()
        $fromEmail = $fromEmailTextBox.Text.Trim()
        if ($summaryPath -and $fromEmail -and (Test-Path $summaryPath)) {
            $previewTextBox.Text = Get-EmailFormat -SummaryFilePath $summaryPath -FromEmail $fromEmail
        } else {
            $previewTextBox.Text = "Please select a summary file and enter a From email address to see preview."
        }
    }
    
    # Update preview when summary or from email changes
    $summaryTextBox.Add_TextChanged($updatePreview)
    $fromEmailTextBox.Add_TextChanged({
        Export-EmailConfig -Recipients $script:recipients -FromEmail $fromEmailTextBox.Text
        & $updatePreview
    })
    
    # Initial preview
    & $updatePreview
    
    # Buttons at bottom
    $scheduleButton = New-Object System.Windows.Forms.Button
    $scheduleButton.Text = "Schedule Email"
    $scheduleButton.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $scheduleButton.Location = New-Object System.Drawing.Point(20, 680)
    $scheduleButton.Size = New-Object System.Drawing.Size(120, 35)
    $scheduleButton.BackColor = [System.Drawing.Color]::Orange
    $scheduleButton.ForeColor = [System.Drawing.Color]::White
    $scheduleButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $scheduleButton.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left
    $form.Controls.Add($scheduleButton)
    
    $sendButton = New-Object System.Windows.Forms.Button
    $sendButton.Text = "Send Email"
    $sendButton.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $sendButton.Location = New-Object System.Drawing.Point(600, 680)
    $sendButton.Size = New-Object System.Drawing.Size(110, 40)
    $sendButton.BackColor = [System.Drawing.Color]::Green
    $sendButton.ForeColor = [System.Drawing.Color]::White
    $sendButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $sendButton.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($sendButton)
    
    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = "Cancel"
    $cancelButton.Font = New-Object System.Drawing.Font("Segoe UI", 9)
    $cancelButton.Location = New-Object System.Drawing.Point(720, 685)
    $cancelButton.Size = New-Object System.Drawing.Size(80, 35)
    $cancelButton.BackColor = [System.Drawing.Color]::LightGray
    $cancelButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $cancelButton.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.CancelButton = $cancelButton
    $form.Controls.Add($cancelButton)
    
    # Schedule button click handler
    $scheduleButton.Add_Click({
        # Get email script path dynamically
        $emailScript = $PSCommandPath
        if (-not $emailScript -or [string]::IsNullOrWhiteSpace($emailScript)) {
            # Try to get from script directory
            $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }
            $emailScript = Join-Path $scriptDir "PowerBI-EmailNotification.ps1"
        }
        
        # Get Task Scheduler script path dynamically (same directory as this script)
        $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }
        $taskSchedulerPath = Join-Path $scriptDir "PowerBI-TaskScheduler.ps1"
        
        if (Test-Path $taskSchedulerPath) {
            Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$taskSchedulerPath`" -ScriptPath `"$emailScript`" -Show"
        } else {
            [System.Windows.Forms.MessageBox]::Show("Task Scheduler script not found at: $taskSchedulerPath`n`nYou can manually create a scheduled task to run:`n`n$emailScript", "Schedule Email", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        }
    })
    
    # Send button click handler
    $sendButton.Add_Click({
        if ($script:recipients.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("Please add at least one recipient before sending.", "No Recipients", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
            return
        }
        
        $summaryPath = $summaryTextBox.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($summaryPath) -or -not (Test-Path $summaryPath)) {
            [System.Windows.Forms.MessageBox]::Show("Please select a valid summary file.", "Invalid File", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
            return
        }
        
        $fromEmailValue = $fromEmailTextBox.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($fromEmailValue)) {
            [System.Windows.Forms.MessageBox]::Show("Please enter a From email address.", "Missing From Email", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
            return
        }
        
        # Save config before sending
        Export-EmailConfig -Recipients $script:recipients -FromEmail $fromEmailValue
        
        # Disable send button during sending
        $sendButton.Enabled = $false
        $sendButton.Text = "Sending..."
        
        try {
            Send-SummaryEmail -SummaryFilePath $summaryPath -Recipients $script:recipients -FromEmail $fromEmailValue
            [System.Windows.Forms.MessageBox]::Show("Email sent successfully from: $fromEmailValue`nTo all recipients!", "Success", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $form.Close()
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show("Failed to send email: $($_.Exception.Message)", "Error", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
            $sendButton.Enabled = $true
            $sendButton.Text = "Send Email"
        }
    })
    
    # Show the form
    $result = $form.ShowDialog()
    
    return @{
        Success = ($result -eq [System.Windows.Forms.DialogResult]::OK)
        Recipients = $recipients
        SummaryPath = $summaryTextBox.Text
    }
}


# ===================================================================
# EXPORT FUNCTIONS
# ===================================================================
Export-ModuleMember -Function Get-EmailConfigPath, Import-EmailConfig, Export-EmailConfig, Get-EmailAddress, Get-FromEmailCredential, Set-FromEmailCredential, Find-LatestSummaryFile, Get-EmailFormat, Send-SummaryEmail, Show-EmailSenderDialog
