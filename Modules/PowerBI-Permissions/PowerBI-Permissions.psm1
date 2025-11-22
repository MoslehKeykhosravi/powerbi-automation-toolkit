# ===================================================================
# PowerBI-Permissions Module
# Extracted from PowerBI-ReportPermissions.ps1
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
function Get-SharedCredential {
    param(
        [string]$ConfigPath
    )
    
    $credentialTarget = "PBI_Backup_Shared"
    
    try {
        $credential = Get-StoredCredential -Target $credentialTarget -ErrorAction Stop
        if ($credential) {
            return $credential
        }
    }
    catch {
        $localCredDir = Join-Path $env:LOCALAPPDATA "PBI_Backup_Config"
        $localCredFile = Join-Path $localCredDir "shared.cred.xml"
        if (Test-Path $localCredFile) {
            try {
                $credential = Import-Clixml -Path $localCredFile
                if ($credential -and ($credential -is [System.Management.Automation.PSCredential])) {
                    return $credential
                }
            }
            catch {}
        }
    }
    
    Write-Host "`n=== CREDENTIALS REQUIRED ===" -ForegroundColor Yellow
    $credential = Get-Credential -Message "Enter credentials for Power BI Report Server"
    if (-not $credential) {
        throw "No credentials provided."
    }
    
    return $credential
}

function Get-ADUsersAndGroups {
    param(
        [string]$SearchFilter = "*",
        [int]$MaxResults = 500
    )
    
    $results = @()
    
    # Normalize search filter - if it doesn't have wildcards, add them for partial matching
    $normalizedFilter = $SearchFilter.Trim()
    if ([string]::IsNullOrWhiteSpace($normalizedFilter)) {
        $normalizedFilter = "*"
    }
    # Add wildcards for partial matching if not already present
    if (-not $normalizedFilter.Contains("*")) {
        $normalizedFilter = "*$normalizedFilter*"
    }
    
    Write-Host "  Search filter: '$SearchFilter' -> Normalized: '$normalizedFilter'" -ForegroundColor Gray
    
    try {
        # Try using ActiveDirectory module first (if available)
        if (Get-Module -ListAvailable -Name ActiveDirectory) {
            Import-Module ActiveDirectory -ErrorAction Stop
            
            Write-Host "  Using ActiveDirectory module..." -ForegroundColor Gray
            
            # Get users - search in Name, SamAccountName, and DisplayName
            $users = Get-ADUser -Filter "Name -like '$normalizedFilter' -or SamAccountName -like '$normalizedFilter' -or DisplayName -like '$normalizedFilter'" -Properties SamAccountName, DisplayName, Department -ErrorAction Stop | Select-Object -First $MaxResults
            foreach ($user in $users) {
                $displayName = if ($user.DisplayName) { $user.DisplayName } else { $user.SamAccountName }
                $department = if ($user.Department) { " [$($user.Department)]" } else { "" }
                $results += [PSCustomObject]@{
                    Name = $user.SamAccountName
                    DisplayText = "$displayName ($($user.SamAccountName))$department"
                    Type = "User"
                }
            }
            
            # Get groups
            $groups = Get-ADGroup -Filter "Name -like '$normalizedFilter' -or SamAccountName -like '$normalizedFilter'" -Properties SamAccountName, Description -ErrorAction Stop | Select-Object -First $MaxResults
            foreach ($group in $groups) {
                $description = if ($group.Description) { " - $($group.Description)" } else { "" }
                $results += [PSCustomObject]@{
                    Name = $group.SamAccountName
                    DisplayText = "[Group] $($group.Name)$description"
                    Type = "Group"
                }
            }
            
            Write-Host "  ✓ Found $($results.Count) AD objects (using ActiveDirectory module)" -ForegroundColor Green
        }
        else {
            # Fallback to ADSI (works without AD module)
            Write-Host "  Using ADSI (ActiveDirectory module not available)..." -ForegroundColor Gray
            
            # Convert PowerShell wildcard to LDAP wildcard
            $ldapFilter = $normalizedFilter.Replace("*", "*")
            
            $searcher = New-Object DirectoryServices.DirectorySearcher
            $searcher.PageSize = 1000
            $searcher.SizeLimit = $MaxResults
            
            # Search for users - LDAP wildcards work directly
            $searcher.Filter = "(&(objectCategory=person)(objectClass=user)(|(cn=$ldapFilter)(sAMAccountName=$ldapFilter)(displayName=$ldapFilter)))"
            $searcher.PropertiesToLoad.AddRange(@("sAMAccountName", "displayName", "department"))
            
            $userResults = $searcher.FindAll()
            foreach ($result in $userResults) {
                $samAccountName = $result.Properties["samaccountname"][0]
                $displayName = if ($result.Properties["displayname"].Count -gt 0) { $result.Properties["displayname"][0] } else { $samAccountName }
                $department = if ($result.Properties["department"].Count -gt 0) { " [$($result.Properties["department"][0])]" } else { "" }
                
                $results += [PSCustomObject]@{
                    Name = $samAccountName
                    DisplayText = "$displayName ($samAccountName)$department"
                    Type = "User"
                }
            }
            
            # Search for groups
            $searcher.Filter = "(&(objectCategory=group)(|(cn=$ldapFilter)(sAMAccountName=$ldapFilter)))"
            $searcher.PropertiesToLoad.Clear()
            $searcher.PropertiesToLoad.AddRange(@("sAMAccountName", "name", "description"))
            
            $groupResults = $searcher.FindAll()
            foreach ($result in $groupResults) {
                $samAccountName = $result.Properties["samaccountname"][0]
                $name = if ($result.Properties["name"].Count -gt 0) { $result.Properties["name"][0] } else { $samAccountName }
                $description = if ($result.Properties["description"].Count -gt 0) { " - $($result.Properties["description"][0])" } else { "" }
                
                $results += [PSCustomObject]@{
                    Name = $samAccountName
                    DisplayText = "[Group] $name$description"
                    Type = "Group"
                }
            }
            
            Write-Host "  ✓ Found $($results.Count) AD objects (using ADSI)" -ForegroundColor Green
        }
    }
    catch {
        Write-Host "  ✗ Error querying Active Directory: $($_.Exception.Message)" -ForegroundColor Red
        throw
    }
    
    return $results
}

function Get-ReportsFromServer {
    param(
        [string]$ServerUri,
        [PSCredential]$Credential,
        [ref]$ErrorMessages
    )
    
    $headers = @{
        "Accept" = "application/json; charset=utf-8"
        "Accept-Charset" = "utf-8"
    }
    
    $allReports = @()
    $errorList = @()
    
    # Get Power BI Reports (PBIX)
    try {
        Write-Host "  Attempting to connect to: $ServerUri/api/v2.0/PowerBIReports" -ForegroundColor Gray
        $powerBIReportsUri = "$ServerUri/api/v2.0/PowerBIReports"
        $powerBIReports = Invoke-RestMethodWithRetry -Uri $powerBIReportsUri -Credential $Credential -Headers $headers -ErrorAction Stop
        
        if ($powerBIReports -and $powerBIReports.value) {
            Write-Host "  ✓ Found $($powerBIReports.value.Count) Power BI Reports (PBIX)" -ForegroundColor Green
            foreach ($report in $powerBIReports.value) {
                $path = if ($report.Path) { $report.Path } else { "/" }
                $allReports += [PSCustomObject]@{
                    Id = $report.Id
                    Name = $report.Name
                    Path = $path
                    Type = "Power BI (PBIX)"
                    FullPath = if ($path -eq "/") { "/$($report.Name)" } else { "$path/$($report.Name)" }
                }
            }
        } else {
            Write-Host "  ⚠ No Power BI Reports found (response was empty)" -ForegroundColor Yellow
        }
    }
    catch {
        $errorMsg = "Could not access Power BI Reports: $($_.Exception.Message)"
        Write-Host "  ✗ $errorMsg" -ForegroundColor Red
        $errorList += $errorMsg
        if ($_.Exception.Response) {
            $statusCode = $_.Exception.Response.StatusCode.value__
            Write-Host "  HTTP Status Code: $statusCode" -ForegroundColor Red
        }
    }
    
    # Get Paginated Reports (RDL)
    try {
        Write-Host "  Attempting to connect to: $ServerUri/api/v2.0/Reports" -ForegroundColor Gray
        $reportsUri = "$ServerUri/api/v2.0/Reports"
        $reports = Invoke-RestMethodWithRetry -Uri $reportsUri -Credential $Credential -Headers $headers -ErrorAction Stop
        
        if ($reports -and $reports.value) {
            Write-Host "  ✓ Found $($reports.value.Count) Paginated Reports (RDL)" -ForegroundColor Green
            foreach ($report in $reports.value) {
                $path = if ($report.Path) { $report.Path } else { "/" }
                $allReports += [PSCustomObject]@{
                    Id = $report.Id
                    Name = $report.Name
                    Path = $path
                    Type = "Paginated (RDL)"
                    FullPath = if ($path -eq "/") { "/$($report.Name)" } else { "$path/$($report.Name)" }
                }
            }
        } else {
            Write-Host "  ⚠ No Paginated Reports found (response was empty)" -ForegroundColor Yellow
        }
    }
    catch {
        $errorMsg = "Could not access Reports: $($_.Exception.Message)"
        Write-Host "  ✗ $errorMsg" -ForegroundColor Red
        $errorList += $errorMsg
        if ($_.Exception.Response) {
            $statusCode = $_.Exception.Response.StatusCode.value__
            Write-Host "  HTTP Status Code: $statusCode" -ForegroundColor Red
        }
    }
    
    if ($ErrorMessages) {
        $ErrorMessages.Value = $errorList -join "`n"
    }
    
    Write-Host "  Total reports found: $($allReports.Count)" -ForegroundColor Cyan
    return $allReports
}

function Get-ItemPolicies {
    param(
        [string]$ServerUri,
        [string]$ItemPath,
        [string]$ItemId = $null,
        [PSCredential]$Credential
    )
    
    $headers = @{
        "Accept" = "application/json; charset=utf-8"
    }
    
    # Try multiple endpoint formats (same order as Set-ItemPolicy)
    $uriFormats = @()
    
    # PRIMARY: Microsoft standard format using Id directly
    if ($ItemId) {
        $uriFormats += "$ServerUri/api/v2.0/PowerBIReports('$ItemId')/Policies"
        $uriFormats += "$ServerUri/api/v2.0/PowerBIReports($ItemId)/Policies"
        $uriFormats += "$ServerUri/api/v2.0/CatalogItems('$ItemId')/Policies"
        $uriFormats += "$ServerUri/api/v2.0/CatalogItems($ItemId)/Policies"
    }
    
    # ALTERNATIVE: ItemPath format
    if ($ItemPath) {
        $escapedPath = $ItemPath.Replace("'", "''")
        $encodedPath = [System.Uri]::EscapeDataString($ItemPath)
        $uriFormats += "$ServerUri/api/v2.0/CatalogItems(ItemPath='$escapedPath')/Policies"
        $uriFormats += "$ServerUri/api/v2.0/CatalogItems(ItemPath=$encodedPath)/Policies"
    }
    
    # ALTERNATIVE: ItemId parameter format
    if ($ItemId) {
        $uriFormats += "$ServerUri/api/v2.0/CatalogItems(ItemId='$ItemId')/Policies"
        $uriFormats += "$ServerUri/api/v2.0/CatalogItems(ItemId=$ItemId)/Policies"
    }
    
    # LEGACY: Direct Policies endpoint
    if ($ItemPath) {
        $escapedPath = $ItemPath.Replace("'", "''")
        $uriFormats += "$ServerUri/api/v2.0/Policies(ItemPath='$escapedPath')"
    }
    if ($ItemId) {
        $uriFormats += "$ServerUri/api/v2.0/Policies(ItemId='$ItemId')"
    }
    
    foreach ($uri in $uriFormats) {
        try {
            $policies = Invoke-RestMethodWithRetry -Uri $uri -Credential $Credential -Headers $headers -Method Get -ErrorAction Stop
            return $policies
        }
        catch {
            continue
        }
    }
    
    return $null
}

function Get-ReportUsers {
    param(
        [string]$ServerUri,
        [string]$ItemId,
        [string]$ItemPath,
        [PSCredential]$Credential
    )
    
    $policies = Get-ItemPolicies -ServerUri $ServerUri -ItemId $ItemId -ItemPath $ItemPath -Credential $Credential
    
    if ($null -eq $policies -or -not $policies.Policies) {
        return @()
    }
    
    $users = @()
    foreach ($policy in $policies.Policies) {
        if ($policy.GroupUserName) {
            $users += [PSCustomObject]@{
                UserName = $policy.GroupUserName
                Roles = $policy.Roles
            }
        }
    }
    
    return $users
}

function Rename-ReportItem {
    param(
        [string]$ServerUri,
        [string]$ItemId,
        [string]$ItemPath,
        [string]$NewName,
        [string]$ItemType = "Report",  # "Report" or "Folder"
        [PSCredential]$Credential
    )
    
    $headers = @{
        "Accept" = "application/json; charset=utf-8"
        "Content-Type" = "application/json"
    }
    
    try {
        Write-Host "`n=== RENAMING ITEM ===" -ForegroundColor Cyan
        Write-Host "  Type: $ItemType" -ForegroundColor White
        Write-Host "  Current Path: $ItemPath" -ForegroundColor White
        Write-Host "  New Name: $NewName" -ForegroundColor White
        
        # For folders, we need to first get the folder's ID
        if ($ItemType -eq "Folder" -and [string]::IsNullOrWhiteSpace($ItemId)) {
            Write-Host "  Retrieving folder ID..." -ForegroundColor Gray
            
            # Try to get folder information to retrieve its ID
            $getFolderUris = @()
            if ($ItemPath) {
                $getFolderUris += "$ServerUri/api/v2.0/Folders(Path='$ItemPath')"
                $getFolderUris += "$ServerUri/api/v2.0/CatalogItems(Path='$ItemPath')"
                $getFolderUris += "$ServerUri/api/v2.0/Folders?`$filter=Path eq '$ItemPath'"
            }
            
            foreach ($uri in $getFolderUris) {
                try {
                    Write-Host "  Trying to get folder info from: $uri" -ForegroundColor Gray
                    $folderInfo = Invoke-RestMethodWithRetry -Uri $uri -Credential $Credential -Headers $headers -Method Get -ErrorAction Stop
                    
                    # Extract ID from response
                    if ($folderInfo.Id) {
                        $ItemId = $folderInfo.Id
                        Write-Host "  ✓ Retrieved folder ID: $ItemId" -ForegroundColor Green
                        break
                    } elseif ($folderInfo.value -and $folderInfo.value.Count -gt 0 -and $folderInfo.value[0].Id) {
                        $ItemId = $folderInfo.value[0].Id
                        Write-Host "  ✓ Retrieved folder ID: $ItemId" -ForegroundColor Green
                        break
                    }
                }
                catch {
                    Write-Host "  ✗ Failed to get folder info: $($_.Exception.Message)" -ForegroundColor Yellow
                    continue
                }
            }
            
            if ([string]::IsNullOrWhiteSpace($ItemId)) {
                Write-Host "  ✗ Could not retrieve folder ID" -ForegroundColor Red
                return @{ Success = $false; Error = "Could not retrieve folder ID. Folder might not exist or you don't have access." }
            }
        }
        
        # Build URI based on item type
        $uriFormats = @()
        
        if ($ItemType -eq "Folder") {
            # For folders, use ID-based endpoints (now that we have the ID)
            if ($ItemId) {
                $uriFormats += @{ Uri = "$ServerUri/api/v2.0/Folders($ItemId)"; Name = "Folders with Id" }
                $uriFormats += @{ Uri = "$ServerUri/api/v2.0/Folders('$ItemId')"; Name = "Folders with Id (quoted)" }
                $uriFormats += @{ Uri = "$ServerUri/api/v2.0/CatalogItems($ItemId)"; Name = "CatalogItems with Id" }
                $uriFormats += @{ Uri = "$ServerUri/api/v2.0/CatalogItems('$ItemId')"; Name = "CatalogItems with Id (quoted)" }
            }
        } elseif ($ItemId) {
            # For reports, use PowerBIReports or Reports endpoint with ID
            $uriFormats += @{ Uri = "$ServerUri/api/v2.0/PowerBIReports($ItemId)"; Name = "PowerBIReports with Id" }
            $uriFormats += @{ Uri = "$ServerUri/api/v2.0/PowerBIReports('$ItemId')"; Name = "PowerBIReports with Id (quoted)" }
            $uriFormats += @{ Uri = "$ServerUri/api/v2.0/Reports($ItemId)"; Name = "Reports with Id" }
            $uriFormats += @{ Uri = "$ServerUri/api/v2.0/CatalogItems($ItemId)"; Name = "CatalogItems with Id" }
        }
        
        # Build request body with new name
        $requestBody = @{
            Name = $NewName
        } | ConvertTo-Json
        
        Write-Host "  Request body: $requestBody" -ForegroundColor Gray
        
        # Try each URI format
        $lastError = $null
        foreach ($format in $uriFormats) {
            try {
                Write-Host "  Trying endpoint: $($format.Name)..." -ForegroundColor Gray
                Write-Host "  URI: $($format.Uri)" -ForegroundColor Gray
                
                Invoke-RestMethodWithRetry -Uri $format.Uri -Credential $Credential -Headers $headers -Method Patch -Body $requestBody -ErrorAction Stop | Out-Null
                
                Write-Host "  ✓ Successfully renamed item using: $($format.Name)" -ForegroundColor Green
                return @{ Success = $true; Error = $null }
            }
            catch {
                $lastError = $_.Exception.Message
                Write-Host "  ✗ Failed: $lastError" -ForegroundColor Yellow
                continue
            }
        }
        
        # All attempts failed
        Write-Host "  ✗ Failed to rename item after all attempts" -ForegroundColor Red
        Write-Host "  Last error: $lastError" -ForegroundColor Red
        return @{ Success = $false; Error = $lastError }
    }
    catch {
        Write-Host "  ✗ Unexpected error: $($_.Exception.Message)" -ForegroundColor Red
        return @{ Success = $false; Error = $_.Exception.Message }
    }
}

function Set-ItemPolicy {
    param(
        [string]$ServerUri,
        [string]$ItemPath,
        [string]$ItemId = $null,
        [string]$UserName,
        [string[]]$Roles,
        [PSCredential]$Credential,
        [string]$ItemType = "Report"  # Can be "Report" or "Folder"
    )
    
    $headers = @{
        "Accept" = "application/json; charset=utf-8"
        "Content-Type" = "application/json"
    }
    
    try {
        # Use the tested working endpoint format (ItemId-based, not path-based)
        # Based on successful test: PowerBIReports($ItemId)/Policies (no quotes) works!
        $uriFormats = @()
        
        if ($ItemType -eq "Folder") {
            # For folders, use CatalogItems with path
            if ($ItemPath) {
                $escapedPath = $ItemPath.Replace("'", "''")
                $uriFormats += @{ Uri = "$ServerUri/api/v2.0/Folders(Path='$escapedPath')/Policies"; Name = "Folders with Path (with quotes)" }
                $uriFormats += @{ Uri = "$ServerUri/api/v2.0/CatalogItems(Path='$escapedPath')/Policies"; Name = "CatalogItems with Path (with quotes)" }
                $uriFormats += @{ Uri = "$ServerUri/api/v2.0/CatalogItems(ItemPath='$escapedPath')/Policies"; Name = "CatalogItems with ItemPath (with quotes)" }
            }
        } elseif ($ItemId) {
            # Primary: Tested working format (no quotes)
            $uriFormats += @{ Uri = "$ServerUri/api/v2.0/PowerBIReports($ItemId)/Policies"; Name = "PowerBIReports with Id (no quotes - TESTED WORKING)" }
            # Fallback: With quotes (in case server needs it)
            $uriFormats += @{ Uri = "$ServerUri/api/v2.0/PowerBIReports('$ItemId')/Policies"; Name = "PowerBIReports with Id (with quotes)" }
            # Fallback: CatalogItems format
            $uriFormats += @{ Uri = "$ServerUri/api/v2.0/CatalogItems($ItemId)/Policies"; Name = "CatalogItems with Id (no quotes)" }
        }
        
        Write-Host "  Attempting to set permissions for: $ItemPath" -ForegroundColor Gray
        
        # Note: Item verification removed for performance (GET policies will fail if item doesn't exist anyway)
        
        # First, try to get existing policies to preserve other users
        # Try multiple endpoint formats to find which one works (don't fail if GET doesn't work)
        $existingPolicies = $null
        foreach ($format in $uriFormats) {
            try {
                $existingPolicies = Invoke-RestMethodWithRetry -Uri $format.Uri -Credential $Credential -Headers $headers -Method Get -ErrorAction Stop
                Write-Host "  ✓ Retrieved existing policies using: $($format.Name)" -ForegroundColor Green
                
                # Debug: Show existing users and their roles
                if ($existingPolicies -and $existingPolicies.Policies) {
                    Write-Host "  ℹ Existing policies retrieved:" -ForegroundColor Gray
                    foreach ($ep in $existingPolicies.Policies) {
                        $roleNames = @()
                        if ($ep.Roles) {
                            foreach ($r in $ep.Roles) {
                                if ($r.Name) {
                                    $roleNames += $r.Name
                                } elseif ($r -is [string]) {
                                    $roleNames += $r
                                }
                            }
                        }
                        Write-Host "    • $($ep.GroupUserName): $($roleNames -join ', ')" -ForegroundColor Gray
                    }
                    
                    # CRITICAL DEBUG: Show raw structure for troubleshooting
                    Write-Host "  ℹ Existing policies structure (for debugging):" -ForegroundColor DarkGray
                    $existingPolicies | ConvertTo-Json -Depth 10 | Write-Host -ForegroundColor DarkGray
                }
                break
            }
            catch {
                # Continue trying other formats - it's OK if GET fails, we'll create new policies
                continue
            }
        }
        
        if ($null -eq $existingPolicies) {
            # If item doesn't have policies yet or error getting them, we'll create new ones
            Write-Host "  ℹ No existing policies found or could not retrieve them, creating new policy" -ForegroundColor Gray
        } else {
            # CRITICAL DEBUG: Validate existing policies structure
            Write-Host "  ℹ Validating existing policies structure..." -ForegroundColor DarkGray
            if (-not $existingPolicies.Policies) {
                Write-Host "  ⚠ WARNING: existingPolicies exists but has no Policies property!" -ForegroundColor Yellow
                Write-Host "  ⚠ Type: $($existingPolicies.GetType().FullName)" -ForegroundColor Yellow
                Write-Host "  ⚠ Properties: $($existingPolicies | Get-Member -MemberType Properties | ForEach-Object { $_.Name })" -ForegroundColor Yellow
            } elseif ($existingPolicies.Policies.Count -eq 0) {
                Write-Host "  ℹ existingPolicies.Policies is an empty array - will create new policy" -ForegroundColor Gray
            }
        }
        
        # Build policies array
        # CRITICAL: Roles MUST be sent as objects with Name/Description (matching GET format)
        # The server GET returns roles as objects, and PUT requires the same format!
        $policies = @()
        $userExists = $false
        
        # Helper function to get role object with Name/Description (matches server format)
        function Get-RoleObject {
            param([string]$RoleName)
            $roleMap = @{
                "Browser" = @{
                    "Name" = "Browser"
                    "Description" = "May view folders, reports and subscribe to reports."
                }
                "Content Manager" = @{
                    "Name" = "Content Manager"
                    "Description" = "May manage content in the Report Server.  This includes folders, reports and resources."
                }
                "My Reports" = @{
                    "Name" = "My Reports"
                    "Description" = "May publish reports and linked reports; manage folders, reports and resources in a users My Reports folder."
                }
                "Publisher" = @{
                    "Name" = "Publisher"
                    "Description" = "May publish reports and linked reports to the Report Server."
                }
                "Report Builder" = @{
                    "Name" = "Report Builder"
                    "Description" = "May view report definitions."
                }
            }
            return $roleMap[$RoleName]
        }
        
        # Helper function to convert roles to object format (matching server GET format)
        # Always returns an array of hashtables (never strings or PSCustomObjects)
        function Get-RoleObjects {
            param($roles)
            $roleObjects = @()
            
            # Handle null or empty
            if ($null -eq $roles) {
                return $roleObjects
            }
            
            # Normalize to array
            if (-not ($roles -is [array])) {
                $roles = @($roles)
            }
            
            foreach ($role in $roles) {
                if ($role -is [string]) {
                    # Convert string to hashtable object
                    $roleObj = Get-RoleObject -RoleName $role
                    if ($roleObj) {
                        $roleObjects += $roleObj
                    }
                } elseif ($role -is [PSCustomObject]) {
                    # Convert PSCustomObject to hashtable
                    if ($role.PSObject.Properties['Name']) {
                        $roleObjects += @{
                            Name = $role.Name
                            Description = if ($role.PSObject.Properties['Description']) { $role.Description } else { "" }
                        }
                    }
                } elseif ($role -is [hashtable]) {
                    # Already hashtable, but ensure it has required properties
                    if ($role.ContainsKey('Name')) {
                        $roleObjects += @{
                            Name = $role.Name
                            Description = if ($role.ContainsKey('Description')) { $role.Description } else { "" }
                        }
                    }
                }
            }
            return $roleObjects
        }
        
        # Track usernames we've added to prevent duplicates (case-insensitive)
        $addedUsers = @{}
        
        if ($existingPolicies -and $existingPolicies.Policies) {
            # Update existing policies - preserve other users, update/add the specified user
            # CRITICAL: Use case-insensitive comparison, but preserve server's exact casing
            foreach ($policy in $existingPolicies.Policies) {
                # Normalize username for comparison (case-insensitive and domain-agnostic)
                # Extract username without domain prefix for comparison
                $policyUser = $policy.GroupUserName
                if ($policyUser.Contains('\')) {
                    $policyUser = $policyUser.Split('\')[-1]  # Get last part after backslash
                }
                $normalizedUserName = $policyUser.ToLower()
                
                # Normalize input username the same way
                $inputUser = $UserName
                if ($inputUser.Contains('\')) {
                    $inputUser = $inputUser.Split('\')[-1]  # Get last part after backslash
                }
                
                # Case-insensitive comparison for username matching (domain-agnostic)
                $isMatch = ($normalizedUserName -eq $inputUser.ToLower())
                
                if ($isMatch) {
                    # Update existing policy for this user - ADD new roles to existing roles
                    # IMPORTANT: Use the server's exact casing from the existing policy
                    # CRITICAL: Roles must be objects with Name/Description
                    if (-not $addedUsers.ContainsKey($normalizedUserName)) {
                        # Get existing roles and new roles
                        $existingRoleNames = Get-RoleObjects -roles $policy.Roles | ForEach-Object { $_.Name }
                        
                        # Find which roles are new (not already present)
                        $newRoles = @()
                        $existingRolesInRequest = @()
                        foreach ($role in $Roles) {
                            if ($existingRoleNames -contains $role) {
                                $existingRolesInRequest += $role
                            } else {
                                $newRoles += $role
                            }
                        }
                        
                        # Convert existing roles to objects (preserve them)
                        $existingRoleObjects = Get-RoleObjects -roles $policy.Roles
                        
                        # If no new roles to add, user already has all requested roles
                        if ($newRoles.Count -eq 0) {
                            # User already has all these roles - no change needed
                            Write-Host "  ℹ User '$($policy.GroupUserName)' already has role(s): $($existingRolesInRequest -join ', ') - no change needed" -ForegroundColor Cyan
                            # Preserve existing policy as-is
                            $policies += @{
                                GroupUserName = $policy.GroupUserName
                                Roles = $existingRoleObjects
                            }
                            $addedUsers[$normalizedUserName] = $true
                            $userExists = $true
                            # Return a special code to indicate roles were skipped
                            return @{ Success = $true; SkippedRoles = $existingRolesInRequest }
                        }
                        
                        # Add new roles to existing roles
                        $roleObjects = @($existingRoleObjects)  # Start with existing roles
                        foreach ($role in $newRoles) {
                            $roleObj = Get-RoleObject -RoleName $role
                            if ($roleObj) {
                                $roleObjects += $roleObj
                            } else {
                                Write-Host "  ⚠ Warning: Role '$role' not found in role map, skipping" -ForegroundColor Yellow
                            }
                        }
                        
                        if ($roleObjects.Count -gt $existingRoleObjects.Count) {
                            Write-Host "  ℹ Adding role(s) to user '$($policy.GroupUserName)': New: $($newRoles -join ', '), Existing: $($existingRoleNames -join ', ')" -ForegroundColor Cyan
                            $policies += @{
                                GroupUserName = $policy.GroupUserName  # Use server's casing
                                Roles = $roleObjects  # Combine existing + new roles
                            }
                            $addedUsers[$normalizedUserName] = $true
                            $userExists = $true
                            Write-Host "  ℹ Found existing user with different casing: '$($policy.GroupUserName)' (using server's casing)" -ForegroundColor Cyan
                        } else {
                            Write-Host "  ⚠ Warning: No valid new roles to add, preserving existing roles" -ForegroundColor Yellow
                            # Preserve existing roles if no valid new roles found
                            $policies += @{
                                GroupUserName = $policy.GroupUserName
                                Roles = $existingRoleObjects
                            }
                            $addedUsers[$normalizedUserName] = $true
                            $userExists = $true
                        }
                    }
                } else {
                    # Keep existing policy for other users - convert to role objects immediately
                    if (-not $addedUsers.ContainsKey($normalizedUserName)) {
                        # Convert roles to hashtable objects (Get-RoleObjects always returns hashtables)
                        $existingRoleObjects = Get-RoleObjects -roles $policy.Roles
                        
                        if ($null -eq $existingRoleObjects -or $existingRoleObjects.Count -eq 0) {
                            Write-Host "  ⚠ Warning: User '$($policy.GroupUserName)' has no roles, skipping" -ForegroundColor Yellow
                            continue
                        }
                        
                        $policies += @{
                            GroupUserName = $policy.GroupUserName
                            Roles = @($existingRoleObjects)  # Force array format to prevent JSON collapse
                        }
                        $addedUsers[$normalizedUserName] = $true
                    }
                }
            }
        }
        
        if (-not $userExists) {
            # Add new policy for the specified user - use role object format
            # Normalize username for tracking (domain-agnostic)
            $normalizedNewUser = $UserName
            if ($normalizedNewUser.Contains('\')) {
                $normalizedNewUser = $normalizedNewUser.Split('\')[-1]  # Get last part after backslash
            }
            $normalizedNewUser = $normalizedNewUser.ToLower()
            if (-not $addedUsers.ContainsKey($normalizedNewUser)) {
                # Convert roles to role objects
                $roleObjects = @()
                foreach ($role in $Roles) {
                    $roleObj = Get-RoleObject -RoleName $role
                    if ($roleObj) {
                        $roleObjects += $roleObj
                    } else {
                        Write-Host "  ⚠ Warning: Role '$role' not found in role map, skipping" -ForegroundColor Yellow
                    }
                }
                
                if ($roleObjects.Count -gt 0) {
                    $policies += @{
                        GroupUserName = $UserName
                        Roles = $roleObjects  # Must be object format!
                    }
                    $addedUsers[$normalizedNewUser] = $true
                } else {
                    Write-Host "  ✗ Error: No valid roles found in role map" -ForegroundColor Red
                    return @{ Success = $false; SkippedRoles = @() }
                }
            }
        }
        
        Write-Host "  ℹ Prepared $($policies.Count) policy/policies for $($addedUsers.Count) unique user(s)" -ForegroundColor Gray
        
        # Debug: Show policies being sent (first few characters of JSON to identify issues)
        if ($policies.Count -gt 0) {
            Write-Host "  ℹ Policy summary:" -ForegroundColor Gray
            foreach ($p in $policies) {
                $roleNames = $p.Roles | ForEach-Object { if ($_.Name) { $_.Name } else { "Unknown" } }
                Write-Host "    • $($p.GroupUserName): $($roleNames -join ', ')" -ForegroundColor Gray
            }
        }
        
        # CRITICAL DEBUG: Detect potential issues with policy structure
        foreach ($p in $policies) {
            if (-not $p.GroupUserName) {
                Write-Host "  ⚠ WARNING: Found policy with null/empty GroupUserName!" -ForegroundColor Yellow
            }
            if (-not $p.Roles -or $p.Roles.Count -eq 0) {
                Write-Host "  ⚠ WARNING: Found policy for $($p.GroupUserName) with no roles!" -ForegroundColor Yellow
            }
            # Remove this validation - it was checking at the wrong time, roles ARE hashtables
            # foreach ($role in $p.Roles) {
            #     if (-not ($role -is [hashtable])) {
            #         Write-Host "  ⚠ WARNING: Role for $($p.GroupUserName) is not a hashtable: $($role.GetType().FullName)" -ForegroundColor Yellow
            #     } elseif (-not $role.ContainsKey('Name')) {
            #         Write-Host "  ⚠ WARNING: Role hashtable for $($p.GroupUserName) is missing 'Name' key!" -ForegroundColor Yellow
            #     }
            # }
        }
        
        # Validate policies before sending
        $hasDuplicates = $false
        $userNamesList = $policies | ForEach-Object { $_.GroupUserName }
        $uniqueUserNames = $userNamesList | Select-Object -Unique
        if ($userNamesList.Count -ne $uniqueUserNames.Count) {
            Write-Host "  ⚠ WARNING: Duplicate usernames detected in policies!" -ForegroundColor Yellow
            $hasDuplicates = $true
        }
        
        # Validate roles arrays - ensure no nulls or empty arrays
        foreach ($p in $policies) {
            if ($null -eq $p.Roles -or $p.Roles.Count -eq 0) {
                Write-Host "  ✗ ERROR: Policy for '$($p.GroupUserName)' has no roles - cannot send" -ForegroundColor Red
                return @{ Success = $false; SkippedRoles = @() }
            }
            # Check for duplicate roles within a single user's policy
            $roleNames = $p.Roles | ForEach-Object { if ($_.Name) { $_.Name } else { "" } } | Where-Object { $_ -ne "" }
            $uniqueRoles = $roleNames | Select-Object -Unique
            if ($roleNames.Count -ne $uniqueRoles.Count) {
                Write-Host "  ⚠ WARNING: User '$($p.GroupUserName)' has duplicate roles: $($roleNames -join ', ')" -ForegroundColor Yellow
                # Remove duplicates
                $uniqueRoleObjects = @()
                $seenRoles = @{}
                foreach ($r in $p.Roles) {
                    $roleName = if ($r.Name) { $r.Name } else { "" }
                    if ($roleName -and -not $seenRoles.ContainsKey($roleName)) {
                        $uniqueRoleObjects += $r
                        $seenRoles[$roleName] = $true
                    }
                }
                $p.Roles = $uniqueRoleObjects
                Write-Host "  ℹ Removed duplicate roles for '$($p.GroupUserName)'" -ForegroundColor Cyan
            }
        }
        
        if ($hasDuplicates) {
            Write-Host "  ✗ ERROR: Cannot proceed with duplicate usernames" -ForegroundColor Red
            return @{ Success = $false; SkippedRoles = @() }
        }
        
        # Build request body - TESTED FORMAT: Roles as objects with Name/Description
        # Based on successful test: Format with Policies wrapper and role objects works!
        
        # CRITICAL: Use same format as Test_SetPermission_Simple.ps1 which works!
        # Use -Depth 10 without -Compress to match working format
        $requestBodyObj = @{
            Policies = $policies
        }
        $requestBody = $requestBodyObj | ConvertTo-Json -Depth 10
        
        # CRITICAL FIX: PowerShell ConvertTo-Json collapses single-element arrays to objects
        # We need to replace "Roles": {...} with "Roles": [{...}] in the JSON
        # Find all instances of "Roles": followed by a single object and wrap in array
        $requestBody = $requestBody -replace '(?m)^(\s*"Roles"\s*:\s*)(\{[^}]+\})(\s*,?\s*)$', '$1[$2]$3'
        
        # DEBUG: Show the FULL request body for troubleshooting 500 errors
        Write-Host "  ℹ Full request body:" -ForegroundColor Cyan
        Write-Host $requestBody -ForegroundColor Cyan
        
        # Additional DEBUG: Show policies array structure to identify any issues
        Write-Host "  ℹ Policies array structure:" -ForegroundColor Gray
        foreach ($p in $policies) {
            $roleInfo = ($p.Roles | ForEach-Object { 
                if ($_.Name) { $_.Name } 
                elseif ($_ -is [string]) { $_ }
                else { "Unknown" }
            }) -join ", "
            Write-Host "    • $($p.GroupUserName): [$roleInfo]" -ForegroundColor Gray
        }
        
        # Set policies using PUT method - try all endpoint formats
        $attempts = $uriFormats
        
        $lastError = $null
        $lastStatusCode = $null
        
        foreach ($attempt in $attempts) {
            # Use the tested format: Policies wrapper with role objects
            try {
                Write-Host "  Trying endpoint: $($attempt.Name)..." -ForegroundColor Gray
                Write-Host "  URI: $($attempt.Uri)" -ForegroundColor Gray
                Write-Host "  Format: Policies wrapper with role objects (TESTED WORKING FORMAT)" -ForegroundColor Gray
                Invoke-RestMethodWithRetry -Uri $attempt.Uri -Credential $Credential -Headers $headers -Method Put -Body $requestBody -ErrorAction Stop | Out-Null
                Write-Host "  ✓ Successfully set permissions using: $($attempt.Name)" -ForegroundColor Green
                return @{ Success = $true; SkippedRoles = @() }
            }
            catch {
                $lastError = $_.Exception.Message
                $lastStatusCode = if ($_.Exception.Response) { $_.Exception.Response.StatusCode.value__ } else { $null }
                
                Write-Host "  ✗ Failed: $lastError" -ForegroundColor Yellow
                if ($lastStatusCode) {
                    Write-Host "  Status Code: $lastStatusCode" -ForegroundColor Yellow
                }
                
                # Try to get response body for more details - CRITICAL for 409/500 errors
                if ($_.Exception.Response) {
                    try {
                        # Make sure we can read the stream - may need to reset position
                        $responseStream = $_.Exception.Response.GetResponseStream()
                        if ($responseStream) {
                            # Ensure we can read from the beginning
                            $responseStream.Position = 0
                            $reader = New-Object System.IO.StreamReader($responseStream)
                            $responseBody = $reader.ReadToEnd()
                            $reader.Dispose()
                            $responseStream.Dispose()
                            if ($responseBody) {
                                Write-Host "  ⚠ Response body: $responseBody" -ForegroundColor Red
                                # Try to parse as JSON for better readability
                                try {
                                    $jsonBody = $responseBody | ConvertFrom-Json
                                    Write-Host "  ⚠ Parsed error response:" -ForegroundColor Red
                                    $jsonBody | Format-List | Out-String | Write-Host -ForegroundColor Red
                                } catch {
                                    # Not JSON, show raw
                                }
                            } else {
                                Write-Host "  ⚠ Response body is empty" -ForegroundColor Gray
                            }
                        }
                    }
                    catch {
                        Write-Host "  ⚠ Could not read response body: $($_.Exception.Message)" -ForegroundColor Gray
                        Write-Host "  ⚠ Exception type: $($_.Exception.GetType().FullName)" -ForegroundColor Gray
                    }
                }
                
                # For 409 Conflict, this might indicate the endpoint format is correct but body is wrong
                # For 500, might indicate body format issue
                if ($lastStatusCode -eq 409) {
                    Write-Host "  ⚠ 409 Conflict: Endpoint exists but request body may be invalid. Check roles format." -ForegroundColor Yellow
                }
                if ($lastStatusCode -eq 500) {
                    Write-Host "  ⚠ 500 Error: Server error. Request format may be incorrect." -ForegroundColor Yellow
                }
                
                # Continue to next endpoint
                continue
            }
        }
        
        # All attempts failed
        Write-Host "  ✗ Failed to set policy after all attempts" -ForegroundColor Red
        Write-Host "  Last error: $lastError" -ForegroundColor Red
        if ($lastStatusCode) {
            Write-Host "  Last Status Code: $lastStatusCode" -ForegroundColor Red
        }
        
        return @{ Success = $false; SkippedRoles = @() }
    }
    catch {
        Write-Host "  ✗ Unexpected error: $($_.Exception.Message)" -ForegroundColor Red
        if ($_.Exception.Response) {
            $statusCode = $_.Exception.Response.StatusCode.value__
            Write-Host "  Status Code: $statusCode" -ForegroundColor Red
        }
        Write-Host "  Stack trace: $($_.ScriptStackTrace)" -ForegroundColor Red
        return @{ Success = $false; SkippedRoles = @() }
    }
}

function Get-RoleObject {
            param([string]$RoleName)
            $roleMap = @{
                "Browser" = @{
                    "Name" = "Browser"
                    "Description" = "May view folders, reports and subscribe to reports."
                }
                "Content Manager" = @{
                    "Name" = "Content Manager"
                    "Description" = "May manage content in the Report Server.  This includes folders, reports and resources."
                }
                "My Reports" = @{
                    "Name" = "My Reports"
                    "Description" = "May publish reports and linked reports; manage folders, reports and resources in a users My Reports folder."
                }
                "Publisher" = @{
                    "Name" = "Publisher"
                    "Description" = "May publish reports and linked reports to the Report Server."
                }
                "Report Builder" = @{
                    "Name" = "Report Builder"
                    "Description" = "May view report definitions."
                }
            }
            return $roleMap[$RoleName]
        }

function Get-RoleObjects {
            param($roles)
            $roleObjects = @()
            
            # Handle null or empty
            if ($null -eq $roles) {
                return $roleObjects
            }
            
            # Normalize to array
            if (-not ($roles -is [array])) {
                $roles = @($roles)
            }
            
            foreach ($role in $roles) {
                if ($role -is [string]) {
                    # Convert string to hashtable object
                    $roleObj = Get-RoleObject -RoleName $role
                    if ($roleObj) {
                        $roleObjects += $roleObj
                    }
                } elseif ($role -is [PSCustomObject]) {
                    # Convert PSCustomObject to hashtable
                    if ($role.PSObject.Properties['Name']) {
                        $roleObjects += @{
                            Name = $role.Name
                            Description = if ($role.PSObject.Properties['Description']) { $role.Description } else { "" }
                        }
                    }
                } elseif ($role -is [hashtable]) {
                    # Already hashtable, but ensure it has required properties
                    if ($role.ContainsKey('Name')) {
                        $roleObjects += @{
                            Name = $role.Name
                            Description = if ($role.ContainsKey('Description')) { $role.Description } else { "" }
                        }
                    }
                }
            }
            return $roleObjects
        }

function Update-TreeViewFromReports {
    param(
        [array]$Reports,
        [System.Windows.Forms.TreeView]$TreeView,
        [string]$ServerName,
        [string]$ServerAddress = ""
    )
    
    $TreeView.Nodes.Clear()
    
    # Create root server node - show server address if available, otherwise name
    $serverDisplayText = if ([string]::IsNullOrWhiteSpace($ServerAddress)) { $ServerName } else { $ServerAddress }
    $serverRootNode = New-Object System.Windows.Forms.TreeNode($serverDisplayText)
    $serverRootNode.Tag = @{
        Type = "ServerRoot"
        Name = $ServerName
        Address = $ServerAddress
    }
    $serverRootNode.ImageIndex = 0
    $serverRootNode.SelectedImageIndex = 0
    $TreeView.Nodes.Add($serverRootNode) | Out-Null
    
    # Create a dictionary to store path nodes
    $pathNodes = @{}
    $rootNode = $serverRootNode.Nodes  # Use server root node's children instead of TreeView.Nodes
    
    foreach ($report in $Reports) {
        # Normalize the path - remove trailing slashes and normalize separators
        $normalizedPath = $report.Path.TrimEnd('/').Trim()
        if ([string]::IsNullOrWhiteSpace($normalizedPath) -or $normalizedPath -eq "/") {
            $normalizedPath = ""
        }
        
        # Get report name without extension for comparison
        $reportNameWithoutExt = [System.IO.Path]::GetFileNameWithoutExtension($report.Name)
        
        # Split path and filter out empty parts
        $rawPathParts = $normalizedPath -split '/' | Where-Object { $_ -ne "" -and $_ -ne $null }
        
        # Remove duplicates: 
        # 1. Consecutive duplicate folder names
        # 2. Last folder part that matches the report name (without extension)
        $pathParts = @()
        $previousPart = $null
        foreach ($part in $rawPathParts) {
            # Skip if it's a duplicate of the previous part
            if ($null -ne $previousPart -and $part -eq $previousPart) {
                continue
            }
            # Skip if the last path part matches the report name (without extension)
            # This handles cases where path is "/Art Work/ArtWork" and name is "ArtWork.pbix"
            if ($part -eq $reportNameWithoutExt -or $part -eq $report.Name) {
                continue
            }
            $pathParts += $part
            $previousPart = $part
        }
        
        # Build path hierarchy
        $currentNodes = $rootNode
        $currentPath = ""
        
        foreach ($part in $pathParts) {
            $currentPath = if ($currentPath) { "$currentPath/$part" } else { "/$part" }
            
            if (-not $pathNodes.ContainsKey($currentPath)) {
                $folderNode = New-Object System.Windows.Forms.TreeNode($part)
                $folderNode.Tag = @{
                    Type = "Folder"
                    Path = $currentPath
                }
                $folderNode.ImageIndex = 1  # Folder icon
                $folderNode.SelectedImageIndex = 1
                $currentNodes.Add($folderNode) | Out-Null
                $pathNodes[$currentPath] = $folderNode
            }
            $currentNodes = $pathNodes[$currentPath].Nodes
        }
        
        # Display report name without extension for cleaner tree view
        $reportDisplayName = $reportNameWithoutExt
        if ([string]::IsNullOrWhiteSpace($reportDisplayName)) {
            $reportDisplayName = $report.Name
        }
        
        # Add report node
        $reportNode = New-Object System.Windows.Forms.TreeNode($reportDisplayName)
        $reportNode.Tag = @{
            Type = "Report"
            Id = $report.Id
            Path = $report.Path
            FullPath = $report.FullPath
            Name = $report.Name
            ReportType = $report.Type
        }
        # Set icon based on report type: PBIX (2) or RDL (3)
        if ($report.Type -like "*PBIX*") {
            $reportNode.ImageIndex = 2  # PBIX icon
            $reportNode.SelectedImageIndex = 2
        } elseif ($report.Type -like "*RDL*" -or $report.Name -like "*.rdl") {
            $reportNode.ImageIndex = 3  # RDL icon
            $reportNode.SelectedImageIndex = 3
        } else {
            # Fallback to PBIX if type unknown
            $reportNode.ImageIndex = 2
            $reportNode.SelectedImageIndex = 2
        }
        $currentNodes.Add($reportNode) | Out-Null
    }
    
    # Expand root server node
    $serverRootNode.Expand()
    
    # Expand first level folders
    foreach ($node in $serverRootNode.Nodes) {
        $node.Expand()
    }
}

function Get-SelectedReportNodes {
    param(
        [System.Windows.Forms.TreeNodeCollection]$Nodes
    )
    
    $selectedReports = @()
    
    foreach ($node in $Nodes) {
        if ($node.Tag -and $node.Tag.Type -eq "Report" -and $node.Checked) {
            $selectedReports += $node
        }
        
        # Recursively check child nodes
        if ($node.Nodes.Count -gt 0) {
            $selectedReports += Get-SelectedReportNodes -Nodes $node.Nodes
        }
    }
    
    return $selectedReports
}

function Get-SelectedReportsAndFolders {
    param(
        [System.Windows.Forms.TreeNodeCollection]$Nodes
    )
    
    $selectedItems = @()
    
    foreach ($node in $Nodes) {
        # Include both Reports and Folders (but not ServerRoot)
        if ($node.Tag -and ($node.Tag.Type -eq "Report" -or $node.Tag.Type -eq "Folder") -and $node.Checked) {
            $selectedItems += $node
        }
        
        # Recursively check child nodes
        if ($node.Nodes.Count -gt 0) {
            $selectedItems += Get-SelectedReportsAndFolders -Nodes $node.Nodes
        }
    }
    
    return $selectedItems
}

function Set-AllReportNodesChecked {
    param(
        [System.Windows.Forms.TreeNodeCollection]$Nodes,
        [bool]$Checked
    )
    
    foreach ($node in $Nodes) {
        if ($node.Tag -and $node.Tag.Type -eq "Report") {
            $node.Checked = $Checked
        }
        
        # Recursively process child nodes
        if ($node.Nodes.Count -gt 0) {
            Set-AllReportNodesChecked -Nodes $node.Nodes -Checked $Checked
        }
    }
}

function Set-NodesByTypeChecked {
    param(
        [System.Windows.Forms.TreeNodeCollection]$Nodes,
        [string]$ItemType,  # "Folder", "PBIX", "RDL"
        [bool]$Checked
    )
    
    foreach ($node in $Nodes) {
        $shouldCheck = $false
        
        if ($node.Tag) {
            if ($ItemType -eq "Folder" -and $node.Tag.Type -eq "Folder") {
                $shouldCheck = $true
            } elseif ($ItemType -eq "PBIX" -and $node.Tag.Type -eq "Report" -and $node.Tag.ReportType -like "*PBIX*") {
                $shouldCheck = $true
            } elseif ($ItemType -eq "RDL" -and $node.Tag.Type -eq "Report" -and $node.Tag.ReportType -like "*RDL*") {
                $shouldCheck = $true
            }
            
            if ($shouldCheck) {
                $node.Checked = $Checked
            }
        }
        
        # Recursively process child nodes
        if ($node.Nodes.Count -gt 0) {
            Set-NodesByTypeChecked -Nodes $node.Nodes -ItemType $ItemType -Checked $Checked
        }
    }
}

function Set-AllNodesExpanded {
    param(
        [System.Windows.Forms.TreeNodeCollection]$Nodes,
        [bool]$Expanded
    )
    
    foreach ($node in $Nodes) {
        if ($Expanded) {
            $node.Expand()
        } else {
            $node.Collapse()
        }
        
        # Recursively process child nodes
        if ($node.Nodes.Count -gt 0) {
            Set-AllNodesExpanded -Nodes $node.Nodes -Expanded $Expanded
        }
    }
}

function Select-ParentFolders {
    param(
        [System.Windows.Forms.TreeNode]$Node,
        [ref]$SuppressEventsFlag
    )
    
    # Walk up the parent chain and check all parent folders
    $currentNode = $Node.Parent
    
    while ($null -ne $currentNode) {
        # Only check if it's a folder (not ServerRoot)
        if ($currentNode.Tag -and $currentNode.Tag.Type -eq "Folder") {
            if (-not $currentNode.Checked) {
                # Temporarily suppress events to avoid recursion
                if ($SuppressEventsFlag) {
                    $SuppressEventsFlag.Value = $true
                }
                $currentNode.Checked = $true
                if ($SuppressEventsFlag) {
                    $SuppressEventsFlag.Value = $false
                }
            }
        }
        # Move to next parent
        $currentNode = $currentNode.Parent
    }
}

function Close-AllNodes {
    param(
        [System.Windows.Forms.TreeNodeCollection]$Nodes
    )
    
    foreach ($node in $Nodes) {
        $node.Collapse()
        
        # Recursively process child nodes
        if ($node.Nodes.Count -gt 0) {
            Close-AllNodes -Nodes $node.Nodes
        }
    }
}

function Set-AllDescendantNodesChecked {
    param(
        [System.Windows.Forms.TreeNode]$Node,
        [bool]$Checked,
        [ref]$SuppressEventsFlag = $null,
        [System.Windows.Forms.TreeView]$TreeView = $null
    )
    
    # Set all child nodes (both folders and reports) to the same checked state
    foreach ($childNode in $Node.Nodes) {
        $childNode.Checked = $Checked
        
        # Recursively process child nodes if they have children
        if ($childNode.Nodes.Count -gt 0) {
            Set-AllDescendantNodesChecked -Node $childNode -Checked $Checked -SuppressEventsFlag $SuppressEventsFlag -TreeView $TreeView
        }
    }
}

function Set-AllDescendantNodesCheckedBulk {
    param(
        [System.Windows.Forms.TreeNode]$Node,
        [bool]$Checked,
        [System.Windows.Forms.TreeView]$TreeView,
        [ref]$SuppressEventsFlag
    )
    
    # Suspend layout updates for better performance
    $TreeView.BeginUpdate()
    
    try {
        # Set the suppress flag to prevent recursive event handling
        if ($SuppressEventsFlag) {
            $SuppressEventsFlag.Value = $true
        }
        
        # Update all descendant nodes
        Set-AllDescendantNodesChecked -Node $Node -Checked $Checked -SuppressEventsFlag $SuppressEventsFlag -TreeView $TreeView
    }
    finally {
        # Clear the suppress flag and resume layout
        if ($SuppressEventsFlag) {
            $SuppressEventsFlag.Value = $false
        }
        $TreeView.EndUpdate()
    }
}

function Search-ReportNodes {
    param(
        [System.Windows.Forms.TreeNodeCollection]$Nodes,
        [string]$SearchText,
        [ref]$MatchCount
    )
    
    # Recursively search through nodes and show/hide based on match
    # Returns true if this node or any child matches (to keep parent visible)
    $hasMatch = $false
    
    foreach ($node in $Nodes) {
        $nodeMatch = $false
        $childMatch = $false
        
        # Check if current node matches search (for reports and folders)
        if ($node.Tag) {
            $nodeText = $node.Text.ToLower()
            $searchLower = $SearchText.ToLower()
            
            if ($node.Tag.Type -eq "Report") {
                # Search in report name and path
                $reportName = if ($node.Tag.Name) { $node.Tag.Name.ToLower() } else { "" }
                $reportPath = if ($node.Tag.FullPath) { $node.Tag.FullPath.ToLower() } else { "" }
                
                if ($nodeText.Contains($searchLower) -or $reportName.Contains($searchLower) -or $reportPath.Contains($searchLower)) {
                    $nodeMatch = $true
                    $MatchCount.Value++
                }
            } elseif ($node.Tag.Type -eq "Folder") {
                # Search in folder name
                if ($nodeText.Contains($searchLower)) {
                    $nodeMatch = $true
                }
            } elseif ($node.Tag.Type -eq "ServerRoot") {
                # Always show server root
                $nodeMatch = $true
            }
        }
        
        # Recursively check children
        if ($node.Nodes.Count -gt 0) {
            $childMatch = Search-ReportNodes -Nodes $node.Nodes -SearchText $SearchText -MatchCount $MatchCount
        }
        
        # Show node if it matches or any child matches
        if ($nodeMatch -or $childMatch) {
            # Highlight matching report nodes
            if ($nodeMatch -and $node.Tag -and $node.Tag.Type -eq "Report") {
                $node.BackColor = [System.Drawing.Color]::Yellow
                $node.ForeColor = [System.Drawing.Color]::Black
            } else {
                $node.BackColor = [System.Drawing.Color]::White
                $node.ForeColor = [System.Drawing.Color]::Black
            }
            
            # Expand node to show matching children
            if ($childMatch) {
                $node.Expand()
            }
            
            $hasMatch = $true
        } else {
            # Reset colors for non-matching nodes
            $node.BackColor = [System.Drawing.Color]::White
            $node.ForeColor = [System.Drawing.Color]::Black
        }
    }
    
    return $hasMatch
}

function Clear-SearchHighlight {
    param(
        [System.Windows.Forms.TreeNodeCollection]$Nodes
    )
    
    foreach ($node in $Nodes) {
        $node.BackColor = [System.Drawing.Color]::White
        $node.ForeColor = [System.Drawing.Color]::Black
        
        if ($node.Nodes.Count -gt 0) {
            Clear-SearchHighlight -Nodes $node.Nodes
        }
    }
}

function Show-ReportPermissionsGUI {
    param(
        [string]$ConfigPath
    )
    
    if (-not (Test-Path $ConfigPath)) {
        [System.Windows.Forms.MessageBox]::Show("Configuration file not found: $ConfigPath", "Error", 'OK', 'Error') | Out-Null
        return
    }
    
    # Load config
    $config = Import-Clixml -Path $ConfigPath
    $servers = $config.Servers | Where-Object { $_ -and $_.Name -and ( $_.ReportServerUrl -or $_.ReportServerUri ) }
    
    if ($servers.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("No servers configured.", "No Servers", 'OK', 'Information') | Out-Null
        return
    }
    
    # Create main form
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Power BI Report Server - User Access Permissions Manager"
    $form.Size = New-Object System.Drawing.Size(1200, 800)
    $form.StartPosition = 'CenterScreen'
    $form.MinimumSize = New-Object System.Drawing.Size(900, 600)
    $form.BackColor = [System.Drawing.Color]::White
    
    # Title
    $title = New-Object System.Windows.Forms.Label
    $title.Text = "Report Permissions Manager"
    $title.Font = New-Object System.Drawing.Font('Segoe UI', 16, [System.Drawing.FontStyle]::Bold)
    $title.ForeColor = [System.Drawing.Color]::MidnightBlue
    $title.Location = New-Object System.Drawing.Point(20, 15)
    $title.Size = New-Object System.Drawing.Size(1160, 30)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $form.Controls.Add($title)
    
    # Server selection
    $lblServer = New-Object System.Windows.Forms.Label
    $lblServer.Text = "Select Report Server:"
    $lblServer.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $lblServer.Location = New-Object System.Drawing.Point(20, 50)
    $lblServer.Size = New-Object System.Drawing.Size(200, 20)
    $form.Controls.Add($lblServer)
    
    $cmbServer = New-Object System.Windows.Forms.ComboBox
    $cmbServer.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbServer.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $cmbServer.Location = New-Object System.Drawing.Point(20, 73)
    $cmbServer.Size = New-Object System.Drawing.Size(500, 25)
    foreach ($server in $servers) {
        $displayText = "$($server.Name) - $(if ($server.ReportServerUrl) { $server.ReportServerUrl } else { $server.ReportServerUri })"
        $cmbServer.Items.Add($displayText) | Out-Null
    }
    if ($cmbServer.Items.Count -gt 0) {
        $cmbServer.SelectedIndex = 0
    }
    $form.Controls.Add($cmbServer)
    
    # Load Reports button
    $btnLoadReports = New-Object System.Windows.Forms.Button
    $btnLoadReports.Text = "Load Reports"
    $btnLoadReports.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnLoadReports.Location = New-Object System.Drawing.Point(530, 71)
    $btnLoadReports.Size = New-Object System.Drawing.Size(120, 30)
    $btnLoadReports.BackColor = [System.Drawing.Color]::DodgerBlue
    $btnLoadReports.ForeColor = [System.Drawing.Color]::White
    $btnLoadReports.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $form.Controls.Add($btnLoadReports)
    
    # Status label
    $lblStatus = New-Object System.Windows.Forms.Label
    $lblStatus.Text = "Select a server and click 'Load Reports' to begin"
    $lblStatus.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblStatus.ForeColor = [System.Drawing.Color]::DarkSlateGray
    $lblStatus.Location = New-Object System.Drawing.Point(20, 106)
    $lblStatus.Size = New-Object System.Drawing.Size(1150, 20)
    $form.Controls.Add($lblStatus)
    
    # Reports tree view section
    $lblReports = New-Object System.Windows.Forms.Label
    $lblReports.Text = "Reports & Folders (check items to set permissions):"
    $lblReports.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $lblReports.Location = New-Object System.Drawing.Point(20, 133)
    $lblReports.Size = New-Object System.Drawing.Size(550, 20)
    $form.Controls.Add($lblReports)
    
    # Top controls row - Search and buttons aligned
    $topRowY = 158
    
    # Search box
    $lblSearch = New-Object System.Windows.Forms.Label
    $lblSearch.Text = "Search:"
    $lblSearch.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $lblSearch.Location = New-Object System.Drawing.Point(20, ($topRowY + 3))
    $lblSearch.Size = New-Object System.Drawing.Size(50, 20)
    $form.Controls.Add($lblSearch)
    
    $tbSearch = New-Object System.Windows.Forms.TextBox
    $tbSearch.Location = New-Object System.Drawing.Point(70, $topRowY)
    $tbSearch.Size = New-Object System.Drawing.Size(150, 25)
    $tbSearch.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $tbSearch.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $form.Controls.Add($tbSearch)
    
    $btnClearSearch = New-Object System.Windows.Forms.Button
    $btnClearSearch.Text = "✕"
    $btnClearSearch.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnClearSearch.Location = New-Object System.Drawing.Point(225, $topRowY)
    $btnClearSearch.Size = New-Object System.Drawing.Size(30, 25)
    $btnClearSearch.BackColor = [System.Drawing.Color]::LightGray
    $btnClearSearch.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnClearSearch.Enabled = $false
    $form.Controls.Add($btnClearSearch)
    
    $lblSearchStatus = New-Object System.Windows.Forms.Label
    $lblSearchStatus.Text = ""
    $lblSearchStatus.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblSearchStatus.ForeColor = [System.Drawing.Color]::DarkBlue
    $lblSearchStatus.Location = New-Object System.Drawing.Point(260, ($topRowY + 3))
    $lblSearchStatus.Size = New-Object System.Drawing.Size(100, 20)
    $form.Controls.Add($lblSearchStatus)
    
    # Expand All / Collapse All button
    $btnExpandAll = New-Object System.Windows.Forms.Button
    $btnExpandAll.Text = "Expand All"
    $btnExpandAll.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $btnExpandAll.Location = New-Object System.Drawing.Point(370, $topRowY)
    $btnExpandAll.Size = New-Object System.Drawing.Size(85, 25)
    $btnExpandAll.BackColor = [System.Drawing.Color]::LightGreen
    $btnExpandAll.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnExpandAll.Enabled = $false
    $form.Controls.Add($btnExpandAll)
    
    # Select All Filtered button - Select all visible search results
    $btnSelectHighlighted = New-Object System.Windows.Forms.Button
    $btnSelectHighlighted.Text = "Select All Filtered"
    $btnSelectHighlighted.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $btnSelectHighlighted.Location = New-Object System.Drawing.Point(460, $topRowY)
    $btnSelectHighlighted.Size = New-Object System.Drawing.Size(110, 25)
    $btnSelectHighlighted.BackColor = [System.Drawing.Color]::Gold
    $btnSelectHighlighted.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnSelectHighlighted.Enabled = $false
    $form.Controls.Add($btnSelectHighlighted)
    
    # Quick select section - Title on one line, checkboxes on line below
    $quickTitleY = 188
    $quickCheckboxY = 208
    
    $lblQuickSelect = New-Object System.Windows.Forms.Label
    $lblQuickSelect.Text = "Quick Select:"
    $lblQuickSelect.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblQuickSelect.Location = New-Object System.Drawing.Point(20, $quickTitleY)
    $lblQuickSelect.Size = New-Object System.Drawing.Size(85, 20)
    $form.Controls.Add($lblQuickSelect)
    
    # Create ImageList for type selection checkboxes (using same icons as tree view)
    $imgListTypeIcons = New-Object System.Windows.Forms.ImageList
    $imgListTypeIcons.ImageSize = New-Object System.Drawing.Size(16, 16)
    $imgListTypeIcons.ColorDepth = [System.Windows.Forms.ColorDepth]::Depth32Bit
    
    # Add Folder icon (same as tree view Index 1)
    try {
        Add-Type -TypeDefinition @"
        using System;
        using System.Runtime.InteropServices;
        using System.Drawing;
        public class Shell32Quick {
            [DllImport("shell32.dll", CharSet = CharSet.Auto)]
            public static extern IntPtr SHGetFileInfo(string pszPath, uint dwFileAttributes, ref SHFILEINFO psfi, uint cbSizeFileInfo, uint uFlags);
            
            public const uint SHGFI_ICON = 0x100;
            public const uint SHGFI_SMALLICON = 0x1;
            public const uint FILE_ATTRIBUTE_DIRECTORY = 0x10;
            
            [StructLayout(LayoutKind.Sequential)]
            public struct SHFILEINFO {
                public IntPtr hIcon;
                public IntPtr iIcon;
                public uint dwAttributes;
                [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
                public string szDisplayName;
                [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 80)]
                public string szTypeName;
            }
        }
"@ -ErrorAction SilentlyContinue
        
        $fileInfoQuick = New-Object Shell32Quick+SHFILEINFO
        $resultQuick = [Shell32Quick]::SHGetFileInfo("", [Shell32Quick]::FILE_ATTRIBUTE_DIRECTORY, [ref]$fileInfoQuick, [System.Runtime.InteropServices.Marshal]::SizeOf($fileInfoQuick), [Shell32Quick]::SHGFI_ICON -bor [Shell32Quick]::SHGFI_SMALLICON)
        if ($resultQuick -ne 0 -and $fileInfoQuick.hIcon -ne [IntPtr]::Zero) {
            $folderIconQuick = [System.Drawing.Icon]::FromHandle($fileInfoQuick.hIcon)
            $imgListTypeIcons.Images.Add("Folder", $folderIconQuick.ToBitmap())
            $folderIconQuick.Dispose()
        } else {
            $imgListTypeIcons.Images.Add("Folder", [System.Drawing.SystemIcons]::Application.ToBitmap())
        }
    } catch {
        $imgListTypeIcons.Images.Add("Folder", [System.Drawing.SystemIcons]::Application.ToBitmap())
    }
    
    # Add PBIX icon (same as tree view Index 2 - blue tinted)
    $pbixBitmapQuick = New-Object System.Drawing.Bitmap(16, 16)
    $pbixGraphicsQuick = [System.Drawing.Graphics]::FromImage($pbixBitmapQuick)
    $pbixGraphicsQuick.Clear([System.Drawing.Color]::Transparent)
    $pbixGraphicsQuick.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $pbixGraphicsQuick.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
    $appIconQuick = [System.Drawing.SystemIcons]::Application
    $pbixGraphicsQuick.DrawIcon($appIconQuick, 0, 0)
    $blueBrushQuick = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(60, 100, 200, 255))
    $pbixGraphicsQuick.FillRectangle($blueBrushQuick, 0, 0, 16, 16)
    $blueBrushQuick.Dispose()
    $pbixGraphicsQuick.Dispose()
    $imgListTypeIcons.Images.Add("PBIX", $pbixBitmapQuick)
    
    # Add RDL icon (same as tree view Index 3 - orange tinted)
    $rdlBitmapQuick = New-Object System.Drawing.Bitmap(16, 16)
    $rdlGraphicsQuick = [System.Drawing.Graphics]::FromImage($rdlBitmapQuick)
    $rdlGraphicsQuick.Clear([System.Drawing.Color]::Transparent)
    $rdlGraphicsQuick.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $rdlGraphicsQuick.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
    $rdlAppIconQuick = [System.Drawing.SystemIcons]::Application
    $rdlGraphicsQuick.DrawIcon($rdlAppIconQuick, 0, 0)
    $orangeBrushQuick = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(60, 255, 150, 100))
    $rdlGraphicsQuick.FillRectangle($orangeBrushQuick, 0, 0, 16, 16)
    $orangeBrushQuick.Dispose()
    $rdlGraphicsQuick.Dispose()
    $imgListTypeIcons.Images.Add("RDL", $rdlBitmapQuick)
    
    # ALL checkbox (select all items)
    $chkSelectAll = New-Object System.Windows.Forms.CheckBox
    $chkSelectAll.Text = "ALL"
    $chkSelectAll.Font = New-Object System.Drawing.Font('Segoe UI', 8, [System.Drawing.FontStyle]::Bold)
    $chkSelectAll.Location = New-Object System.Drawing.Point(20, $quickCheckboxY)
    $chkSelectAll.Size = New-Object System.Drawing.Size(55, 25)
    $chkSelectAll.ForeColor = [System.Drawing.Color]::Black
    $chkSelectAll.Enabled = $false
    $form.Controls.Add($chkSelectAll)
    
    # Folder checkbox with icon
    $chkSelectFolders = New-Object System.Windows.Forms.CheckBox
    $chkSelectFolders.Text = " Folders"
    $chkSelectFolders.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $chkSelectFolders.Location = New-Object System.Drawing.Point(80, $quickCheckboxY)
    $chkSelectFolders.Size = New-Object System.Drawing.Size(85, 25)
    $chkSelectFolders.ForeColor = [System.Drawing.Color]::DarkSlateGray
    $chkSelectFolders.Enabled = $false
    $chkSelectFolders.ImageList = $imgListTypeIcons
    $chkSelectFolders.ImageKey = "Folder"
    $chkSelectFolders.ImageAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $chkSelectFolders.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $chkSelectFolders.TextImageRelation = [System.Windows.Forms.TextImageRelation]::ImageBeforeText
    $form.Controls.Add($chkSelectFolders)
    
    # PBIX checkbox with icon
    $chkSelectPBIX = New-Object System.Windows.Forms.CheckBox
    $chkSelectPBIX.Text = " PBIX"
    $chkSelectPBIX.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $chkSelectPBIX.Location = New-Object System.Drawing.Point(170, $quickCheckboxY)
    $chkSelectPBIX.Size = New-Object System.Drawing.Size(75, 25)
    $chkSelectPBIX.ForeColor = [System.Drawing.Color]::DarkBlue
    $chkSelectPBIX.Enabled = $false
    $chkSelectPBIX.ImageList = $imgListTypeIcons
    $chkSelectPBIX.ImageKey = "PBIX"
    $chkSelectPBIX.ImageAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $chkSelectPBIX.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $chkSelectPBIX.TextImageRelation = [System.Windows.Forms.TextImageRelation]::ImageBeforeText
    $form.Controls.Add($chkSelectPBIX)
    
    # RDL checkbox with icon
    $chkSelectRDL = New-Object System.Windows.Forms.CheckBox
    $chkSelectRDL.Text = " RDL"
    $chkSelectRDL.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $chkSelectRDL.Location = New-Object System.Drawing.Point(250, $quickCheckboxY)
    $chkSelectRDL.Size = New-Object System.Drawing.Size(70, 25)
    $chkSelectRDL.ForeColor = [System.Drawing.Color]::DarkOrange
    $chkSelectRDL.Enabled = $false
    $chkSelectRDL.ImageList = $imgListTypeIcons
    $chkSelectRDL.ImageKey = "RDL"
    $chkSelectRDL.ImageAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $chkSelectRDL.TextImageRelation = [System.Windows.Forms.TextImageRelation]::ImageBeforeText
    $form.Controls.Add($chkSelectRDL)
    
    # Auto-select parent folders option
    $chkAutoSelectParents = New-Object System.Windows.Forms.CheckBox
    $chkAutoSelectParents.Text = "Auto-select parent folders"
    $chkAutoSelectParents.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $chkAutoSelectParents.Location = New-Object System.Drawing.Point(325, $quickCheckboxY)
    $chkAutoSelectParents.Size = New-Object System.Drawing.Size(165, 25)
    $chkAutoSelectParents.ForeColor = [System.Drawing.Color]::DarkGreen
    $chkAutoSelectParents.Checked = $false
    $chkAutoSelectParents.Enabled = $false
    $form.Controls.Add($chkAutoSelectParents)
    
    # Tree view
    $tvReports = New-Object System.Windows.Forms.TreeView
    $tvReports.Location = New-Object System.Drawing.Point(20, 238)
    $tvReports.Size = New-Object System.Drawing.Size(550, 442)
    $tvReports.CheckBoxes = $true
    $tvReports.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $tvReports.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($tvReports)
    
    # Rename button (below tree view, aligned with Close button)
    $btnRename = New-Object System.Windows.Forms.Button
    $btnRename.Text = "Rename Selected Item (F2)"
    $btnRename.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnRename.Location = New-Object System.Drawing.Point(20, 700)
    $btnRename.Size = New-Object System.Drawing.Size(210, 35)
    $btnRename.BackColor = [System.Drawing.Color]::LightSkyBlue
    $btnRename.ForeColor = [System.Drawing.Color]::Black
    $btnRename.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnRename.Enabled = $false
    $btnRename.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left
    $form.Controls.Add($btnRename)
    
    # Add F2 key support for renaming in tree view
    $tvReports.Add_KeyDown({
        param($source, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::F2) {
            # Trigger rename button if it's enabled
            if ($btnRename.Enabled) {
                $btnRename.PerformClick()
            }
            $e.SuppressKeyPress = $true
        }
    })
    
    # Image list for tree view with proper icons
    $imageList = New-Object System.Windows.Forms.ImageList
    $imageList.ImageSize = New-Object System.Drawing.Size(16, 16)
    
    # Helper function to create icon bitmap from SystemIcon
    function Add-SystemIcon {
        param([System.Drawing.Icon]$icon)
        if ($null -eq $icon) {
            # Fallback to Application icon if icon is null
            $icon = [System.Drawing.SystemIcons]::Application
        }
        $bitmap = New-Object System.Drawing.Bitmap(16, 16)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.Clear([System.Drawing.Color]::Transparent)
        if ($null -ne $icon) {
            $graphics.DrawIcon($icon, 0, 0)
        }
        $graphics.Dispose()
        return $bitmap
    }
    
    # Index 0: Server Root (Computer/Network icon)
    try {
        $serverIcon = [System.Drawing.SystemIcons]::Computer
        if ($null -eq $serverIcon) {
            $serverIcon = [System.Drawing.SystemIcons]::Application
        }
    } catch {
        $serverIcon = [System.Drawing.SystemIcons]::Application
    }
    $imageList.Images.Add((Add-SystemIcon -icon $serverIcon))
    
    # Index 1: Folder (Folder icon) - try WinLogo first, fallback to Application
    $folderIconSystem = [System.Drawing.SystemIcons]::Application
    try {
        # Try to use a folder-like icon - Application is most similar
        $folderIconSystem = [System.Drawing.SystemIcons]::Application
    } catch {
        $folderIconSystem = [System.Drawing.SystemIcons]::Application
    }
    $imageList.Images.Add((Add-SystemIcon -icon $folderIconSystem))
    
    # Try to get actual folder icon from shell32.dll, fallback to WinLogo
    try {
        Add-Type -TypeDefinition @"
        using System;
        using System.Runtime.InteropServices;
        using System.Drawing;
        public class Shell32 {
            [DllImport("shell32.dll", CharSet = CharSet.Auto)]
            public static extern IntPtr SHGetFileInfo(string pszPath, uint dwFileAttributes, ref SHFILEINFO psfi, uint cbSizeFileInfo, uint uFlags);
            
            public const uint SHGFI_ICON = 0x100;
            public const uint SHGFI_LARGEICON = 0x0;
            public const uint SHGFI_SMALLICON = 0x1;
            public const uint FILE_ATTRIBUTE_DIRECTORY = 0x10;
            
            [StructLayout(LayoutKind.Sequential)]
            public struct SHFILEINFO {
                public IntPtr hIcon;
                public IntPtr iIcon;
                public uint dwAttributes;
                [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
                public string szDisplayName;
                [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 80)]
                public string szTypeName;
            }
        }
"@ -ErrorAction SilentlyContinue
        
        $fileInfo = New-Object Shell32+SHFILEINFO
        $result = [Shell32]::SHGetFileInfo("", [Shell32]::FILE_ATTRIBUTE_DIRECTORY, [ref]$fileInfo, [System.Runtime.InteropServices.Marshal]::SizeOf($fileInfo), [Shell32]::SHGFI_ICON -bor [Shell32]::SHGFI_SMALLICON)
        if ($result -ne 0 -and $fileInfo.hIcon -ne [IntPtr]::Zero -and $fileInfo.hIcon.ToInt64() -ne 0) {
            try {
                $folderIcon = [System.Drawing.Icon]::FromHandle($fileInfo.hIcon)
                if ($null -ne $folderIcon) {
                    $imageList.Images[1] = (Add-SystemIcon -icon $folderIcon)
                    $folderIcon.Dispose()
                }
            } catch {
                # If icon creation fails, keep the fallback
            }
        }
    } catch {
        # Fallback already set - continue with Application icon
    }
    
    # Index 2: PBIX file (Custom PNG icon if available, otherwise fallback to Application icon)
    $pbixBitmap = $null
    $pbixIconLoaded = $false
    
    # Try to load custom PBIX icon from script directory
    try {
        $scriptDir = if ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { $PSScriptRoot }
        if ([string]::IsNullOrWhiteSpace($scriptDir)) {
            $scriptDir = Get-Location
        }
        
        # Try common icon file names
        $iconPaths = @(
            Join-Path $scriptDir "pbix_icon.png",
            Join-Path $scriptDir "PBIX_Icon.png",
            Join-Path $scriptDir "pbix.png",
            Join-Path $scriptDir "icon_pbix.png"
        )
        
        foreach ($iconPath in $iconPaths) {
            if (Test-Path $iconPath) {
                try {
                    # Load the PNG file
                    $originalImage = [System.Drawing.Image]::FromFile($iconPath)
                    
                    # Create 16x16 bitmap for the ImageList
                    $pbixBitmap = New-Object System.Drawing.Bitmap(16, 16)
                    $pbixGraphics = [System.Drawing.Graphics]::FromImage($pbixBitmap)
                    $pbixGraphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                    $pbixGraphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                    $pbixGraphics.DrawImage($originalImage, 0, 0, 16, 16)
                    $pbixGraphics.Dispose()
                    $originalImage.Dispose()
                    $pbixIconLoaded = $true
                    break
                } catch {
                    # If loading fails, try next path
                    continue
                }
            }
        }
    } catch {
        # Continue to fallback
    }
    
    # Fallback to Application icon with blue tint if custom icon not loaded
    if (-not $pbixIconLoaded -or $null -eq $pbixBitmap) {
        $pbixBitmap = New-Object System.Drawing.Bitmap(16, 16)
        $pbixGraphics = [System.Drawing.Graphics]::FromImage($pbixBitmap)
        $pbixGraphics.Clear([System.Drawing.Color]::Transparent)
        $appIcon = Add-SystemIcon -icon ([System.Drawing.SystemIcons]::Application)
        $pbixGraphics.DrawImage($appIcon, 0, 0)
        # Add slight blue tint for PBIX
        $blueBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(60, 100, 200, 255))
        $pbixGraphics.FillRectangle($blueBrush, 0, 0, 16, 16)
        $blueBrush.Dispose()
        $pbixGraphics.Dispose()
        $appIcon.Dispose()
    }
    
    $imageList.Images.Add($pbixBitmap)
    
    # Index 3: RDL file (Application icon with orange/red tint to differentiate from PBIX)
    $rdlBitmap = New-Object System.Drawing.Bitmap(16, 16)
    $rdlGraphics = [System.Drawing.Graphics]::FromImage($rdlBitmap)
    $rdlGraphics.Clear([System.Drawing.Color]::Transparent)
    $rdlAppIcon = Add-SystemIcon -icon ([System.Drawing.SystemIcons]::Application)
    $rdlGraphics.DrawImage($rdlAppIcon, 0, 0)
    # Add slight orange/red tint for RDL to differentiate from PBIX
    $orangeBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(60, 255, 150, 100))
    $rdlGraphics.FillRectangle($orangeBrush, 0, 0, 16, 16)
    $orangeBrush.Dispose()
    $rdlGraphics.Dispose()
    $rdlAppIcon.Dispose()
    $imageList.Images.Add($rdlBitmap)
    
    $tvReports.ImageList = $imageList
    
    # User and permissions panel
    $panelPermissions = New-Object System.Windows.Forms.Panel
    $panelPermissions.Location = New-Object System.Drawing.Point(590, 133)
    $panelPermissions.Size = New-Object System.Drawing.Size(580, 547)
    $panelPermissions.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $panelPermissions.BackColor = [System.Drawing.Color]::WhiteSmoke
    $panelPermissions.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($panelPermissions)
    
    $lblUserSection = New-Object System.Windows.Forms.Label
    $lblUserSection.Text = "Set User Access"
    $lblUserSection.Font = New-Object System.Drawing.Font('Segoe UI', 12, [System.Drawing.FontStyle]::Bold)
    $lblUserSection.ForeColor = [System.Drawing.Color]::MidnightBlue
    $lblUserSection.Location = New-Object System.Drawing.Point(15, 15)
    $lblUserSection.Size = New-Object System.Drawing.Size(550, 25)
    $panelPermissions.Controls.Add($lblUserSection)
    
    # Username
    $lblUserName = New-Object System.Windows.Forms.Label
    $lblUserName.Text = "User Name or Group:"
    $lblUserName.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblUserName.Location = New-Object System.Drawing.Point(15, 55)
    $lblUserName.Size = New-Object System.Drawing.Size(200, 20)
    $panelPermissions.Controls.Add($lblUserName)
    
    # Load Users from Report button
    $btnLoadUsers = New-Object System.Windows.Forms.Button
    $btnLoadUsers.Text = "Load from Report"
    $btnLoadUsers.Font = New-Object System.Drawing.Font('Segoe UI', 8, [System.Drawing.FontStyle]::Regular)
    $btnLoadUsers.Location = New-Object System.Drawing.Point(15, 78)
    $btnLoadUsers.Size = New-Object System.Drawing.Size(110, 25)
    $btnLoadUsers.BackColor = [System.Drawing.Color]::LightSteelBlue
    $btnLoadUsers.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnLoadUsers.Enabled = $false
    $panelPermissions.Controls.Add($btnLoadUsers)
    
    # Load Users from Active Directory button
    $btnLoadADUsers = New-Object System.Windows.Forms.Button
    $btnLoadADUsers.Text = "Load from AD"
    $btnLoadADUsers.Font = New-Object System.Drawing.Font('Segoe UI', 8, [System.Drawing.FontStyle]::Regular)
    $btnLoadADUsers.Location = New-Object System.Drawing.Point(130, 78)
    $btnLoadADUsers.Size = New-Object System.Drawing.Size(90, 25)
    $btnLoadADUsers.BackColor = [System.Drawing.Color]::LightGreen
    $btnLoadADUsers.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnLoadADUsers.Enabled = $true
    $panelPermissions.Controls.Add($btnLoadADUsers)
    
    # AD Search filter textbox
    $tbADSearch = New-Object System.Windows.Forms.TextBox
    $tbADSearch.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $tbADSearch.Location = New-Object System.Drawing.Point(225, 78)
    $tbADSearch.Size = New-Object System.Drawing.Size(100, 25)
    $tbADSearch.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $tbADSearch.Text = "*"
    $panelPermissions.Controls.Add($tbADSearch)
    
    # Add Enter key support for AD search textbox
    $tbADSearch.Add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
            $btnLoadADUsers.PerformClick()
            $e.SuppressKeyPress = $true
        }
    })
    
    # AD Search hint label
    $lblADSearchHint = New-Object System.Windows.Forms.Label
    $lblADSearchHint.Text = "(filter)"
    $lblADSearchHint.Font = New-Object System.Drawing.Font('Segoe UI', 7, [System.Drawing.FontStyle]::Italic)
    $lblADSearchHint.ForeColor = [System.Drawing.Color]::Gray
    $lblADSearchHint.Location = New-Object System.Drawing.Point(330, 81)
    $lblADSearchHint.Size = New-Object System.Drawing.Size(40, 20)
    $panelPermissions.Controls.Add($lblADSearchHint)
    
    # User selection dropdown with live search
    $cmbUsers = New-Object System.Windows.Forms.ComboBox
    $cmbUsers.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDown
    $cmbUsers.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $cmbUsers.Location = New-Object System.Drawing.Point(375, 78)
    $cmbUsers.Size = New-Object System.Drawing.Size(180, 25)
    $cmbUsers.AutoCompleteMode = [System.Windows.Forms.AutoCompleteMode]::None
    $cmbUsers.AutoCompleteSource = [System.Windows.Forms.AutoCompleteSource]::None
    $cmbUsers.Enabled = $false
    $panelPermissions.Controls.Add($cmbUsers)
    
    # Store all loaded users for filtering
    $script:allLoadedUsers = @()
    $script:allLoadedUsersMapping = @{}
    
    # Live search/filter for combo box
    $script:suppressComboFilter = $false
    
    # Clear placeholder text when user clicks or starts typing
    $cmbUsers.Add_GotFocus({
        if ($cmbUsers.Text -eq "🔍 Type to search...") {
            $script:suppressComboFilter = $true
            $cmbUsers.Text = ""
            $script:suppressComboFilter = $false
        }
    })
    
    # Restore placeholder if user leaves without selecting
    $cmbUsers.Add_LostFocus({
        if ([string]::IsNullOrWhiteSpace($cmbUsers.Text) -and $script:allLoadedUsers.Count -gt 0) {
            $script:suppressComboFilter = $true
            $cmbUsers.SelectedIndex = -1
            try {
                $cmbUsers.Text = "🔍 Type to search..."
            } catch {
                # Ignore errors setting placeholder text
            }
            $script:suppressComboFilter = $false
        }
    })
    
    # When dropdown opens, clear placeholder and prepare for search
    $cmbUsers.Add_DropDown({
        if ($cmbUsers.Text -eq "🔍 Type to search...") {
            $script:suppressComboFilter = $true
            $cmbUsers.Text = ""
            $script:suppressComboFilter = $false
            # Reset to show all users
            $cmbUsers.BeginUpdate()
            $cmbUsers.Items.Clear()
            foreach ($user in $script:allLoadedUsers) {
                $cmbUsers.Items.Add($user) | Out-Null
            }
            $cmbUsers.EndUpdate()
        }
    })
    
    $cmbUsers.Add_TextChanged({
        # Skip if we're programmatically updating the combo box
        if ($script:suppressComboFilter) {
            return
        }
        
        # Skip if no users are loaded
        if ($script:allLoadedUsers.Count -eq 0) {
            return
        }
        
        # Skip placeholder text
        if ($cmbUsers.Text -eq "🔍 Type to search...") {
            return
        }
        
        $searchText = $cmbUsers.Text.ToLower()
        
        # If search is empty, show all users
        if ([string]::IsNullOrWhiteSpace($searchText)) {
            $script:suppressComboFilter = $true
            $cmbUsers.BeginUpdate()
            $cmbUsers.Items.Clear()
            foreach ($user in $script:allLoadedUsers) {
                $cmbUsers.Items.Add($user) | Out-Null
            }
            $cmbUsers.EndUpdate()
            $script:suppressComboFilter = $false
            return
        }
        
        # Filter users based on search text
        $filteredUsers = $script:allLoadedUsers | Where-Object { $_.ToLower().Contains($searchText) }
        
        # Only update the list if it's different from current
        $currentItemsHash = ($cmbUsers.Items | ForEach-Object { $_.ToString() }) -join "|"
        $filteredItemsHash = ($filteredUsers) -join "|"
        
        if ($currentItemsHash -ne $filteredItemsHash) {
            # Store current text and cursor position BEFORE updating
            $currentText = $cmbUsers.Text
            $currentSelectionStart = $cmbUsers.SelectionStart
            $currentSelectionLength = $cmbUsers.SelectionLength
            
            # Update combo box with filtered results
            $script:suppressComboFilter = $true
            $cmbUsers.BeginUpdate()
            
            $cmbUsers.Items.Clear()
            foreach ($user in $filteredUsers) {
                $cmbUsers.Items.Add($user) | Out-Null
            }
            
            $cmbUsers.EndUpdate()
            
            # Restore text and cursor position EXACTLY as it was
            $cmbUsers.Text = $currentText
            $cmbUsers.SelectionStart = $currentSelectionStart
            $cmbUsers.SelectionLength = $currentSelectionLength
            
            $script:suppressComboFilter = $false
            
            # Auto-open dropdown if there are filtered results and user is typing
            if ($filteredUsers.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($searchText)) {
                if (-not $cmbUsers.DroppedDown) {
                    $cmbUsers.DroppedDown = $true
                }
            }
        }
    })
    
    # Username textbox (can type manually or gets filled from dropdown)
    $tbUserName = New-Object System.Windows.Forms.TextBox
    $tbUserName.Location = New-Object System.Drawing.Point(15, 110)
    $tbUserName.Size = New-Object System.Drawing.Size(540, 25)
    $tbUserName.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $tbUserName.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    # PlaceholderText is only available in .NET Framework 4.7.1+
    # Use a label with hint text instead for compatibility (add hint before textbox so it appears behind)
    $lblUserNameHint = New-Object System.Windows.Forms.Label
    $lblUserNameHint.Text = "Or type username(s) manually (comma-separated for multiple)"
    $lblUserNameHint.Location = New-Object System.Drawing.Point(18, 113)
    $lblUserNameHint.Size = New-Object System.Drawing.Size(535, 20)
    $lblUserNameHint.Font = New-Object System.Drawing.Font('Segoe UI', 8, [System.Drawing.FontStyle]::Italic)
    $lblUserNameHint.ForeColor = [System.Drawing.Color]::Gray
    $lblUserNameHint.BackColor = $panelPermissions.BackColor
    $lblUserNameHint.Enabled = $false
    $panelPermissions.Controls.Add($lblUserNameHint)
    $panelPermissions.Controls.Add($tbUserName)
    # Bring textbox to front so it appears above hint
    $tbUserName.BringToFront()
    
    # Show/hide hint based on textbox content
    $updateHintVisibility = {
        if ($tbUserName.Text -eq "") {
            $lblUserNameHint.Visible = $true
        } else {
            $lblUserNameHint.Visible = $false
        }
    }
    
    $tbUserName.Add_GotFocus($updateHintVisibility)
    $tbUserName.Add_LostFocus($updateHintVisibility)
    $tbUserName.Add_TextChanged($updateHintVisibility)
    
    # Initialize hint visibility
    & $updateHintVisibility
    
    $lblUserHint = New-Object System.Windows.Forms.Label
    $lblUserHint.Text = "Load from Report (existing permissions) or from AD (all users/groups). Select from dropdown or type manually. For multiple users, separate with commas."
    $lblUserHint.Font = New-Object System.Drawing.Font('Segoe UI', 8)
    $lblUserHint.ForeColor = [System.Drawing.Color]::Gray
    $lblUserHint.Location = New-Object System.Drawing.Point(15, 135)
    $lblUserHint.Size = New-Object System.Drawing.Size(540, 30)
    $panelPermissions.Controls.Add($lblUserHint)
    
    # Permission level - Role selection with checkboxes
    $lblPermission = New-Object System.Windows.Forms.Label
    $lblPermission.Text = "Access Level (Role):"
    $lblPermission.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblPermission.Location = New-Object System.Drawing.Point(15, 175)
    $lblPermission.Size = New-Object System.Drawing.Size(200, 20)
    $panelPermissions.Controls.Add($lblPermission)
    
    # Select All / Deselect All button for roles
    $btnSelectAllRoles = New-Object System.Windows.Forms.Button
    $btnSelectAllRoles.Text = "Select All Roles"
    $btnSelectAllRoles.Font = New-Object System.Drawing.Font('Segoe UI', 8, [System.Drawing.FontStyle]::Regular)
    $btnSelectAllRoles.Location = New-Object System.Drawing.Point(220, 173)
    $btnSelectAllRoles.Size = New-Object System.Drawing.Size(100, 25)
    $btnSelectAllRoles.BackColor = [System.Drawing.Color]::LightBlue
    $btnSelectAllRoles.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $panelPermissions.Controls.Add($btnSelectAllRoles)
    
    # CheckedListBox for roles
    $clbRoles = New-Object System.Windows.Forms.CheckedListBox
    $clbRoles.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $clbRoles.Location = New-Object System.Drawing.Point(15, 200)
    $clbRoles.Size = New-Object System.Drawing.Size(540, 105)
    $clbRoles.CheckOnClick = $true
    $clbRoles.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $clbRoles.Items.AddRange(@("Browser", "Content Manager", "My Reports", "Publisher", "Report Builder"))
    $clbRoles.SetItemChecked(0, $true)  # Check Browser by default
    $panelPermissions.Controls.Add($clbRoles)
    
    # Selected items summary
    $lblSelected = New-Object System.Windows.Forms.Label
    $lblSelected.Text = "Selected Items (Reports & Folders):"
    $lblSelected.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblSelected.Location = New-Object System.Drawing.Point(15, 310)
    $lblSelected.Size = New-Object System.Drawing.Size(540, 20)
    $panelPermissions.Controls.Add($lblSelected)
    
    $rtbSelectedReports = New-Object System.Windows.Forms.RichTextBox
    $rtbSelectedReports.Location = New-Object System.Drawing.Point(15, 335)
    $rtbSelectedReports.Size = New-Object System.Drawing.Size(540, 140)
    $rtbSelectedReports.ReadOnly = $true
    $rtbSelectedReports.Font = New-Object System.Drawing.Font('Consolas', 9)
    $rtbSelectedReports.BackColor = [System.Drawing.Color]::White
    $rtbSelectedReports.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $panelPermissions.Controls.Add($rtbSelectedReports)
    
    # Update selected items function (optimized for performance)
    $updateSelectedReports = {
        # Skip update if events are being suppressed (during bulk operations)
        if ($script:suppressCheckEvents) {
            return
        }
        
        $selectedNodes = Get-SelectedReportsAndFolders -Nodes $tvReports.Nodes
        
        # Suspend RichTextBox updates for better performance
        $rtbSelectedReports.SuspendLayout()
        try {
            $rtbSelectedReports.Clear()
            if ($selectedNodes.Count -eq 0) {
                $rtbSelectedReports.Text = "No items selected"
                $rtbSelectedReports.ForeColor = [System.Drawing.Color]::Gray
            } else {
                # Build text in memory first, then set all at once for better performance
                $itemList = New-Object System.Text.StringBuilder
                
                # Count reports and folders
                $reportCount = ($selectedNodes | Where-Object { $_.Tag.Type -eq "Report" }).Count
                $folderCount = ($selectedNodes | Where-Object { $_.Tag.Type -eq "Folder" }).Count
                
                $summaryParts = @()
                if ($reportCount -gt 0) { $summaryParts += "$reportCount report(s)" }
                if ($folderCount -gt 0) { $summaryParts += "$folderCount folder(s)" }
                $itemList.AppendLine("$($summaryParts -join ' and ') selected:") | Out-Null
                $itemList.AppendLine("") | Out-Null
                
                foreach ($node in $selectedNodes) {
                    if ($node.Tag) {
                        $itemType = if ($node.Tag.Type -eq "Folder") { "[Folder]" } else { "[Report]" }
                        $itemPath = if ($node.Tag.FullPath) { $node.Tag.FullPath } elseif ($node.Tag.Path) { $node.Tag.Path } else { $node.Text }
                        $itemList.AppendLine("• $itemType $itemPath") | Out-Null
                    }
                }
                
                $rtbSelectedReports.Text = $itemList.ToString()
                $rtbSelectedReports.ForeColor = [System.Drawing.Color]::Black
            }
        }
        finally {
            $rtbSelectedReports.ResumeLayout()
        }
    }
    
    $tvReports.Add_AfterCheck({
        param($source, $e)
        
        # Skip processing if events are being suppressed (during bulk operations)
        if ($script:suppressCheckEvents) {
            return
        }
        
        $nodeType = if ($e.Node.Tag) { $e.Node.Tag.Type } else { $null }
        
        # If folder or server root is checked/unchecked, use bulk update for performance
        if ($nodeType -eq "Folder" -or $nodeType -eq "ServerRoot") {
            # Use bulk update function to improve performance (suppresses events during bulk operation)
            Set-AllDescendantNodesCheckedBulk -Node $e.Node -Checked $e.Node.Checked -TreeView $tvReports -SuppressEventsFlag ([ref]$script:suppressCheckEvents)
        }
        
        # If a report/dashboard is checked AND auto-select parent folders is enabled, check all parent folders
        if ($nodeType -eq "Report" -and $e.Node.Checked -and $chkAutoSelectParents.Checked) {
            Select-ParentFolders -Node $e.Node -SuppressEventsFlag ([ref]$script:suppressCheckEvents)
        }
        
        # Update selected reports display (only once, after bulk operations complete)
        & $updateSelectedReports
    })
    
    # Apply button
    $btnApply = New-Object System.Windows.Forms.Button
    $btnApply.Text = "Apply Permissions to Selected Items"
    $btnApply.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $btnApply.Location = New-Object System.Drawing.Point(15, 485)
    $btnApply.Size = New-Object System.Drawing.Size(540, 50)
    $btnApply.BackColor = [System.Drawing.Color]::ForestGreen
    $btnApply.ForeColor = [System.Drawing.Color]::White
    $btnApply.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnApply.Enabled = $false
    $panelPermissions.Controls.Add($btnApply)
    
    # Close button
    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = "Close"
    $btnClose.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $btnClose.Location = New-Object System.Drawing.Point(540, 700)
    $btnClose.Size = New-Object System.Drawing.Size(100, 35)
    $btnClose.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
    $form.Controls.Add($btnClose)
    
    # Variables
    $script:currentServer = $null
    $script:currentReports = @()
    $script:currentCredential = $null
    $script:allExpanded = $true
    $script:suppressCheckEvents = $false
    $script:adUserMapping = @{}
    
    # Load Reports button click
    $btnLoadReports.Add_Click({
        try {
            $lblStatus.Text = "Loading reports..."
            $lblStatus.ForeColor = [System.Drawing.Color]::Blue
            $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            $btnLoadReports.Enabled = $false
            $tvReports.Nodes.Clear()
            $rtbSelectedReports.Clear()
            $chkSelectAll.Enabled = $false
            $btnExpandAll.Enabled = $false
            $chkSelectAll.Checked = $false
            $btnExpandAll.Text = "Expand All"
            $btnExpandAll.BackColor = [System.Drawing.Color]::LightGreen
            $script:allExpanded = $true
            # Clear search box
            $tbSearch.Text = ""
            $lblSearchStatus.Text = ""
            $btnClearSearch.Enabled = $false
            $btnSelectHighlighted.Enabled = $false
            # Clear and disable type selection checkboxes
            $chkSelectFolders.Checked = $false
            $chkSelectPBIX.Checked = $false
            $chkSelectRDL.Checked = $false
            $chkSelectFolders.Enabled = $false
            $chkSelectPBIX.Enabled = $false
            $chkSelectRDL.Enabled = $false
            $chkAutoSelectParents.Enabled = $false
            [System.Windows.Forms.Application]::DoEvents()
            
            Write-Host "`n=== LOADING REPORTS ===" -ForegroundColor Cyan
            
            # Get selected server
            if ($cmbServer.SelectedIndex -lt 0) {
                $lblStatus.Text = "Please select a server first."
                $lblStatus.ForeColor = [System.Drawing.Color]::Red
                [System.Windows.Forms.MessageBox]::Show("Please select a server first.", "No Server Selected", 'OK', 'Warning') | Out-Null
                return
            }
            
            $selectedServer = $servers[$cmbServer.SelectedIndex]
            $script:currentServer = $selectedServer
            $serverUri = if ($selectedServer.ReportServerUrl) { $selectedServer.ReportServerUrl } else { $selectedServer.ReportServerUri }
            
            Write-Host "Server: $($selectedServer.Name)" -ForegroundColor White
            Write-Host "URI: $serverUri" -ForegroundColor White
            
            # Get credentials
            try {
                Write-Host "Getting credentials..." -ForegroundColor Gray
                $script:currentCredential = Get-SharedCredential -ConfigPath $ConfigPath
                Write-Host "✓ Credentials obtained" -ForegroundColor Green
            }
            catch {
                $errorMsg = "Failed to get credentials: $($_.Exception.Message)"
                Write-Host "✗ $errorMsg" -ForegroundColor Red
                $lblStatus.Text = $errorMsg
                $lblStatus.ForeColor = [System.Drawing.Color]::Red
                [System.Windows.Forms.MessageBox]::Show($errorMsg, "Error", 'OK', 'Error') | Out-Null
                return
            }
            
            # Load reports
            Write-Host "Fetching reports from server..." -ForegroundColor Gray
            $errorMessages = ""
            $script:currentReports = Get-ReportsFromServer -ServerUri $serverUri -Credential $script:currentCredential -ErrorMessages ([ref]$errorMessages)
            
            if ($script:currentReports.Count -eq 0) {
                $statusMsg = "No reports found on this server."
                if ($errorMessages) {
                    $statusMsg += " Errors: $errorMessages"
                }
                $lblStatus.Text = $statusMsg
                $lblStatus.ForeColor = [System.Drawing.Color]::Orange
                $tvReports.Nodes.Clear()
                $btnApply.Enabled = $false
                $chkSelectAll.Enabled = $false
                $btnExpandAll.Enabled = $false
                $btnSelectHighlighted.Enabled = $false
                
                if ($errorMessages) {
                    [System.Windows.Forms.MessageBox]::Show("No reports found.`n`nErrors:`n$errorMessages`n`nPlease check:`n- Server URL is correct`n- Credentials have access to the server`n- Server is accessible", "No Reports Found", 'OK', 'Warning') | Out-Null
                } else {
                    [System.Windows.Forms.MessageBox]::Show("No reports found on this server.`n`nThe server may not have any reports, or they may be in a location you don't have access to.", "No Reports Found", 'OK', 'Information') | Out-Null
                }
            } else {
                Write-Host "Building tree view with $($script:currentReports.Count) reports..." -ForegroundColor Gray
                Update-TreeViewFromReports -Reports $script:currentReports -TreeView $tvReports -ServerName $selectedServer.Name -ServerAddress $serverUri
                Write-Host "✓ Tree view built successfully" -ForegroundColor Green
                
                # Automatically expand all nodes after loading
                Write-Host "Expanding all nodes..." -ForegroundColor Gray
                Set-AllNodesExpanded -Nodes $tvReports.Nodes -Expanded $true
                Write-Host "✓ All nodes expanded" -ForegroundColor Green
                
                # Scroll to top after expanding
                if ($tvReports.Nodes.Count -gt 0) {
                    $tvReports.TopNode = $tvReports.Nodes[0]
                }
                
                $lblStatus.Text = "Loaded $($script:currentReports.Count) report(s). Select reports and set permissions."
                $lblStatus.ForeColor = [System.Drawing.Color]::Green
                $btnApply.Enabled = $true
                $chkSelectAll.Enabled = $true
                $btnExpandAll.Enabled = $true
                # Update button state since all are now expanded
                $btnExpandAll.Text = "Collapse All"
                $btnExpandAll.BackColor = [System.Drawing.Color]::LightCoral
                $script:allExpanded = $true
                # Enable type selection checkboxes
                $chkSelectFolders.Enabled = $true
                $chkSelectPBIX.Enabled = $true
                $chkSelectRDL.Enabled = $true
                $chkAutoSelectParents.Enabled = $true
                # Load Users button will be enabled when reports are selected
                & $updateSelectedReports
                
                Write-Host "✓ Reports loaded successfully" -ForegroundColor Green
            }
        }
        catch {
            $errorMsg = "Error: $($_.Exception.Message)"
            Write-Host "✗ $errorMsg" -ForegroundColor Red
            $lblStatus.Text = $errorMsg
            $lblStatus.ForeColor = [System.Drawing.Color]::Red
            [System.Windows.Forms.MessageBox]::Show("Failed to load reports: $($_.Exception.Message)`n`nStack trace: $($_.ScriptStackTrace)", "Error", 'OK', 'Error') | Out-Null
        }
        finally {
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
            $btnLoadReports.Enabled = $true
        }
    })
    
    # ALL checkbox click - Select/Deselect all items and also check/uncheck type filters
    $chkSelectAll.Add_CheckedChanged({
        # Check/uncheck all type filter checkboxes (Folders, PBIX, RDL)
        if ($chkSelectFolders.Enabled) {
            $chkSelectFolders.Checked = $chkSelectAll.Checked
        }
        if ($chkSelectPBIX.Enabled) {
            $chkSelectPBIX.Checked = $chkSelectAll.Checked
        }
        if ($chkSelectRDL.Enabled) {
            $chkSelectRDL.Checked = $chkSelectAll.Checked
        }
        
        if ($tvReports.Nodes.Count -eq 0) {
            return
        }
        
        # Suspend layout and suppress events for better performance during bulk operation
        $tvReports.BeginUpdate()
        $script:suppressCheckEvents = $true
        
        try {
            # Check/uncheck all report nodes
            Set-AllReportNodesChecked -Nodes $tvReports.Nodes -Checked $chkSelectAll.Checked
            
            # Also check/uncheck server root node if it exists for consistency
            foreach ($rootNode in $tvReports.Nodes) {
                if ($rootNode.Tag -and $rootNode.Tag.Type -eq "ServerRoot") {
                    $rootNode.Checked = $chkSelectAll.Checked
                    break
                }
            }
        }
        finally {
            $script:suppressCheckEvents = $false
            $tvReports.EndUpdate()
        }
        
        # Update selected reports display once after bulk operation
        & $updateSelectedReports
    })
    
    # Expand All / Collapse All button click
    $btnExpandAll.Add_Click({
        if ($tvReports.Nodes.Count -eq 0) {
            return
        }
        
        $script:allExpanded = -not $script:allExpanded
        
        if ($script:allExpanded) {
            Set-AllNodesExpanded -Nodes $tvReports.Nodes -Expanded $true
            $btnExpandAll.Text = "Collapse All"
            $btnExpandAll.BackColor = [System.Drawing.Color]::LightCoral
            # Scroll to top after expanding all
            if ($tvReports.Nodes.Count -gt 0) {
                $tvReports.TopNode = $tvReports.Nodes[0]
            }
        } else {
            Close-AllNodes -Nodes $tvReports.Nodes
            $btnExpandAll.Text = "Expand All"
            $btnExpandAll.BackColor = [System.Drawing.Color]::LightGreen
        }
    })
    
    # Search textbox - real-time search as user types with live filtering
    $tbSearch.Add_TextChanged({
        if ($script:currentReports.Count -eq 0) {
            return
        }
        
        $searchText = $tbSearch.Text.Trim()
        
        if ([string]::IsNullOrWhiteSpace($searchText)) {
            # Clear search - restore all reports
            $tvReports.BeginUpdate()
            $serverUri = if ($script:currentServer.ReportServerUrl) { $script:currentServer.ReportServerUrl } else { $script:currentServer.ReportServerUri }
            Update-TreeViewFromReports -Reports $script:currentReports -TreeView $tvReports -ServerName $script:currentServer.Name -ServerAddress $serverUri
            $tvReports.EndUpdate()
            $lblSearchStatus.Text = ""
            $btnClearSearch.Enabled = $false
            $btnSelectHighlighted.Enabled = $false
        } else {
            # Filter reports based on search text (only search report names, not folder names)
            $searchLower = $searchText.ToLower()
            $filteredReports = $script:currentReports | Where-Object {
                $_.Name.ToLower().Contains($searchLower)
            }
            
            # Rebuild tree with filtered reports
            $tvReports.BeginUpdate()
            $serverUri = if ($script:currentServer.ReportServerUrl) { $script:currentServer.ReportServerUrl } else { $script:currentServer.ReportServerUri }
            Update-TreeViewFromReports -Reports $filteredReports -TreeView $tvReports -ServerName $script:currentServer.Name -ServerAddress $serverUri
            
            # Expand all to show filtered results
            Set-AllNodesExpanded -Nodes $tvReports.Nodes -Expanded $true
            $tvReports.EndUpdate()
            
            # Scroll to top
            if ($tvReports.Nodes.Count -gt 0) {
                $tvReports.TopNode = $tvReports.Nodes[0]
            }
            
            if ($filteredReports.Count -eq 0) {
                $lblSearchStatus.Text = "No matches"
                $lblSearchStatus.ForeColor = [System.Drawing.Color]::Red
                $btnSelectHighlighted.Enabled = $false
            } else {
                $lblSearchStatus.Text = "$($filteredReports.Count) match(es)"
                $lblSearchStatus.ForeColor = [System.Drawing.Color]::DarkGreen
                $btnSelectHighlighted.Enabled = $true
            }
            
            $btnClearSearch.Enabled = $true
        }
    })
    
    # Clear search button
    $btnClearSearch.Add_Click({
        $tbSearch.Text = ""
        $tbSearch.Focus()
    })
    
    # Select All Filtered button - Select ALL currently visible (filtered) items
    $btnSelectHighlighted.Add_Click({
        if ($tvReports.Nodes.Count -eq 0) {
            return
        }
        
        # Function to select all visible nodes (reports and folders)
        function Select-AllVisibleNodes {
            param([System.Windows.Forms.TreeNodeCollection]$Nodes)
            
            foreach ($node in $Nodes) {
                # Check all report and folder nodes
                if ($node.Tag -and ($node.Tag.Type -eq "Report" -or $node.Tag.Type -eq "Folder")) {
                    $node.Checked = $true
                }
                
                # Recursively check child nodes
                if ($node.Nodes.Count -gt 0) {
                    Select-AllVisibleNodes -Nodes $node.Nodes
                }
            }
        }
        
        # Suspend layout and suppress events for better performance during bulk operation
        $tvReports.BeginUpdate()
        $script:suppressCheckEvents = $true
        
        try {
            # Select all visible items in the filtered tree
            Select-AllVisibleNodes -Nodes $tvReports.Nodes
        }
        finally {
            $script:suppressCheckEvents = $false
            $tvReports.EndUpdate()
        }
        
        # Update selected reports display once after bulk operation
        & $updateSelectedReports
        
        # Show confirmation
        $selectedCount = (Get-SelectedReportsAndFolders -Nodes $tvReports.Nodes).Count
        $lblStatus.Text = "Selected all $selectedCount filtered item(s)"
        $lblStatus.ForeColor = [System.Drawing.Color]::Green
    })
    
    # Folder type checkbox - select/deselect all folders
    $chkSelectFolders.Add_CheckedChanged({
        if ($tvReports.Nodes.Count -eq 0) {
            return
        }
        
        # Suspend layout and suppress events for better performance during bulk operation
        $tvReports.BeginUpdate()
        $script:suppressCheckEvents = $true
        
        try {
            Set-NodesByTypeChecked -Nodes $tvReports.Nodes -ItemType "Folder" -Checked $chkSelectFolders.Checked
        }
        finally {
            $script:suppressCheckEvents = $false
            $tvReports.EndUpdate()
        }
        
        # Update selected items display once after bulk operation
        & $updateSelectedReports
    })
    
    # PBIX type checkbox - select/deselect all PBIX reports
    $chkSelectPBIX.Add_CheckedChanged({
        if ($tvReports.Nodes.Count -eq 0) {
            return
        }
        
        # Suspend layout and suppress events for better performance during bulk operation
        $tvReports.BeginUpdate()
        $script:suppressCheckEvents = $true
        
        try {
            Set-NodesByTypeChecked -Nodes $tvReports.Nodes -ItemType "PBIX" -Checked $chkSelectPBIX.Checked
            
            # If auto-select parent folders is enabled and we're checking PBIX, select all parent folders
            if ($chkSelectPBIX.Checked -and $chkAutoSelectParents.Checked) {
                # Find all checked PBIX nodes and select their parents
                function Select-ParentsOfCheckedReports {
                    param([System.Windows.Forms.TreeNodeCollection]$Nodes, [string]$ReportType)
                    foreach ($node in $Nodes) {
                        if ($node.Tag -and $node.Tag.Type -eq "Report" -and $node.Checked -and $node.Tag.ReportType -like "*$ReportType*") {
                            Select-ParentFolders -Node $node -SuppressEventsFlag ([ref]$script:suppressCheckEvents)
                        }
                        if ($node.Nodes.Count -gt 0) {
                            Select-ParentsOfCheckedReports -Nodes $node.Nodes -ReportType $ReportType
                        }
                    }
                }
                Select-ParentsOfCheckedReports -Nodes $tvReports.Nodes -ReportType "PBIX"
            }
        }
        finally {
            $script:suppressCheckEvents = $false
            $tvReports.EndUpdate()
        }
        
        # Update selected items display once after bulk operation
        & $updateSelectedReports
    })
    
    # RDL type checkbox - select/deselect all RDL reports
    $chkSelectRDL.Add_CheckedChanged({
        if ($tvReports.Nodes.Count -eq 0) {
            return
        }
        
        # Suspend layout and suppress events for better performance during bulk operation
        $tvReports.BeginUpdate()
        $script:suppressCheckEvents = $true
        
        try {
            Set-NodesByTypeChecked -Nodes $tvReports.Nodes -ItemType "RDL" -Checked $chkSelectRDL.Checked
            
            # If auto-select parent folders is enabled and we're checking RDL, select all parent folders
            if ($chkSelectRDL.Checked -and $chkAutoSelectParents.Checked) {
                # Find all checked RDL nodes and select their parents
                function Select-ParentsOfCheckedReports {
                    param([System.Windows.Forms.TreeNodeCollection]$Nodes, [string]$ReportType)
                    foreach ($node in $Nodes) {
                        if ($node.Tag -and $node.Tag.Type -eq "Report" -and $node.Checked -and $node.Tag.ReportType -like "*$ReportType*") {
                            Select-ParentFolders -Node $node -SuppressEventsFlag ([ref]$script:suppressCheckEvents)
                        }
                        if ($node.Nodes.Count -gt 0) {
                            Select-ParentsOfCheckedReports -Nodes $node.Nodes -ReportType $ReportType
                        }
                    }
                }
                Select-ParentsOfCheckedReports -Nodes $tvReports.Nodes -ReportType "RDL"
            }
        }
        finally {
            $script:suppressCheckEvents = $false
            $tvReports.EndUpdate()
        }
        
        # Update selected items display once after bulk operation
        & $updateSelectedReports
    })
    
    # Auto-select parent folders checkbox - when enabled, select parents of all currently checked reports
    $chkAutoSelectParents.Add_CheckedChanged({
        if ($tvReports.Nodes.Count -eq 0) {
            return
        }
        
        # Only process when checkbox is being checked (not unchecked)
        if ($chkAutoSelectParents.Checked) {
            # Suspend layout and suppress events for better performance during bulk operation
            $tvReports.BeginUpdate()
            $script:suppressCheckEvents = $true
            
            try {
                # Find all currently checked report nodes and select their parents
                function Select-ParentsOfAllCheckedReports {
                    param([System.Windows.Forms.TreeNodeCollection]$Nodes)
                    foreach ($node in $Nodes) {
                        if ($node.Tag -and $node.Tag.Type -eq "Report" -and $node.Checked) {
                            Select-ParentFolders -Node $node -SuppressEventsFlag ([ref]$script:suppressCheckEvents)
                        }
                        if ($node.Nodes.Count -gt 0) {
                            Select-ParentsOfAllCheckedReports -Nodes $node.Nodes
                        }
                    }
                }
                Select-ParentsOfAllCheckedReports -Nodes $tvReports.Nodes
            }
            finally {
                $script:suppressCheckEvents = $false
                $tvReports.EndUpdate()
            }
            
            # Update selected items display once after bulk operation
            & $updateSelectedReports
        }
    })
    
    # Select All Roles button click
    $script:allRolesSelected = $false
    $btnSelectAllRoles.Add_Click({
        $script:allRolesSelected = -not $script:allRolesSelected
        
        for ($i = 0; $i -lt $clbRoles.Items.Count; $i++) {
            $clbRoles.SetItemChecked($i, $script:allRolesSelected)
        }
        
        if ($script:allRolesSelected) {
            $btnSelectAllRoles.Text = "Deselect All Roles"
            $btnSelectAllRoles.BackColor = [System.Drawing.Color]::LightCoral
        } else {
            $btnSelectAllRoles.Text = "Select All Roles"
            $btnSelectAllRoles.BackColor = [System.Drawing.Color]::LightBlue
        }
    })
    
    # Load Users from AD button click
    $btnLoadADUsers.Add_Click({
        try {
            $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            $btnLoadADUsers.Enabled = $false
            $lblStatus.Text = "Loading users from Active Directory..."
            $lblStatus.ForeColor = [System.Drawing.Color]::Blue
            [System.Windows.Forms.Application]::DoEvents()
            
            Write-Host "`n=== Loading Users from Active Directory ===" -ForegroundColor Cyan
            
            $searchFilter = $tbADSearch.Text.Trim()
            if ([string]::IsNullOrWhiteSpace($searchFilter)) {
                $searchFilter = "*"
            }
            
            Write-Host "Search filter: $searchFilter" -ForegroundColor White
            
            # Get AD users and groups
            $adObjects = Get-ADUsersAndGroups -SearchFilter $searchFilter -MaxResults 500
            
            if ($adObjects.Count -eq 0) {
                $cmbUsers.Items.Clear()
                $cmbUsers.Enabled = $false
                $lblStatus.Text = "No users or groups found in Active Directory matching filter: $searchFilter"
                $lblStatus.ForeColor = [System.Drawing.Color]::Orange
                [System.Windows.Forms.MessageBox]::Show("No users or groups found matching filter: $searchFilter`n`nTry a different search filter (e.g., 'john*' or '*').", "No Results", 'OK', 'Information') | Out-Null
            } else {
                # Populate combobox with AD objects
                $script:suppressComboFilter = $true
                $cmbUsers.BeginUpdate()
                $cmbUsers.Items.Clear()
                
                # Store mapping of display text to actual username
                $script:adUserMapping = @{}
                $script:allLoadedUsers = @()
                $script:allLoadedUsersMapping = @{}
                
                foreach ($adObj in $adObjects) {
                    $cmbUsers.Items.Add($adObj.DisplayText) | Out-Null
                    $script:adUserMapping[$adObj.DisplayText] = $adObj.Name
                    # Store for filtering
                    $script:allLoadedUsers += $adObj.DisplayText
                    $script:allLoadedUsersMapping[$adObj.DisplayText] = $adObj.Name
                }
                
                $cmbUsers.EndUpdate()
                
                $cmbUsers.Enabled = $true
                # Set placeholder text while still suppressing events
                $cmbUsers.SelectedIndex = -1
                try {
                    $cmbUsers.Text = "🔍 Type to search..."
                } catch {
                    # Ignore errors setting placeholder text
                }
                
                $script:suppressComboFilter = $false
                
                $userCount = ($adObjects | Where-Object { $_.Type -eq "User" }).Count
                $groupCount = ($adObjects | Where-Object { $_.Type -eq "Group" }).Count
                
                $lblStatus.Text = "Loaded from AD: $userCount user(s), $groupCount group(s) - Type in dropdown to search"
                $lblStatus.ForeColor = [System.Drawing.Color]::Green
                Write-Host "✓ Loaded from AD: $userCount user(s), $groupCount group(s)" -ForegroundColor Green
            }
        }
        catch {
            $errorMsg = "Failed to load from Active Directory: $($_.Exception.Message)"
            Write-Host "✗ $errorMsg" -ForegroundColor Red
            $lblStatus.Text = $errorMsg
            $lblStatus.ForeColor = [System.Drawing.Color]::Red
            [System.Windows.Forms.MessageBox]::Show("$errorMsg`n`nMake sure you have access to Active Directory and that you're on a domain-joined computer.", "Error", 'OK', 'Error') | Out-Null
        }
        finally {
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
            $btnLoadADUsers.Enabled = $true
        }
    })
    
    # Load Users button click - load users from first selected report
    $btnLoadUsers.Add_Click({
        try {
            $selectedNodes = Get-SelectedReportNodes -Nodes $tvReports.Nodes
            if ($selectedNodes.Count -eq 0) {
                [System.Windows.Forms.MessageBox]::Show("Please select at least one report first.", "No Reports Selected", 'OK', 'Warning') | Out-Null
                return
            }
            
            # Use the first selected report to load users
            $firstReport = $selectedNodes[0]
            if (-not $firstReport.Tag -or $firstReport.Tag.Type -ne "Report") {
                [System.Windows.Forms.MessageBox]::Show("Invalid report selected.", "Error", 'OK', 'Error') | Out-Null
                return
            }
            
            $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            $btnLoadUsers.Enabled = $false
            $lblStatus.Text = "Loading users from report..."
            [System.Windows.Forms.Application]::DoEvents()
            
            Write-Host "`n=== Loading Users from Report ===" -ForegroundColor Cyan
            Write-Host "Report: $($firstReport.Tag.Name)" -ForegroundColor White
            
            $serverUri = if ($script:currentServer.ReportServerUrl) { $script:currentServer.ReportServerUrl } else { $script:currentServer.ReportServerUri }
            
            # Build item path
            if ($firstReport.Tag.Path -and $firstReport.Tag.Path -ne "/") {
                $itemPath = if ($firstReport.Tag.Path.EndsWith("/")) {
                    "$($firstReport.Tag.Path)$($firstReport.Tag.Name)"
                } else {
                    "$($firstReport.Tag.Path)/$($firstReport.Tag.Name)"
                }
            } else {
                $itemPath = "/$($firstReport.Tag.Name)"
            }
            
            $itemId = $firstReport.Tag.Id
            
            Write-Host "Path: $itemPath" -ForegroundColor White
            Write-Host "Id: $itemId" -ForegroundColor White
            
            # Get users
            $users = Get-ReportUsers -ServerUri $serverUri -ItemId $itemId -ItemPath $itemPath -Credential $script:currentCredential
            
            if ($users.Count -eq 0) {
                $cmbUsers.Items.Clear()
                $cmbUsers.Enabled = $false
                $lblStatus.Text = "No users found with access to this report"
                $lblStatus.ForeColor = [System.Drawing.Color]::Orange
                [System.Windows.Forms.MessageBox]::Show("No users found with access to this report.`n`nYou can still type a username manually or load from AD.", "No Users Found", 'OK', 'Information') | Out-Null
            } else {
                # Populate combobox with distinct usernames
                $script:suppressComboFilter = $true
                $cmbUsers.BeginUpdate()
                $cmbUsers.Items.Clear()
                
                # Clear AD mapping when loading from report
                $script:adUserMapping = @{}
                $script:allLoadedUsers = @()
                $script:allLoadedUsersMapping = @{}
                
                foreach ($user in $users) {
                    $displayText = "$($user.UserName)"
                    if ($user.Roles) {
                        $roleNames = @()
                        foreach ($role in $user.Roles) {
                            if ($role -is [string]) {
                                $roleNames += $role
                            } elseif ($role.Name) {
                                $roleNames += $role.Name
                            }
                        }
                        if ($roleNames.Count -gt 0) {
                            $displayText += " ($($roleNames -join ', '))"
                        }
                    }
                    $cmbUsers.Items.Add($user.UserName) | Out-Null
                    # Store for filtering
                    $script:allLoadedUsers += $user.UserName
                }
                
                $cmbUsers.EndUpdate()
                
                $cmbUsers.Enabled = $true
                # Set placeholder text while still suppressing events
                $cmbUsers.SelectedIndex = -1
                try {
                    $cmbUsers.Text = "🔍 Type to search..."
                } catch {
                    # Ignore errors setting placeholder text
                }
                
                $script:suppressComboFilter = $false
                
                $lblStatus.Text = "Loaded $($users.Count) user(s) from report - Type in dropdown to search"
                $lblStatus.ForeColor = [System.Drawing.Color]::Green
                Write-Host "✓ Loaded $($users.Count) user(s)" -ForegroundColor Green
            }
        }
        catch {
            $errorMsg = "Failed to load users: $($_.Exception.Message)"
            Write-Host "✗ $errorMsg" -ForegroundColor Red
            $lblStatus.Text = $errorMsg
            $lblStatus.ForeColor = [System.Drawing.Color]::Red
            [System.Windows.Forms.MessageBox]::Show($errorMsg, "Error", 'OK', 'Error') | Out-Null
        }
        finally {
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
            $btnLoadUsers.Enabled = $true
        }
    })
    
    # User dropdown selection changed - populate textbox with exact username
    $cmbUsers.Add_SelectedIndexChanged({
        if ($cmbUsers.SelectedItem) {
            $selectedText = $cmbUsers.SelectedItem.ToString()
            
            # Skip placeholder text
            if ($selectedText -eq "🔍 Type to search...") {
                return
            }
            
            # Check if this is from AD (has mapping) or from report (direct username)
            if ($script:allLoadedUsersMapping -and $script:allLoadedUsersMapping.ContainsKey($selectedText)) {
                # AD user - use the mapped username
                $actualUserName = $script:allLoadedUsersMapping[$selectedText]
                $tbUserName.Text = $actualUserName
                Write-Host "  Selected AD user: $actualUserName (from: $selectedText)" -ForegroundColor Cyan
            } elseif ($script:adUserMapping -and $script:adUserMapping.ContainsKey($selectedText)) {
                # Fallback to old mapping
                $actualUserName = $script:adUserMapping[$selectedText]
                $tbUserName.Text = $actualUserName
                Write-Host "  Selected AD user: $actualUserName (from: $selectedText)" -ForegroundColor Cyan
            } else {
                # Report user - use the selection directly
                $tbUserName.Text = $selectedText
                Write-Host "  Selected user: $selectedText" -ForegroundColor Cyan
            }
        }
    })
    
    # Update Load Users button state when reports are selected/deselected
    $originalUpdateSelectedReports = $updateSelectedReports
    $updateSelectedReports = {
        & $originalUpdateSelectedReports
        
        $selectedNodes = Get-SelectedReportNodes -Nodes $tvReports.Nodes
        $btnLoadUsers.Enabled = ($selectedNodes.Count -gt 0)
    }
    
    # Apply button click
    $btnApply.Add_Click({
        try {
            $selectedNodes = Get-SelectedReportsAndFolders -Nodes $tvReports.Nodes
            if ($selectedNodes.Count -eq 0) {
                [System.Windows.Forms.MessageBox]::Show("Please select at least one report or folder.", "No Items Selected", 'OK', 'Warning') | Out-Null
                return
            }
            
            $userInput = $tbUserName.Text.Trim()
            if ([string]::IsNullOrWhiteSpace($userInput)) {
                [System.Windows.Forms.MessageBox]::Show("Please enter a user name or group. You can enter multiple users separated by commas.", "No User Specified", 'OK', 'Warning') | Out-Null
                return
            }
            
            # Parse comma-separated usernames
            $userNames = @()
            $userInput -split ',' | ForEach-Object {
                $trimmedUser = $_.Trim()
                if (-not [string]::IsNullOrWhiteSpace($trimmedUser)) {
                    $userNames += $trimmedUser
                }
            }
            
            if ($userNames.Count -eq 0) {
                [System.Windows.Forms.MessageBox]::Show("Please enter at least one valid user name or group.", "No User Specified", 'OK', 'Warning') | Out-Null
                return
            }
            
            # Get selected roles from CheckedListBox
            $selectedRoles = @()
            for ($i = 0; $i -lt $clbRoles.Items.Count; $i++) {
                if ($clbRoles.GetItemChecked($i)) {
                    $selectedRoles += $clbRoles.Items[$i].ToString()
                }
            }
            
            if ($selectedRoles.Count -eq 0) {
                [System.Windows.Forms.MessageBox]::Show("Please select at least one permission level.", "No Permission Level", 'OK', 'Warning') | Out-Null
                return
            }
            
            # Build confirmation message
            $userList = if ($userNames.Count -eq 1) {
                $userNames[0]
            } else {
                "$($userNames.Count) users: $($userNames -join ', ')"
            }
            $roleList = if ($selectedRoles.Count -eq 1) {
                $selectedRoles[0]
            } else {
                "$($selectedRoles.Count) roles: $($selectedRoles -join ', ')"
            }
            
            # Count reports and folders separately
            $reportCount = ($selectedNodes | Where-Object { $_.Tag.Type -eq "Report" }).Count
            $folderCount = ($selectedNodes | Where-Object { $_.Tag.Type -eq "Folder" }).Count
            $itemDescription = @()
            if ($reportCount -gt 0) { $itemDescription += "$reportCount report(s)" }
            if ($folderCount -gt 0) { $itemDescription += "$folderCount folder(s)" }
            
            $totalOperations = $userNames.Count * $selectedNodes.Count
            
            $confirm = [System.Windows.Forms.MessageBox]::Show(
                "Apply role(s) ($roleList) to $userList for $($itemDescription -join ' and ')?`n`nTotal operations: $totalOperations (${userNames.Count} user(s) × $($selectedNodes.Count) item(s))`n`nThis will modify the permissions on the server.",
                "Confirm Permission Change",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Question
            )
            
            if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) {
                return
            }
            
            $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            $btnApply.Enabled = $false
            $lblStatus.Text = "Applying permissions..."
            [System.Windows.Forms.Application]::DoEvents()
            
            $serverUri = if ($script:currentServer.ReportServerUrl) { $script:currentServer.ReportServerUrl } else { $script:currentServer.ReportServerUri }
            $successCount = 0
            $failCount = 0
            $totalOperations = 0
            $errors = @()
            $userResults = @{}  # Track results per user
            $skippedRoles = @()  # Track skipped roles
            
            # Initialize user results tracking
            foreach ($user in $userNames) {
                $userResults[$user] = @{ Success = 0; Failed = 0; Reports = @() }
            }
            
            # Process each user for each selected item (report or folder)
            foreach ($userName in $userNames) {
                foreach ($node in $selectedNodes) {
                    if ($node.Tag -and ($node.Tag.Type -eq "Report" -or $node.Tag.Type -eq "Folder")) {
                        $totalOperations++
                        
                        $itemType = $node.Tag.Type
                        $itemDisplayName = if ($node.Tag.Name) { $node.Tag.Name } else { $node.Text }
                        
                        # Determine item path based on type
                        if ($itemType -eq "Folder") {
                            # For folders, use the folder path directly
                            $itemPath = $node.Tag.Path
                            $itemId = $null  # Folders typically don't use ID-based endpoints
                        } else {
                            # For reports, use the original Path + Name instead of FullPath to avoid duplicates
                            if ($node.Tag.Path -and $node.Tag.Path -ne "/") {
                                $itemPath = if ($node.Tag.Path.EndsWith("/")) {
                                    "$($node.Tag.Path)$($node.Tag.Name)"
                                } else {
                                    "$($node.Tag.Path)/$($node.Tag.Name)"
                                }
                            } else {
                                $itemPath = "/$($node.Tag.Name)"
                            }
                            $itemId = $node.Tag.Id  # Store ItemId for reports
                        }
                        
                        $lblStatus.Text = "Setting permissions: $userName → $itemDisplayName... ($totalOperations / $($userNames.Count * $selectedNodes.Count))"
                        [System.Windows.Forms.Application]::DoEvents()
                        
                        Write-Host "`n=== Setting Permissions ===" -ForegroundColor Cyan
                        Write-Host "Type: $itemType" -ForegroundColor White
                        Write-Host "Name: $itemDisplayName" -ForegroundColor White
                        Write-Host "Path: $itemPath" -ForegroundColor White
                        if ($itemId) {
                            Write-Host "Id: $itemId" -ForegroundColor White
                        }
                        Write-Host "User: $userName" -ForegroundColor White
                        Write-Host "Role(s): $($selectedRoles -join ', ')" -ForegroundColor White
                        
                        $result = Set-ItemPolicy -ServerUri $serverUri -ItemPath $itemPath -ItemId $itemId -UserName $userName -Roles $selectedRoles -Credential $script:currentCredential -ItemType $itemType
                        
                        if ($result.Success) {
                            if ($result.SkippedRoles.Count -gt 0) {
                                # Roles were skipped because they already exist
                                $skippedRoles += [PSCustomObject]@{
                                    UserName = $userName
                                    ReportName = $itemDisplayName
                                    ItemType = $itemType
                                    SkippedRoleList = $result.SkippedRoles
                                }
                                $userResults[$userName].Success++
                                $userResults[$userName].Reports += "$itemDisplayName [$itemType] ⚠ (roles already exist)"
                            } else {
                                # Successfully added new roles
                                $successCount++
                                $userResults[$userName].Success++
                                $userResults[$userName].Reports += "$itemDisplayName [$itemType] ✓"
                            }
                            Write-Host "✓ Successfully processed permissions for: $itemDisplayName [$itemType] (User: $userName)" -ForegroundColor Green
                        } else {
                            $failCount++
                            $userResults[$userName].Failed++
                            $errorMsg = "$userName → $itemDisplayName [$itemType]: Failed to set permissions (check console for details)"
                            $errors += $errorMsg
                            $userResults[$userName].Reports += "$itemDisplayName [$itemType] ✗"
                            Write-Host "✗ $errorMsg" -ForegroundColor Red
                        }
                    }
                }
            }
            
            $lblStatus.Text = "Completed: $successCount succeeded, $failCount failed (${userNames.Count} user(s), $($selectedNodes.Count) item(s))"
            $lblStatus.ForeColor = if ($failCount -eq 0) { [System.Drawing.Color]::Green } else { [System.Drawing.Color]::Orange }
            
            # Build detailed summary message
            $message = "Permissions applied:`n• Total operations: $totalOperations`n• Succeeded: $successCount`n• Failed: $failCount`n`n"
            
            if ($userNames.Count -gt 1) {
                $message += "Results by user:`n"
                foreach ($user in $userNames) {
                    $userResult = $userResults[$user]
                    $message += "  • $user`: $($userResult.Success) succeeded, $($userResult.Failed) failed`n"
                }
                $message += "`n"
            }
            
            if ($skippedRoles.Count -gt 0) {
                $message += "Existing Roles Skipped:`n"
                if ($skippedRoles.Count -le 10) {
                    foreach ($skip in $skippedRoles) {
                        $itemTypeLabel = if ($skip.ItemType) { "[$($skip.ItemType)]" } else { "" }
                        $message += "  • $($skip.UserName) → $($skip.ReportName) $itemTypeLabel`: $($skip.SkippedRoleList -join ', ') already exist`n"
                    }
                } else {
                    for ($i = 0; $i -lt 10; $i++) {
                        $skip = $skippedRoles[$i]
                        $itemTypeLabel = if ($skip.ItemType) { "[$($skip.ItemType)]" } else { "" }
                        $message += "  • $($skip.UserName) → $($skip.ReportName) $itemTypeLabel`: $($skip.SkippedRoleList -join ', ') already exist`n"
                    }
                    $message += "  ... and $($skippedRoles.Count - 10) more`n"
                }
                $message += "`n"
            }
            
            if ($errors.Count -gt 0) {
                $message += "Errors:`n"
                if ($errors.Count -le 10) {
                    $message += ($errors -join "`n")
                } else {
                    $message += ($errors[0..9] -join "`n")
                    $message += "`n... and $($errors.Count - 10) more (check console for full details)"
                }
            }
            
            $icon = if ($failCount -eq 0) { [System.Windows.Forms.MessageBoxIcon]::Information } else { [System.Windows.Forms.MessageBoxIcon]::Warning }
            [System.Windows.Forms.MessageBox]::Show($message, "Permission Update Complete", 'OK', $icon) | Out-Null
        }
        catch {
            $lblStatus.Text = "Error: $($_.Exception.Message)"
            $lblStatus.ForeColor = [System.Drawing.Color]::Red
            [System.Windows.Forms.MessageBox]::Show("Failed to apply permissions: $($_.Exception.Message)", "Error", 'OK', 'Error') | Out-Null
        }
        finally {
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
            $btnApply.Enabled = $true
        }
    })
    
    $btnClose.Add_Click({ $form.Close() })
    
    # Rename button click
    $btnRename.Add_Click({
        try {
            # Get selected node (not checked, but highlighted/selected)
            $selectedNode = $tvReports.SelectedNode
            
            if (-not $selectedNode) {
                [System.Windows.Forms.MessageBox]::Show("Please select an item to rename (click on it in the tree view).", "No Item Selected", 'OK', 'Warning') | Out-Null
                return
            }
            
            # Can only rename Reports and Folders, not ServerRoot
            if (-not $selectedNode.Tag -or ($selectedNode.Tag.Type -ne "Report" -and $selectedNode.Tag.Type -ne "Folder")) {
                [System.Windows.Forms.MessageBox]::Show("Please select a report or folder to rename. Server root cannot be renamed.", "Invalid Selection", 'OK', 'Warning') | Out-Null
                return
            }
            
            $itemType = $selectedNode.Tag.Type
            $currentName = if ($selectedNode.Tag.Name) { $selectedNode.Tag.Name } else { $selectedNode.Text }
            
            # Remove file extension from current name for display (user can add it back if needed)
            $currentNameWithoutExt = [System.IO.Path]::GetFileNameWithoutExtension($currentName)
            $extension = [System.IO.Path]::GetExtension($currentName)
            
            # Show input dialog for new name
            Add-Type -AssemblyName Microsoft.VisualBasic
            $newName = [Microsoft.VisualBasic.Interaction]::InputBox(
                "Enter new name for $itemType`:`n`nCurrent name: $currentName`n`nNote: For reports, include file extension (e.g., .pbix or .rdl)",
                "Rename $itemType",
                $currentNameWithoutExt
            )
            
            if ([string]::IsNullOrWhiteSpace($newName)) {
                return  # User cancelled or entered empty name
            }
            
            # Trim whitespace
            $newName = $newName.Trim()
            
            # For reports, ensure extension is included
            if ($itemType -eq "Report" -and -not [string]::IsNullOrWhiteSpace($extension)) {
                # Check if user included extension
                if (-not $newName.EndsWith($extension)) {
                    # Auto-add extension if missing
                    $addExtension = [System.Windows.Forms.MessageBox]::Show(
                        "The new name doesn't include the file extension '$extension'.`n`nDo you want to add it automatically?`n`nNew name will be: $newName$extension",
                        "Add Extension?",
                        [System.Windows.Forms.MessageBoxButtons]::YesNoCancel,
                        [System.Windows.Forms.MessageBoxIcon]::Question
                    )
                    
                    if ($addExtension -eq [System.Windows.Forms.DialogResult]::Cancel) {
                        return
                    } elseif ($addExtension -eq [System.Windows.Forms.DialogResult]::Yes) {
                        $newName = "$newName$extension"
                    }
                }
            }
            
            # Confirm rename
            $confirm = [System.Windows.Forms.MessageBox]::Show(
                "Rename $itemType from:`n  '$currentName'`nto:`n  '$newName'`n`nThis will update the item on the server.",
                "Confirm Rename",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Question
            )
            
            if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) {
                return
            }
            
            # Perform rename
            $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            $btnRename.Enabled = $false
            $lblStatus.Text = "Renaming $itemType..."
            $lblStatus.ForeColor = [System.Drawing.Color]::Blue
            [System.Windows.Forms.Application]::DoEvents()
            
            $serverUri = if ($script:currentServer.ReportServerUrl) { $script:currentServer.ReportServerUrl } else { $script:currentServer.ReportServerUri }
            
            # Get item details
            $itemId = if ($selectedNode.Tag.Id) { $selectedNode.Tag.Id } else { $null }
            $itemPath = if ($itemType -eq "Folder") {
                $selectedNode.Tag.Path
            } else {
                # For reports, build full path
                if ($selectedNode.Tag.Path -and $selectedNode.Tag.Path -ne "/") {
                    if ($selectedNode.Tag.Path.EndsWith("/")) {
                        "$($selectedNode.Tag.Path)$currentName"
                    } else {
                        "$($selectedNode.Tag.Path)/$currentName"
                    }
                } else {
                    "/$currentName"
                }
            }
            
            # Call rename API
            $result = Rename-ReportItem -ServerUri $serverUri -ItemId $itemId -ItemPath $itemPath -NewName $newName -ItemType $itemType -Credential $script:currentCredential
            
            if ($result.Success) {
                $lblStatus.Text = "Successfully renamed $itemType to: $newName"
                $lblStatus.ForeColor = [System.Drawing.Color]::Green
                [System.Windows.Forms.MessageBox]::Show("$itemType renamed successfully!`n`nOld name: $currentName`nNew name: $newName`n`nReloading reports...", "Rename Successful", 'OK', 'Information') | Out-Null
                
                # Reload reports to reflect the change
                $btnLoadReports.PerformClick()
            } else {
                $lblStatus.Text = "Failed to rename $itemType"
                $lblStatus.ForeColor = [System.Drawing.Color]::Red
                [System.Windows.Forms.MessageBox]::Show("Failed to rename $itemType.`n`nError: $($result.Error)`n`nPlease check:`n- You have permission to rename this item`n- The new name is valid`n- No other item exists with the same name in this location", "Rename Failed", 'OK', 'Error') | Out-Null
            }
        }
        catch {
            $lblStatus.Text = "Error renaming item: $($_.Exception.Message)"
            $lblStatus.ForeColor = [System.Drawing.Color]::Red
            [System.Windows.Forms.MessageBox]::Show("Error: $($_.Exception.Message)", "Error", 'OK', 'Error') | Out-Null
        }
        finally {
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
            $btnRename.Enabled = $true
        }
    })
    
    # Tree view selection changed - enable/disable Rename button
    $tvReports.Add_AfterSelect({
        param($source, $e)
        
        $selectedNode = $e.Node
        
        # Enable Rename button only if a Report or Folder is selected (not ServerRoot)
        if ($selectedNode -and $selectedNode.Tag -and ($selectedNode.Tag.Type -eq "Report" -or $selectedNode.Tag.Type -eq "Folder")) {
            $btnRename.Enabled = $true
        } else {
            $btnRename.Enabled = $false
        }
    })
    
    [void]$form.ShowDialog()
}

function Add-SystemIcon {
        param([System.Drawing.Icon]$icon)
        if ($null -eq $icon) {
            # Fallback to Application icon if icon is null
            $icon = [System.Drawing.SystemIcons]::Application
        }
        $bitmap = New-Object System.Drawing.Bitmap(16, 16)
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.Clear([System.Drawing.Color]::Transparent)
        if ($null -ne $icon) {
            $graphics.DrawIcon($icon, 0, 0)
        }
        $graphics.Dispose()
        return $bitmap
    }

function Select-AllVisibleNodes {
            param([System.Windows.Forms.TreeNodeCollection]$Nodes)
            
            foreach ($node in $Nodes) {
                # Check all report and folder nodes
                if ($node.Tag -and ($node.Tag.Type -eq "Report" -or $node.Tag.Type -eq "Folder")) {
                    $node.Checked = $true
                }
                
                # Recursively check child nodes
                if ($node.Nodes.Count -gt 0) {
                    Select-AllVisibleNodes -Nodes $node.Nodes
                }
            }
        }

function Select-ParentsOfCheckedReports {
                    param([System.Windows.Forms.TreeNodeCollection]$Nodes, [string]$ReportType)
                    foreach ($node in $Nodes) {
                        if ($node.Tag -and $node.Tag.Type -eq "Report" -and $node.Checked -and $node.Tag.ReportType -like "*$ReportType*") {
                            Select-ParentFolders -Node $node -SuppressEventsFlag ([ref]$script:suppressCheckEvents)
                        }
                        if ($node.Nodes.Count -gt 0) {
                            Select-ParentsOfCheckedReports -Nodes $node.Nodes -ReportType $ReportType
                        }
                    }
                }

function Select-ParentsOfCheckedReports {
                    param([System.Windows.Forms.TreeNodeCollection]$Nodes, [string]$ReportType)
                    foreach ($node in $Nodes) {
                        if ($node.Tag -and $node.Tag.Type -eq "Report" -and $node.Checked -and $node.Tag.ReportType -like "*$ReportType*") {
                            Select-ParentFolders -Node $node -SuppressEventsFlag ([ref]$script:suppressCheckEvents)
                        }
                        if ($node.Nodes.Count -gt 0) {
                            Select-ParentsOfCheckedReports -Nodes $node.Nodes -ReportType $ReportType
                        }
                    }
                }

function Select-ParentsOfAllCheckedReports {
                    param([System.Windows.Forms.TreeNodeCollection]$Nodes)
                    foreach ($node in $Nodes) {
                        if ($node.Tag -and $node.Tag.Type -eq "Report" -and $node.Checked) {
                            Select-ParentFolders -Node $node -SuppressEventsFlag ([ref]$script:suppressCheckEvents)
                        }
                        if ($node.Nodes.Count -gt 0) {
                            Select-ParentsOfAllCheckedReports -Nodes $node.Nodes
                        }
                    }
                }


# ===================================================================
# EXPORT FUNCTIONS
# ===================================================================
Export-ModuleMember -Function Get-SharedCredential, Get-ADUsersAndGroups, Get-ReportsFromServer, Get-ItemPolicies, Get-ReportUsers, Rename-ReportItem, Set-ItemPolicy, Get-RoleObject, Get-RoleObjects, Update-TreeViewFromReports, Get-SelectedReportNodes, Get-SelectedReportsAndFolders, Set-AllReportNodesChecked, Set-NodesByTypeChecked, Set-AllNodesExpanded, Select-ParentFolders, Close-AllNodes, Set-AllDescendantNodesChecked, Set-AllDescendantNodesCheckedBulk, Search-ReportNodes, Clear-SearchHighlight, Show-ReportPermissionsGUI, Add-SystemIcon, Select-AllVisibleNodes, Select-ParentsOfCheckedReports, Select-ParentsOfCheckedReports, Select-ParentsOfAllCheckedReports
