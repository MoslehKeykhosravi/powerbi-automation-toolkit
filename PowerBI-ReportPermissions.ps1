# ===================================================================
# Power BI Report Server - User Access Permissions Manager
# GUI Application for Managing Report Permissions
# ===================================================================
param(
    [string]$ConfigPath = "",
    [switch]$Show
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ===================================================================
# LOAD MODULES
# ===================================================================
$SCRIPT_DIR = if ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }

# Load PowerBI-Common module
$commonModulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Common\PowerBI-Common.psm1"
if (Test-Path $commonModulePath) {
    Import-Module $commonModulePath -Force -ErrorAction Stop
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

# Load PowerBI-Permissions module
$modulePath = Join-Path $SCRIPT_DIR "Modules\PowerBI-Permissions\PowerBI-Permissions.psd1"
if (Test-Path $modulePath) {
    Import-Module $modulePath -Force -ErrorAction Stop
    Write-Verbose "PowerBI-Permissions module loaded successfully"
} else {
    Write-Error "PowerBI-Permissions module not found at: $modulePath"
    exit 1
}

# ===================================================================
# FUNCTIONS
# ===================================================================
# All functions are now in Modules/PowerBI-Permissions/PowerBI-Permissions.psm1
# ===================================================================

# ===================================================================
# MAIN EXECUTION
# ===================================================================

# Get config path if not provided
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

if ($Show) {
    Show-ReportPermissionsGUI -ConfigPath $ConfigPath
} else {
    Show-ReportPermissionsGUI -ConfigPath $ConfigPath
}
