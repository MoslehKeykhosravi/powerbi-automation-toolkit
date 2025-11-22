# ===================================================================
# Get Active Directory Domain Controller Information
# Run this script on a Windows domain-joined computer to get LDAP settings
# ===================================================================

# ===================================================================
# LOAD ENVIRONMENT VARIABLES FROM .env FILE
# ===================================================================
$SCRIPT_DIR = if ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }
$ENV_LOADER = Join-Path $SCRIPT_DIR "PowerBI-EnvLoader.ps1"
if (Test-Path $ENV_LOADER) {
    . $ENV_LOADER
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

Write-Host "`n=== Active Directory Domain Controller Information ===" -ForegroundColor Cyan
Write-Host "This script will help you configure LDAP for the web application" -ForegroundColor Gray
Write-Host ""

try {
    # Method 1: Using ActiveDirectory Module (preferred)
    if (Get-Module -ListAvailable -Name ActiveDirectory) {
        Import-Module ActiveDirectory -ErrorAction Stop
        
        Write-Host "✓ Using ActiveDirectory module" -ForegroundColor Green
        Write-Host ""
        
        # Get Domain Controller
        $dc = Get-ADDomainController -Discover -ErrorAction Stop
        
        Write-Host "Domain Controller Information:" -ForegroundColor Yellow
        Write-Host "  Hostname: $($dc.HostName)" -ForegroundColor White
        Write-Host "  IPv4 Address: $($dc.IPv4Address)" -ForegroundColor White
        Write-Host "  Domain: $($dc.Domain)" -ForegroundColor White
        Write-Host "  Forest: $($dc.Forest)" -ForegroundColor White
        Write-Host ""
        
        # Get Domain Info
        $domain = Get-ADDomain -ErrorAction Stop
        $searchBase = $domain.DistinguishedName
        
        Write-Host "Domain Information:" -ForegroundColor Yellow
        Write-Host "  DNS Root: $($domain.DNSRoot)" -ForegroundColor White
        Write-Host "  NetBIOS Name: $($domain.NetBIOSName)" -ForegroundColor White
        Write-Host "  Distinguished Name: $searchBase" -ForegroundColor White
        Write-Host ""
        
        # Generate .env configuration
        Write-Host "=== COPY THESE VALUES TO YOUR .env FILE ===" -ForegroundColor Green
        Write-Host ""
        Write-Host "# Active Directory Configuration" -ForegroundColor Gray
        Write-Host "LDAP_URL=ldap://$($dc.IPv4Address)" -ForegroundColor Cyan
        # Use .env values if available, otherwise show placeholders
        $ldapBindDn = Get-EnvValue -Key "LDAP_BIND_DN" -DefaultValue ""
        $ldapBindPassword = Get-EnvValue -Key "LDAP_BIND_PASSWORD" -DefaultValue ""
        if ([string]::IsNullOrWhiteSpace($ldapBindDn)) {
            Write-Host "LDAP_BIND_DN=<your-ldap-username>@$($domain.DNSRoot)" -ForegroundColor Cyan
        } else {
            Write-Host "LDAP_BIND_DN=$ldapBindDn" -ForegroundColor Cyan
        }
        if ([string]::IsNullOrWhiteSpace($ldapBindPassword)) {
            Write-Host "LDAP_BIND_PASSWORD=<your-ldap-password>" -ForegroundColor Cyan
        } else {
            Write-Host "LDAP_BIND_PASSWORD=*** (already configured in .env)" -ForegroundColor DarkCyan
        }
        Write-Host "LDAP_SEARCH_BASE=$searchBase" -ForegroundColor Cyan
        Write-Host ""
        
        # Alternative with hostname
        Write-Host "Alternative (using hostname instead of IP):" -ForegroundColor Gray
        Write-Host "LDAP_URL=ldap://$($dc.HostName)" -ForegroundColor DarkCyan
        Write-Host ""
        
        # Test connectivity
        Write-Host "Testing LDAP connectivity..." -ForegroundColor Yellow
        $testConnection = Test-Connection -ComputerName $dc.IPv4Address -Count 1 -Quiet
        if ($testConnection) {
            Write-Host "✓ Domain Controller is reachable at $($dc.IPv4Address)" -ForegroundColor Green
        } else {
            Write-Host "✗ Cannot ping Domain Controller at $($dc.IPv4Address)" -ForegroundColor Red
        }
        
        # Test LDAP port
        Write-Host "Testing LDAP port 389..." -ForegroundColor Yellow
        $tcpClient = New-Object System.Net.Sockets.TcpClient
        try {
            $tcpClient.Connect($dc.IPv4Address, 389)
            Write-Host "✓ LDAP port 389 is open" -ForegroundColor Green
            $tcpClient.Close()
        } catch {
            Write-Host "✗ Cannot connect to LDAP port 389" -ForegroundColor Red
        }
        
    } else {
        # Method 2: Using .NET Framework (fallback)
        Write-Host "⚠ ActiveDirectory module not available, using .NET Framework" -ForegroundColor Yellow
        Write-Host ""
        
        # Get current domain
        $currentDomain = [System.DirectoryServices.ActiveDirectory.Domain]::GetCurrentDomain()
        
        Write-Host "Domain Information:" -ForegroundColor Yellow
        Write-Host "  Name: $($currentDomain.Name)" -ForegroundColor White
        Write-Host ""
        
        Write-Host "Domain Controllers:" -ForegroundColor Yellow
        foreach ($dc in $currentDomain.DomainControllers) {
            Write-Host "  • $($dc.Name) - IP: $($dc.IPAddress)" -ForegroundColor White
        }
        Write-Host ""
        
        # Get primary DC
        $primaryDC = $currentDomain.DomainControllers[0]
        
        # Build search base from domain name
        $domainParts = $currentDomain.Name.Split('.')
        $searchBase = ($domainParts | ForEach-Object { "DC=$_" }) -join ','
        
        Write-Host "=== COPY THESE VALUES TO YOUR .env FILE ===" -ForegroundColor Green
        Write-Host ""
        Write-Host "# Active Directory Configuration" -ForegroundColor Gray
        Write-Host "LDAP_URL=ldap://$($primaryDC.IPAddress)" -ForegroundColor Cyan
        # Use .env values if available, otherwise show placeholders
        $ldapBindDn = Get-EnvValue -Key "LDAP_BIND_DN" -DefaultValue ""
        $ldapBindPassword = Get-EnvValue -Key "LDAP_BIND_PASSWORD" -DefaultValue ""
        if ([string]::IsNullOrWhiteSpace($ldapBindDn)) {
            Write-Host "LDAP_BIND_DN=<your-ldap-username>@$($currentDomain.Name)" -ForegroundColor Cyan
        } else {
            Write-Host "LDAP_BIND_DN=$ldapBindDn" -ForegroundColor Cyan
        }
        if ([string]::IsNullOrWhiteSpace($ldapBindPassword)) {
            Write-Host "LDAP_BIND_PASSWORD=<your-ldap-password>" -ForegroundColor Cyan
        } else {
            Write-Host "LDAP_BIND_PASSWORD=*** (already configured in .env)" -ForegroundColor DarkCyan
        }
        Write-Host "LDAP_SEARCH_BASE=$searchBase" -ForegroundColor Cyan
        Write-Host ""
    }
    
    Write-Host ""
    Write-Host "=== NEXT STEPS ===" -ForegroundColor Cyan
    Write-Host "1. Copy the LDAP_URL, LDAP_BIND_DN, LDAP_BIND_PASSWORD, LDAP_SEARCH_BASE values above" -ForegroundColor White
    Write-Host "2. Edit the file: pbi-web-app/backend/.env" -ForegroundColor White
    Write-Host "3. Replace the LDAP_* values with the ones shown above" -ForegroundColor White
    Write-Host "4. Restart Docker: docker compose restart backend" -ForegroundColor White
    Write-Host "5. Test the 'Select from AD' feature in the web app" -ForegroundColor White
    Write-Host ""
    
} catch {
    Write-Host "✗ Error: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ""
    Write-Host "Make sure you're running this on a domain-joined Windows computer." -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Manual Steps:" -ForegroundColor Yellow
    Write-Host "1. Open Command Prompt and run: ipconfig /all" -ForegroundColor White
    Write-Host "2. Look for 'DNS Servers' - that's likely your DC" -ForegroundColor White
    Write-Host "3. Or ask your IT admin for the Domain Controller IP address" -ForegroundColor White
}

Write-Host ""
Read-Host "Press Enter to exit"

