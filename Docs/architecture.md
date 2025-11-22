# Power BI Automation - Architecture Documentation

## Overview

The Power BI Automation Suite is a modular PowerShell-based system for automating Power BI Report Server management tasks including backups, connection string extraction, permission management, and email notifications.

## System Architecture

### High-Level Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                    Power BI Automation Suite                │
├─────────────────────────────────────────────────────────────┤
│                                                             │
│  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐       │
│  │   Scripts    │  │   Modules    │  │    Tests     │       │
│  │              │  │              │  │              │       │
│  │ - Launcher   │  │ - Common     │  │ - Unit       │       │
│  │ - Backup     │  │ - Backup     │  │ - Integration│       │
│  │ - Connection │  │ - Connection │  │              │       │
│  │ - Permissions│  │ - Permissions│  │              │       │
│  │ - Email      │  │ - Email      │  │              │       │
│  └──────────────┘  └──────────────┘  └──────────────┘       │
│                                                             │
└─────────────────────────────────────────────────────────────┘
         │                    │                    │
         ▼                    ▼                    ▼
   ┌──────────────┐    ┌──────────────┐    ┌──────────────┐
   │ Power BI     │    │ Configuration│    │   Logging    │
   │ Servers      │    │   Files      │    │   System     │
   └──────────────┘    └──────────────┘    └──────────────┘
```

## Module Structure

### PowerBI-Common Module

The core module providing shared functionality:

**Location:** `Modules/PowerBI-Common/PowerBI-Common.psm1`

**Key Functions:**
- Configuration management (Get-PBIConfiguration, Clear-ConfigurationCache)
- Logging (Write-LogInfo, Write-LogWarning, Write-LogError)
- Error handling (Invoke-SafeCommand, Format-ErrorMessage)
- Retry logic (Invoke-RestMethodWithRetry, Invoke-WebRequestWithRetry)
- Health checks (Invoke-HealthCheck, Test-NetworkConnectivity)
- Security (Test-SSLCertificate, Set-HTTPSUri, Write-AuditLog)
- Input validation (Test-EmailAddress, Test-UrlFormat, Clear-Input)
- Utilities (Get-ScriptDirectory, Get-EnvValue, Test-IsAdministrator)

### Module Dependencies

```
PowerBI-Common (Core)
    │
    ├─── PowerBI-Backup (uses Common)
    ├─── PowerBI-ConnectionStrings (uses Common)
    ├─── PowerBI-Permissions (uses Common)
    └─── PowerBI-Email (uses Common)
```

## Data Flow

### Backup Process Flow

```
1. Script Execution
   │
   ├── Load Configuration (cached)
   ├── Load Credentials (from Credential Manager)
   ├── Run Health Checks
   │
2. For Each Server
   │
   ├── Test Connectivity
   ├── Get Reports List (API call with retry)
   │
3. For Each Report
   │
   ├── Download Report (with retry)
   ├── Save to Backup Directory
   ├── Update Metadata
   │
4. Generate Summary
   │
   └── Send Email Notification (optional)
```

### Connection String Extraction Flow

```
1. Load Configuration
   │
2. For Each Server
   │
   ├── Get Reports List
   ├── For Each Report
   │   ├── Extract Connection Strings
   │   └── Store in Results
   │
3. Import to SQL Server
   │
   └── Generate Summary
```

## Configuration Management

### Configuration File Structure

**Location:** XML file (path configured in `.env` file via `DEFAULT_CONFIG_PATH`)

**Structure:**
```xml
<Configuration>
  <GlobalSettings>
    <BackupRoot>C:\Backups\PowerBI</BackupRoot>
    <SharedCredentials>
      <UserName>domain\username</UserName>
      <IsConfigured>true</IsConfigured>
      <LastUpdated>2024-01-01 12:00:00</LastUpdated>
    </SharedCredentials>
  </GlobalSettings>
  <Servers>
    <Server>
      <Name>Production</Name>
      <ReportServerUrl>https://prod.company.com/power_bi</ReportServerUrl>
      <BackupRoot>C:\Backups\PowerBI\Production</BackupRoot>
    </Server>
  </Servers>
</Configuration>
```

### Configuration Caching

- Configuration is loaded once and cached in memory
- Cache is invalidated when configuration file is modified
- Use `Clear-ConfigurationCache` to force reload

## Credential Management

### Storage Methods (Priority Order)

1. **Windows Credential Manager** (Primary)
   - Encrypted storage
   - Accessible to user or system
   - Persistence: LocalMachine or Enterprise

2. **XML Files** (Fallback)
   - Location: `%LOCALAPPDATA%\PBI_Backup_Config\`
   - Less secure but functional
   - Used when Credential Manager unavailable

### Credential Flow

```
1. Check Credential Manager
   │
   ├── Found → Use credentials
   │
   └── Not Found → Check XML fallback
       │
       ├── Found → Use credentials
       │
       └── Not Found → Prompt user (if not background mode)
```

## Error Handling Strategy

### Error Handling Layers

1. **Function Level**
   - Try-catch blocks in all functions
   - Use `Invoke-SafeCommand` wrapper

2. **Script Level**
   - Catch and log all errors
   - Continue processing other items on failure
   - Collect errors for summary report

3. **Retry Logic**
   - Automatic retry for network operations
   - Exponential backoff
   - Configurable retry count

### Error Logging

- All errors logged with timestamp
- Errors include stack trace in verbose mode
- Errors written to log files and console
- Audit log for security-sensitive errors

## Security Architecture

### Security Layers

1. **Credential Security**
   - Encrypted storage in Credential Manager
   - SecureString for password parameters
   - No passwords in logs

2. **Network Security**
   - SSL/TLS certificate validation
   - HTTPS enforcement
   - Certificate pinning support

3. **Input Validation**
   - Email format validation
   - URL format validation
   - Path sanitization
   - Injection attack prevention

4. **Audit Logging**
   - Security-sensitive operations logged
   - Timestamp and user tracking
   - Separate audit log files

## Performance Optimizations

### Caching Strategy

- Configuration cached in memory
- Server metadata cached
- Cache invalidation on changes

### Parallel Processing

- Multiple servers processed in parallel (configurable)
- Multiple reports downloaded concurrently
- Concurrency limits to prevent overload

### Incremental Backups

- Track last backup timestamp per report
- Only backup changed reports
- Full backup option available

## Logging Architecture

### Log Types

1. **Application Logs**
   - Location: `%LOCALAPPDATA%\PBI_Backup_Config\Logs\`
   - Format: `[Timestamp] [Level] Message`
   - Rotation: Automatic (30 days retention)

2. **Audit Logs**
   - Location: `%LOCALAPPDATA%\PBI_Backup_Config\Logs\Audit\`
   - Format: `[Timestamp] [AUDIT] User | Action | Details`
   - Retention: 90 days

### Log Rotation

- Old logs removed after retention period
- Logs compressed after specified days
- Automatic cleanup on module load

## Testing Architecture

### Test Structure

```
Tests/
├── PowerBI-Common.Tests.ps1      (Unit tests)
├── PowerBI-Backup.Tests.ps1      (Unit tests)
├── PowerBI-ConnectionStrings.Tests.ps1 (Unit tests)
└── Integration.Tests.ps1          (Integration tests)
```

### Test Coverage Goals

- 80%+ code coverage
- All functions have unit tests
- Integration tests for workflows
- Mock external dependencies

## Deployment Architecture

### File Structure

```
PowerBI-Automation/
├── Modules/              (PowerShell modules)
├── Scripts/              (Executable scripts)
├── Tests/                (Test files)
├── Docs/                 (Documentation)
├── Config/               (Configuration templates)
└── .env                  (Environment variables)
```

### Installation Requirements

- Windows 10/11 or Windows Server 2016+
- PowerShell 5.1+
- CredentialManager module (optional)
- Network access to Power BI servers

## Extension Points

### Adding New Modules

1. Create module directory: `Modules/NewModule/`
2. Create module file: `NewModule.psm1`
3. Create manifest: `NewModule.psd1`
4. Import PowerBI-Common module
5. Export functions in manifest

### Adding New Scripts

1. Create script in `Scripts/` directory
2. Import PowerBI-Common module
3. Use common functions for consistency
4. Follow error handling patterns
5. Add tests

## Future Enhancements

### Planned Features

- REST API for remote management
- Web-based dashboard
- Database backend for configuration
- Advanced reporting and analytics
- Multi-tenant support

### Architecture Improvements

- Event-driven architecture
- Plugin system
- Configuration versioning
- Distributed processing
- Cloud storage integration

