# Power BI Automation - Troubleshooting Guide

This guide helps you resolve common issues with the Power BI Automation Suite.

## Table of Contents

1. [Installation Issues](#installation-issues)
2. [Configuration Issues](#configuration-issues)
3. [Credential Issues](#credential-issues)
4. [Network Connectivity Issues](#network-connectivity-issues)
5. [Backup Issues](#backup-issues)
6. [Email Notification Issues](#email-notification-issues)
7. [Performance Issues](#performance-issues)

## Installation Issues

### Module Not Found

**Problem:** Scripts report "PowerBI-Common module not found"

**Solution:**
1. Verify the module exists at `Modules\PowerBI-Common\PowerBI-Common.psm1`
2. Check that the script is running from the correct directory
3. Manually import the module: `Import-Module .\Modules\PowerBI-Common\PowerBI-Common.psm1`

### Execution Policy Error

**Problem:** "Scripts cannot be run because execution policy is restricted"

**Solution:**
```powershell
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
```

## Configuration Issues

### Configuration File Not Found

**Problem:** "Configuration file not found"

**Solution:**
1. Run the configuration wizard: `.\PowerBI-Backup.ps1 -Configuration`
2. Or manually create the configuration file at the default location
3. Check that the path in `.env` file (DEFAULT_CONFIG_PATH) is correct

### Invalid Configuration Format

**Problem:** "Failed to load configuration"

**Solution:**
1. Verify the XML file is not corrupted
2. Check that the file structure matches the expected format
3. Create a new configuration file if needed

## Credential Issues

### Credentials Not Found

**Problem:** "Shared credentials not found"

**Solution:**
1. Run `.\PowerBI-Launcher.ps1` and click "Manage Credentials"
2. Or run `.\PowerBI-Backup.ps1 -Configuration` to set up credentials
3. Verify Windows Credential Manager is accessible

### Invalid Credentials

**Problem:** "Authentication failed" or "Access denied"

**Solution:**
1. Verify credentials are correct
2. Check that the account has access to the Power BI server
3. Test credentials manually by accessing the server URL in a browser
4. Update credentials using the credential management dialog

### Credential Manager Not Available

**Problem:** "CredentialManager module not available"

**Solution:**
```powershell
Install-Module -Name CredentialManager -Scope CurrentUser
```

The script will fall back to XML file storage if Credential Manager is unavailable.

## Network Connectivity Issues

### Cannot Connect to Server

**Problem:** "Cannot connect to Power BI server"

**Solution:**
1. Verify the server URL is correct and accessible
2. Check network connectivity: `Test-NetworkConnectivity -Uri "https://your-server.com"`
3. Verify firewall rules allow connection
4. Check if the server requires VPN connection
5. Test the URL in a web browser

### SSL Certificate Errors

**Problem:** "SSL certificate validation failed"

**Solution:**
1. Verify the certificate is valid: `Test-SSLCertificate -Uri "https://your-server.com"`
2. Check certificate expiration date
3. Contact server administrator if certificate is expired
4. Temporarily disable SSL validation (not recommended for production)

### Timeout Errors

**Problem:** "Request timed out"

**Solution:**
1. Check network latency to the server
2. Increase timeout values in `.env` file
3. Verify server is not overloaded
4. Check for network congestion

## Backup Issues

### Backup Directory Creation Failed

**Problem:** "Failed to create backup directory"

**Solution:**
1. Verify write permissions to the backup path
2. Check available disk space: `Test-DiskSpace -Path "C:\Backups" -MinimumGB 10`
3. Ensure the path exists or can be created
4. Run PowerShell as Administrator if needed

### Reports Not Found

**Problem:** "No reports found" or "0 reports downloaded"

**Solution:**
1. Verify credentials have access to reports
2. Check that reports exist on the server
3. Verify the API endpoints are accessible
4. Check server logs for access denied errors

### Download Failures

**Problem:** "Download failed" for specific reports

**Solution:**
1. Check individual report permissions
2. Verify report is not corrupted on server
3. Check available disk space
4. Review log files for specific error messages
5. Try downloading the report manually from the server

### Slow Backup Performance

**Problem:** Backups take too long

**Solution:**
1. Enable parallel processing (if not already enabled)
2. Check network bandwidth
3. Reduce number of servers backed up simultaneously
4. Use incremental backups for unchanged reports
5. Check server performance

## Email Notification Issues

### Email Not Sending

**Problem:** "Failed to send email"

**Solution:**
1. Verify SMTP server settings (must be configured in .env file)
2. Check email credentials are correct
3. For Office 365, use app password if MFA is enabled
4. Verify firewall allows SMTP traffic (port 587)
5. Test SMTP connection manually

### Invalid Email Address

**Problem:** "Invalid email address format"

**Solution:**
1. Verify email format: `user@domain.com`
2. Check for typos in email addresses
3. Use `Test-EmailAddress` function to validate addresses

### Email Credentials Not Saved

**Problem:** "Email credentials not found"

**Solution:**
1. Re-enter email credentials in the email configuration dialog
2. Verify Credential Manager is accessible
3. Check that credentials are saved correctly

## Performance Issues

### High Memory Usage

**Problem:** Script uses too much memory

**Solution:**
1. Process servers sequentially instead of in parallel
2. Reduce batch sizes for report processing
3. Clear configuration cache: `Clear-ConfigurationCache`
4. Close other applications to free memory

### Slow Network Operations

**Problem:** Network operations are slow

**Solution:**
1. Check network bandwidth and latency
2. Enable retry logic (already enabled by default)
3. Reduce retry attempts if network is consistently slow
4. Use faster network connection if available

## Log Files

### Finding Log Files

Log files are stored in: `%LOCALAPPDATA%\PBI_Backup_Config\Logs\`

### Log File Names

- `PowerBI-Backup_YYYYMMDD_HHMMSS.log` - Backup operation logs
- `ConnectionStrings_YYYYMMDD_HHMMSS.log` - Connection string extraction logs
- `audit_YYYYMMDD.log` - Audit logs (security operations)

### Reading Log Files

```powershell
# View latest backup log
Get-ChildItem "$env:LOCALAPPDATA\PBI_Backup_Config\Logs\PowerBI-Backup_*.log" | 
    Sort-Object LastWriteTime -Descending | 
    Select-Object -First 1 | 
    Get-Content -Tail 50
```

## Health Checks

### Running Health Checks Manually

```powershell
Import-Module .\Modules\PowerBI-Common\PowerBI-Common.psm1
$health = Invoke-HealthCheck -Servers @("https://your-server.com") -Credential $cred -BackupPath "C:\Backups"
$health.Checks
```

### Health Check Failures

If health checks fail:
1. Review the specific check that failed
2. Address the underlying issue (network, credentials, disk space, etc.)
3. Re-run health checks to verify fix

## Getting Help

If you cannot resolve an issue:

1. Check the log files for detailed error messages
2. Review this troubleshooting guide
3. Check the [README.md](../README.md) for additional information
4. Review the [architecture documentation](architecture.md) for system overview
5. Open an issue in the repository with:
   - Error message
   - Log file excerpts
   - Steps to reproduce
   - System information

## Common Error Messages

### "Module 'PowerBI-Common' could not be loaded"

**Cause:** Module path is incorrect or module file is missing

**Fix:** Verify module exists and path is correct

### "Access is denied"

**Cause:** Insufficient permissions

**Fix:** Run as Administrator or grant required permissions

### "The remote server returned an error: (401) Unauthorized"

**Cause:** Invalid credentials

**Fix:** Update credentials using credential management

### "The remote server returned an error: (500) Internal Server Error"

**Cause:** Server-side error (may be expected for some operations)

**Fix:** Check server status, retry operation

### "Cannot bind parameter because it is null"

**Cause:** Required parameter not provided

**Fix:** Check script parameters and configuration

