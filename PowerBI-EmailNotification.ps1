# ===================================================================
# Power BI Backup Summary Email Sender
# GUI-based Email Notification System
# ===================================================================

param(
    [string]$SummaryFilePath = "",
    [switch]$ShowDialog
)

# Add Windows Forms assembly for GUI
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ===================================================================
# LOAD MODULES
# ===================================================================
$SCRIPT_DIR = if ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }

# Load PowerBI-Common module
$commonModulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Common\PowerBI-Common.psm1"
if (Test-Path $commonModulePath) {
    try {
        Import-Module $commonModulePath -Force -ErrorAction Stop
        Write-Verbose "PowerBI-Common module loaded successfully"
    } catch {
        Write-Warning "Failed to load PowerBI-Common module: $($_.Exception.Message)"
        # Fallback: Load environment variables from .env file
        $ENV_LOADER = Join-Path $SCRIPT_DIR "PowerBI-EnvLoader.ps1"
        if (Test-Path $ENV_LOADER) {
            . $ENV_LOADER
        }
    }
} else {
    # Fallback: Load environment variables from .env file if module not found
    $ENV_LOADER = Join-Path $SCRIPT_DIR "PowerBI-EnvLoader.ps1"
    if (Test-Path $ENV_LOADER) {
        . $ENV_LOADER
    } else {
        Write-Warning "PowerBI-Common module and PowerBI-EnvLoader.ps1 not found. Some features may not work."
    }
}

# Ensure Get-EnvValue function exists (fallback if module didn't load)
if (-not (Get-Command -Name "Get-EnvValue" -ErrorAction SilentlyContinue)) {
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
}

# Load PowerBI-Email module
$modulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Email\PowerBI-Email.psd1"
if (Test-Path $modulePath) {
    Import-Module $modulePath -Force -ErrorAction Stop
    Write-Verbose "PowerBI-Email module loaded successfully"
} else {
    Write-Error "PowerBI-Email module not found at: $modulePath"
    exit 1
}

# ===================================================================
# MAIN EXECUTION
# ===================================================================

try {
    if ($ShowDialog -or [string]::IsNullOrWhiteSpace($SummaryFilePath)) {
        # Show GUI dialog
        $result = Show-EmailSenderDialog -InitialSummaryPath $SummaryFilePath
    }
    else {
        # Command-line mode (load recipients and send)
        Write-Host "=== EMAIL SENDER (Command-Line Mode) ===" -ForegroundColor Green
        
        if (-not (Test-Path $SummaryFilePath)) {
            Write-Host "Error: Summary file not found: $SummaryFilePath" -ForegroundColor Red
            Write-Host "Use -ShowDialog to open the GUI, or provide a valid -SummaryFilePath" -ForegroundColor Yellow
            exit 1
        }
        
        $emailConfig = Import-EmailConfig
        $recipients = $emailConfig.Recipients
        $fromEmail = $emailConfig.FromEmail
        
        if ($recipients.Count -eq 0 -or [string]::IsNullOrWhiteSpace($fromEmail)) {
            Write-Host "No recipients or From email configured. Opening GUI to configure..." -ForegroundColor Yellow
            $result = Show-EmailSenderDialog -InitialSummaryPath $SummaryFilePath
        }
        else {
            Write-Host "Sending email from: $fromEmail" -ForegroundColor Cyan
            Write-Host "To $($recipients.Count) recipient(s)..." -ForegroundColor Cyan
            Send-SummaryEmail -SummaryFilePath $SummaryFilePath -Recipients $recipients -FromEmail $fromEmail
            Write-Host "✓ Email sent successfully!" -ForegroundColor Green
        }
    }
}
catch {
    Write-Error "Email sender failed: $_"
    exit 1
}

