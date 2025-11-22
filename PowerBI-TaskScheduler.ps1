param(
    [string]$ScriptPath = "",
    [string]$TaskName = "",
    [string]$Arguments = "",
    [switch]$Show
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Data

# ===================================================================
# HELPER FUNCTION: Get Script Directory Dynamically
# ===================================================================
function Get-ScriptDirectory {
    <#
    .SYNOPSIS
    Gets the directory where the current script is located, regardless of where it's run from
    #>
    $scriptPath = $null
    
    # Method 1: Use $PSScriptRoot (PowerShell 3.0+)
    if ($PSScriptRoot) {
        $scriptPath = $PSScriptRoot
    }
    # Method 2: Use $PSCommandPath
    elseif ($PSCommandPath -and $PSCommandPath.Trim().Length -gt 0) {
        $scriptPath = Split-Path -Parent $PSCommandPath
    }
    # Method 3: Use $MyInvocation
    elseif ($MyInvocation.MyCommand.Path) {
        $scriptPath = Split-Path -Parent $MyInvocation.MyCommand.Path
    }
    # Method 4: Fallback to current location
    else {
        $scriptPath = (Get-Location).Path
    }
    
    return $scriptPath
}

# Get script directory for this script
$SCRIPT_DIR = Get-ScriptDirectory

# Set default ScriptPath if not provided
if ([string]::IsNullOrWhiteSpace($ScriptPath)) {
    $defaultScript = Join-Path $SCRIPT_DIR "PowerBI-Backup.ps1"
    if (Test-Path $defaultScript) {
        $ScriptPath = $defaultScript
    } else {
        # If default script doesn't exist, try to find any PowerBI script in the directory
        $pbiScripts = Get-ChildItem -Path $SCRIPT_DIR -Filter "PowerBI-*.ps1" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($pbiScripts) {
            $ScriptPath = $pbiScripts.FullName
        } else {
            Write-Warning "No PowerBI scripts found in script directory: $SCRIPT_DIR"
            $ScriptPath = Join-Path $SCRIPT_DIR "PowerBI-Backup.ps1"
        }
    }
}

function Test-IsAdministrator {
    try {
        $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-TaskExists {
    param([string]$Name)
    try { return $null -ne (Get-ScheduledTask -TaskName $Name -ErrorAction Stop) } catch { return $false }
}

function Register-BackupTask {
    param(
        [string]$Name,
        [datetime]$StartTime,
        [string]$Script,
        [string]$Arguments,
        [ValidateSet('Daily','Weekly','Hourly')][string]$Frequency = 'Daily',
        [System.DayOfWeek[]]$WeekDays,
        [int]$HourlyInterval = 1,
        [switch]$RunAsSystem,
        [switch]$OnlyWhenLoggedOn
    )

    if (-not (Test-Path $Script -PathType Leaf)) { throw "Script not found: $Script" }

    # Automatically add -Background for PBI scripts in scheduled tasks (should run silently)
    $scriptName = [System.IO.Path]::GetFileName($Script)
    $pbiScripts = @("PowerBI-Backup.ps1", "PowerBI-ConnectionStrings.ps1")
    if ($pbiScripts -contains $scriptName) {
        # Ensure -Background is always present (add if not already there)
        if ($Arguments -notmatch '\-Background|\-\-Background') {
            $Arguments = if ([string]::IsNullOrWhiteSpace($Arguments)) { "-Background" } else { "$Arguments -Background".Trim() }
        }
    }

    $psExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $exec = "`"$psExe`" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`" $Arguments".Trim()

    $time = [DateTime]::Today.AddHours($StartTime.Hour).AddMinutes($StartTime.Minute)
    if ($time -lt (Get-Date)) { $time = $time.AddDays(1) }

    if ($RunAsSystem) {
        if (-not (Test-IsAdministrator)) { throw "Administrator rights required to register task as SYSTEM." }
        $st = $time.ToString('HH:mm')
        $scheduleArgs = switch ($Frequency) {
            'Weekly' {
                $dow = ($WeekDays | ForEach-Object { $_.ToString().Substring(0,3).ToUpper() }) -join ','
                @('/SC','WEEKLY','/D',$dow,'/ST',$st)
            }
            'Hourly' {
                $ri = [Math]::Max(1,$HourlyInterval) * 60
                @('/SC','DAILY','/ST',$st,'/RI',"$ri",'/DU','24:00')
            }
            default {
                @('/SC','DAILY','/ST',$st)
            }
        }
        $cmd = @('schtasks','/Create','/F') + $scheduleArgs + @('/TN',$Name,'/TR',$exec,'/RL','HIGHEST','/RU','SYSTEM')
        $p = Start-Process -FilePath $cmd[0] -ArgumentList $cmd[1..($cmd.Count-1)] -WindowStyle Hidden -PassThru -Wait
        if ($p.ExitCode -ne 0) { throw "Failed to create/update task (SYSTEM). ExitCode=$($p.ExitCode)" }
        return
    }

    $action = New-ScheduledTaskAction -Execute $psExe -Argument ("-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`" $Arguments").Trim()
    $trigger = switch ($Frequency) {
        'Weekly' { New-ScheduledTaskTrigger -Weekly -DaysOfWeek $WeekDays -At $time }
        'Hourly' { New-ScheduledTaskTrigger -Daily -At $time -RepetitionInterval (New-TimeSpan -Hours ([Math]::Max(1,$HourlyInterval))) -RepetitionDuration (New-TimeSpan -Days 1) }
        default  { New-ScheduledTaskTrigger -Daily -At $time }
    }

    $runLevel = if (Test-IsAdministrator) { 'Highest' } else { 'Limited' }
    $principal = if ($OnlyWhenLoggedOn) {
        New-ScheduledTaskPrincipal -UserId $env:UserName -LogonType Interactive -RunLevel $runLevel
    } else {
        New-ScheduledTaskPrincipal -UserId $env:UserName -LogonType S4U -RunLevel $runLevel
    }

    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $task = New-ScheduledTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings

    # Suppress error output temporarily
    $oldErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Stop'
    
    try {
        # Use -Force so this call works for both create and update
        # Suppress error output to handle it gracefully
        Register-ScheduledTask -TaskName $Name -InputObject $task -Force -ErrorAction Stop 2>&1 | Out-Null
    } catch {
        $ErrorActionPreference = $oldErrorAction
        # Get the actual error message
        $errorMsg = if ($_.Exception.Message) { $_.Exception.Message } else { $_.ToString() }
        $isAccessDenied = $errorMsg -match 'Access is denied|0x80070005|PermissionDenied|HRESULT 0x80070005'
        
        # If S4U (passwordless) registration is not permitted for this user,
        # fall back to prompting for credentials and storing the password.
        if (-not $OnlyWhenLoggedOn -and $isAccessDenied) {
            Write-Host "`n⚠ Passwordless task registration failed. Password required to create scheduled task." -ForegroundColor Yellow
            Write-Host "Please enter your Windows password to register the scheduled task." -ForegroundColor Cyan
            $cred = Get-Credential -Message "Enter the password for $env:UserName to register the task" -UserName $env:UserName
            if ($null -eq $cred) { 
                throw "Task registration cancelled - password required to create scheduled task."
            }

            try {
                $principal = New-ScheduledTaskPrincipal -UserId $cred.UserName -LogonType Password -RunLevel Highest
                $task = New-ScheduledTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings
                Register-ScheduledTask -TaskName $Name -InputObject $task -User $cred.UserName -Password ($cred.GetNetworkCredential().Password) -Force | Out-Null
                Write-Host "✓ Task registered successfully with password authentication." -ForegroundColor Green
            } catch {
                # If Register-ScheduledTask still fails, try schtasks.exe as fallback
                Write-Host "⚠ Register-ScheduledTask failed, trying schtasks.exe as fallback..." -ForegroundColor Yellow
                $st = $time.ToString('HH:mm')
                $scheduleArgs = switch ($Frequency) {
                    'Weekly' {
                        $dow = ($WeekDays | ForEach-Object { $_.ToString().Substring(0,3).ToUpper() }) -join ','
                        @('/SC','WEEKLY','/D',$dow,'/ST',$st)
                    }
                    'Hourly' {
                        $ri = [Math]::Max(1,$HourlyInterval) * 60
                        @('/SC','DAILY','/ST',$st,'/RI',"$ri",'/DU','24:00')
                    }
                    default {
                        @('/SC','DAILY','/ST',$st)
                    }
                }
                $cmd = @('schtasks','/Create','/F') + $scheduleArgs + @('/TN',$Name,'/TR',$exec,'/RU',$cred.UserName,'/RP',($cred.GetNetworkCredential().Password))
                $p = Start-Process -FilePath $cmd[0] -ArgumentList $cmd[1..($cmd.Count-1)] -WindowStyle Hidden -PassThru -Wait
                if ($p.ExitCode -ne 0) { 
                    throw "Failed to create/update task using schtasks.exe. ExitCode=$($p.ExitCode). You may need to run PowerShell as Administrator."
                }
                Write-Host "✓ Task registered successfully using schtasks.exe." -ForegroundColor Green
            }
        } elseif ($OnlyWhenLoggedOn -and $isAccessDenied) {
            # For "OnlyWhenLoggedOn" tasks, try with password if access denied
            Write-Host "`n⚠ Task registration failed. Password may be required." -ForegroundColor Yellow
            $cred = Get-Credential -Message "Enter the password for $env:UserName to register the task (or cancel to try as Administrator)" -UserName $env:UserName
            if ($null -ne $cred) {
                try {
                    $principal = New-ScheduledTaskPrincipal -UserId $cred.UserName -LogonType Password -RunLevel $runLevel
                    $task = New-ScheduledTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings
                    Register-ScheduledTask -TaskName $Name -InputObject $task -User $cred.UserName -Password ($cred.GetNetworkCredential().Password) -Force | Out-Null
                    Write-Host "✓ Task registered successfully with password authentication." -ForegroundColor Green
                } catch {
                    throw "Failed to register task: $($_.Exception.Message). Try running PowerShell as Administrator."
                }
            } else {
                throw "Task registration requires administrator privileges or a password. Please run PowerShell as Administrator or provide a password."
            }
        } else {
            # For other errors, provide helpful message
            if ($isAccessDenied) {
                throw "Access denied. You may need to run PowerShell as Administrator to create scheduled tasks. Error: $errorMsg"
            } else {
                throw "Failed to register scheduled task: $errorMsg"
            }
        }
    } finally {
        # Restore error action preference
        if ($oldErrorAction) {
            $ErrorActionPreference = $oldErrorAction
        }
    }
}

function Unregister-BackupTask {
    param([string]$Name)
    if (Get-TaskExists -Name $Name) {
        try {
            Unregister-ScheduledTask -TaskName $Name -Confirm:$false -ErrorAction Stop | Out-Null
        } catch {
            # If unregister fails due to permissions, try schtasks.exe
            $errorMsg = if ($_.Exception.Message) { $_.Exception.Message } else { $_.ToString() }
            if ($errorMsg -match 'Access is denied|0x80070005|PermissionDenied') {
                Write-Host "⚠ Unregister-ScheduledTask failed, trying schtasks.exe..." -ForegroundColor Yellow
                $cmd = @('schtasks','/Delete','/TN',$Name,'/F')
                $p = Start-Process -FilePath $cmd[0] -ArgumentList $cmd[1..($cmd.Count-1)] -WindowStyle Hidden -PassThru -Wait
                if ($p.ExitCode -ne 0) {
                    Write-Host "⚠ Could not delete existing task. It may not exist or you may need administrator rights." -ForegroundColor Yellow
                }
            } else {
                Write-Host "⚠ Could not delete existing task: $errorMsg" -ForegroundColor Yellow
            }
        }
    }
}

function Start-BackupNow {
    param([string]$Script,[string]$Arguments)
    if (-not (Test-Path $Script -PathType Leaf)) { throw "Script not found: $Script" }
    Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList ("-NoProfile -ExecutionPolicy Bypass -File `"$Script`" $Arguments").Trim()
}

# GUI
$form = New-Object System.Windows.Forms.Form
$form.Text = "Task Scheduler"
$form.Size = New-Object System.Drawing.Size(630, 408)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.BackColor = [System.Drawing.Color]::WhiteSmoke


$title = New-Object System.Windows.Forms.Label
$title.Text = "Windows Task Scheduler"
$title.Font = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = [System.Drawing.Color]::MidnightBlue
$title.Location = New-Object System.Drawing.Point(0, 15)
$title.Size = New-Object System.Drawing.Size(600, 30)
$title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
$form.Controls.Add($title)

$lblScript = New-Object System.Windows.Forms.Label
$lblScript.Text = "Script Path:"
$lblScript.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$lblScript.Location = New-Object System.Drawing.Point(20, 55)
$lblScript.Size = New-Object System.Drawing.Size(100, 20)
$form.Controls.Add($lblScript)

$tbScript = New-Object System.Windows.Forms.TextBox
$tbScript.Location = New-Object System.Drawing.Point(20, 77)
$tbScript.Size = New-Object System.Drawing.Size(500, 24)
$tbScript.Text = $ScriptPath
$tbScript.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$form.Controls.Add($tbScript)

# Set default task name if not provided
if ([string]::IsNullOrWhiteSpace($TaskName)) {
    $scriptName = [System.IO.Path]::GetFileNameWithoutExtension($ScriptPath)
        if ($scriptName -eq "PowerBI-Backup") {
            $TaskName = "PBI Report Server Backup"
        } elseif ($scriptName -eq "PowerBI-ConnectionStrings") {
            $TaskName = "PBI Connection Strings Extraction"
    } else {
        $TaskName = "$scriptName Task"
    }
}

$btnBrowse = New-Object System.Windows.Forms.Button
$btnBrowse.Text = 'Browse...'
$btnBrowse.Location = New-Object System.Drawing.Point(530, 75)
$btnBrowse.Size = New-Object System.Drawing.Size(80, 26)
$btnBrowse.Font = New-Object System.Drawing.Font('Segoe UI', 8)
$btnBrowse.ForeColor = [System.Drawing.Color]::Black
$btnBrowse.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnBrowse.FlatAppearance.BorderSize = 1
$btnBrowse.FlatAppearance.BorderColor = [System.Drawing.Color]::Black
$form.Controls.Add($btnBrowse)

$lblArgs = New-Object System.Windows.Forms.Label
$lblArgs.Text = "Arguments (optional):"
$lblArgs.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$lblArgs.Location = New-Object System.Drawing.Point(20, 110)
$lblArgs.Size = New-Object System.Drawing.Size(200, 20)
$form.Controls.Add($lblArgs)

$tbArgs = New-Object System.Windows.Forms.TextBox
$tbArgs.Location = New-Object System.Drawing.Point(20, 132)
$tbArgs.Size = New-Object System.Drawing.Size(590, 24)
$tbArgs.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle

# Set default arguments for PBI scripts
$scriptFileName = [System.IO.Path]::GetFileName($ScriptPath)
$pbiScripts = @("PowerBI-Backup.ps1", "PowerBI-ConnectionStrings.ps1")
if ($pbiScripts -contains $scriptFileName) {
    # If arguments are empty or don't contain -Background, set default to -Background
    if ([string]::IsNullOrWhiteSpace($Arguments)) {
        $tbArgs.Text = "-Background"
    } elseif ($Arguments -notmatch '\-Background|\-\-Background') {
        $tbArgs.Text = "$Arguments -Background".Trim()
    } else {
        $tbArgs.Text = $Arguments
    }
} else {
    $tbArgs.Text = $Arguments
}

$form.Controls.Add($tbArgs)

$lblTime = New-Object System.Windows.Forms.Label
$lblTime.Text = "Run daily at:"
$lblTime.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$lblTime.Location = New-Object System.Drawing.Point(20, 168)
$lblTime.Size = New-Object System.Drawing.Size(100, 25)
$form.Controls.Add($lblTime)

$dtTime = New-Object System.Windows.Forms.DateTimePicker
$dtTime.Format = [System.Windows.Forms.DateTimePickerFormat]::Time
$dtTime.ShowUpDown = $true
$dtTime.Location = New-Object System.Drawing.Point(120, 168)
$dtTime.Size = New-Object System.Drawing.Size(100, 25)
$dtTime.Value = (Get-Date).Date.AddHours(((Get-Date).Hour + 1) % 24)
$form.Controls.Add($dtTime)

# Frequency controls
$lblFreq = New-Object System.Windows.Forms.Label
$lblFreq.Text = 'Frequency:'
$lblFreq.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$lblFreq.Location = New-Object System.Drawing.Point(240, 168)
$lblFreq.Size = New-Object System.Drawing.Size(90, 20)
$form.Controls.Add($lblFreq)

$cbFreq = New-Object System.Windows.Forms.ComboBox
$cbFreq.DropDownStyle = 'DropDownList'
$cbFreq.Items.AddRange(@('Daily','Weekly','Hourly'))
$cbFreq.SelectedIndex = 0
$cbFreq.Location = New-Object System.Drawing.Point(330, 168)
$cbFreq.Size = New-Object System.Drawing.Size(80, 25)
$form.Controls.Add($cbFreq)

$lblWeek = New-Object System.Windows.Forms.Label
$lblWeek.Text = 'Weekday:'
$lblWeek.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$lblWeek.Location = New-Object System.Drawing.Point(420, 168)
$lblWeek.Size = New-Object System.Drawing.Size(80, 20)
$form.Controls.Add($lblWeek)

$cbWeek = New-Object System.Windows.Forms.ComboBox
$cbWeek.DropDownStyle = 'DropDownList'
$cbWeek.Items.AddRange([Enum]::GetNames([System.DayOfWeek]))
$cbWeek.SelectedItem = 'Monday'
$cbWeek.Location = New-Object System.Drawing.Point(510, 168)
$cbWeek.Size = New-Object System.Drawing.Size(80, 25)
$form.Controls.Add($cbWeek)
$lblWeek.Visible = $false
$cbWeek.Visible = $false

$lblHourEvery = New-Object System.Windows.Forms.Label
$lblHourEvery.Text = 'Every (hrs):'
$lblHourEvery.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$lblHourEvery.Location = New-Object System.Drawing.Point(420, 168)
$lblHourEvery.AutoSize = $true
$form.Controls.Add($lblHourEvery)

$numHourEvery = New-Object System.Windows.Forms.NumericUpDown
$numHourEvery.Minimum = 1
$numHourEvery.Maximum = 23
$numHourEvery.Value = 1
$numHourEvery.Location = New-Object System.Drawing.Point(510, 168)
$numHourEvery.Size = New-Object System.Drawing.Size(60, 25)
$form.Controls.Add($numHourEvery)
$lblHourEvery.Visible = $false
$numHourEvery.Visible = $false

$lblTask = New-Object System.Windows.Forms.Label
$lblTask.Text = "Task Name:"
$lblTask.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$lblTask.Location = New-Object System.Drawing.Point(20, 230)
$lblTask.Size = New-Object System.Drawing.Size(90, 20)
$form.Controls.Add($lblTask)

$tbTask = New-Object System.Windows.Forms.TextBox
$tbTask.Location = New-Object System.Drawing.Point(110, 228)
$tbTask.Size = New-Object System.Drawing.Size(500, 24)
$tbTask.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
$tbTask.Text = $TaskName
$form.Controls.Add($tbTask)

# Auto-update task name and arguments when script path changes
$tbScript.Add_TextChanged({
    $scriptName = [System.IO.Path]::GetFileNameWithoutExtension($tbScript.Text)
    $scriptFileName = [System.IO.Path]::GetFileName($tbScript.Text)
    
    # Auto-update task name if it's a default/auto-generated name
    $currentTaskName = $tbTask.Text.Trim()
    if ($currentTaskName -eq "PBI Report Server Backup" -or 
        $currentTaskName -eq "ConnectionString" -or 
        $currentTaskName -eq "PBI Connection Strings Extraction" -or 
        ($currentTaskName -match "^.*Task$" -and $currentTaskName.Length -lt 50)) {
        if ($scriptName -eq "PowerBI-Backup") {
            $tbTask.Text = "PBI Report Server Backup"
        } elseif ($scriptName -eq "PowerBI-ConnectionStrings") {
            $tbTask.Text = "PBI Connection Strings Extraction"
        } else {
            $tbTask.Text = "$scriptName Task"
        }
    }
    
    # Auto-set arguments to -Background for PBI scripts if arguments field is empty
    $pbiScripts = @("PowerBI-Backup.ps1", "PowerBI-ConnectionStrings.ps1")
    if ($pbiScripts -contains $scriptFileName) {
        $currentArgs = $tbArgs.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($currentArgs)) {
            # Set to -Background by default
            $tbArgs.Text = "-Background"
        } elseif ($currentArgs -notmatch '\-Background|\-\-Background') {
            # Add -Background if not already present
            $tbArgs.Text = "$currentArgs -Background".Trim()
        }
    }
})

$cbSystem = New-Object System.Windows.Forms.CheckBox
$cbSystem.Text = "Run as SYSTEM (requires admin)"
$cbSystem.Font = New-Object System.Drawing.Font('Segoe UI', 8)
$cbSystem.Location = New-Object System.Drawing.Point(20, 260)
$cbSystem.Size = New-Object System.Drawing.Size(260, 22)
$form.Controls.Add($cbSystem)

$cbLoggedOn = New-Object System.Windows.Forms.CheckBox
$cbLoggedOn.Text = "Run only when user is logged on (no password)"
$cbLoggedOn.Font = New-Object System.Drawing.Font('Segoe UI', 8)
$cbLoggedOn.Location = New-Object System.Drawing.Point(290, 260)
$cbLoggedOn.Size = New-Object System.Drawing.Size(320, 22)
$cbLoggedOn.Checked = $true
$form.Controls.Add($cbLoggedOn)

$info = New-Object System.Windows.Forms.Label
$info.Text = "Tip: SYSTEM runs regardless of user sessions. Use Logged on for no-password setup."
$info.Font = New-Object System.Drawing.Font('Segoe UI', 8)
$info.ForeColor = [System.Drawing.Color]::DarkSlateGray
$info.Location = New-Object System.Drawing.Point(20, 287)
$info.Size = New-Object System.Drawing.Size(590, 20)
$form.Controls.Add($info)

$btnCreate = New-Object System.Windows.Forms.Button
$btnCreate.Text = 'Create / Update Task'
$btnCreate.Location = New-Object System.Drawing.Point(20, 315)
$btnCreate.Size = New-Object System.Drawing.Size(150, 32)
$btnCreate.Font = New-Object System.Drawing.Font('Segoe UI', 8)
$btnCreate.BackColor = [System.Drawing.Color]::DodgerBlue
$btnCreate.ForeColor = [System.Drawing.Color]::Black
$btnCreate.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnCreate.FlatAppearance.BorderSize = 1
$btnCreate.FlatAppearance.BorderColor = [System.Drawing.Color]::Black
$form.Controls.Add($btnCreate)

$btnDelete = New-Object System.Windows.Forms.Button
$btnDelete.Text = 'Delete Task'
$btnDelete.Location = New-Object System.Drawing.Point(180, 315)
$btnDelete.Size = New-Object System.Drawing.Size(100, 32)
$btnDelete.Font = New-Object System.Drawing.Font('Segoe UI', 8)
$btnDelete.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnDelete.UseVisualStyleBackColor = $false
$btnDelete.BackColor = [System.Drawing.Color]::Red
$btnDelete.ForeColor = [System.Drawing.Color]::Black
$btnDelete.FlatAppearance.BorderSize = 1
$btnDelete.FlatAppearance.BorderColor = [System.Drawing.Color]::Black
$form.Controls.Add($btnDelete)

$btnRun = New-Object System.Windows.Forms.Button
$btnRun.Text = 'Run Now'
$btnRun.Location = New-Object System.Drawing.Point(290, 315)
$btnRun.Size = New-Object System.Drawing.Size(100, 32)
$btnRun.Font = New-Object System.Drawing.Font('Segoe UI', 8)
$btnRun.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnRun.UseVisualStyleBackColor = $false
$btnRun.BackColor = [System.Drawing.Color]::LimeGreen
$btnRun.ForeColor = [System.Drawing.Color]::Black
$btnRun.FlatAppearance.BorderSize = 1
$btnRun.FlatAppearance.BorderColor = [System.Drawing.Color]::Black
$form.Controls.Add($btnRun)

$btnShowTasks = New-Object System.Windows.Forms.Button
$btnShowTasks.Text = 'Show Tasks'
$btnShowTasks.Location = New-Object System.Drawing.Point(400, 315)
$btnShowTasks.Size = New-Object System.Drawing.Size(100, 32)
$btnShowTasks.Font = New-Object System.Drawing.Font('Segoe UI', 8)
$btnShowTasks.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnShowTasks.UseVisualStyleBackColor = $false
$btnShowTasks.BackColor = [System.Drawing.Color]::Gold
$btnShowTasks.ForeColor = [System.Drawing.Color]::Black
$btnShowTasks.FlatAppearance.BorderSize = 1
$btnShowTasks.FlatAppearance.BorderColor = [System.Drawing.Color]::Black
$form.Controls.Add($btnShowTasks)

$btnClose = New-Object System.Windows.Forms.Button
$btnClose.Text = 'Close'
$btnClose.Location = New-Object System.Drawing.Point(510, 315)
$btnClose.Size = New-Object System.Drawing.Size(100, 32)
$btnClose.Font = New-Object System.Drawing.Font('Segoe UI', 8)
$btnClose.ForeColor = [System.Drawing.Color]::Black
$btnClose.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btnClose.FlatAppearance.BorderSize = 1
$btnClose.FlatAppearance.BorderColor = [System.Drawing.Color]::Black
$form.Controls.Add($btnClose)

$btnBrowse.Add_Click({
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Title = 'Select PowerShell script'
    $ofd.Filter = 'PowerShell Scripts (*.ps1)|*.ps1|All files (*.*)|*.*'
    try { $ofd.InitialDirectory = [System.IO.Path]::GetDirectoryName($tbScript.Text) } catch {}
    if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $tbScript.Text = $ofd.FileName }
})

$cbSystem.Add_CheckedChanged({ if ($cbSystem.Checked) { $cbLoggedOn.Checked = $false } })
$cbLoggedOn.Add_CheckedChanged({ if ($cbLoggedOn.Checked) { $cbSystem.Checked = $false } })

# Enable/disable weekly/hourly options based on frequency
$updateFreqUI = {
    switch ($cbFreq.SelectedItem) {
        'Weekly' {
            $cbWeek.Visible = $true; $lblWeek.Visible = $true
            $numHourEvery.Visible = $false; $lblHourEvery.Visible = $false
        }
        'Hourly' {
            $cbWeek.Visible = $false; $lblWeek.Visible = $false
            $numHourEvery.Visible = $true; $lblHourEvery.Visible = $true
        }
        default {
            $cbWeek.Visible = $false; $lblWeek.Visible = $false
            $numHourEvery.Visible = $false; $lblHourEvery.Visible = $false
        }
    }
}
$cbFreq.Add_SelectedIndexChanged($updateFreqUI)
& $updateFreqUI

$btnCreate.Add_Click({
    try {
        $name = $tbTask.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($name)) { throw 'Task Name is required.' }
        $script = $tbScript.Text.Trim()
        $scriptArgs = $tbArgs.Text
        
        # Automatically add -Background for PBI scripts in scheduled tasks
        $scriptName = [System.IO.Path]::GetFileName($script)
        $pbiScripts = @("PowerBI-Backup.ps1", "PowerBI-ConnectionStrings.ps1")
        if ($pbiScripts -contains $scriptName) {
            # Ensure -Background is always present (add if not already there)
            if ($scriptArgs -notmatch '\-Background|\-\-Background') {
                $scriptArgs = if ([string]::IsNullOrWhiteSpace($scriptArgs)) { "-Background" } else { "$scriptArgs -Background".Trim() }
            }
        }
        
        $runAsSystem = $cbSystem.Checked
        $onlyWhenLoggedOn = $cbLoggedOn.Checked
        $freq = [string]$cbFreq.SelectedItem
        $weekDays = @()
        if ($freq -eq 'Weekly') { $weekDays = @([System.DayOfWeek]::$($cbWeek.SelectedItem)) }
        $hourlyInt = if ($freq -eq 'Hourly') { [int]$numHourEvery.Value } else { 1 }

        # Suppress error output and handle it in the function
        $ErrorActionPreference = 'Stop'
        try {
            Register-BackupTask -Name $name -StartTime $dtTime.Value -Script $script -Arguments $scriptArgs -Frequency $freq -WeekDays $weekDays -HourlyInterval $hourlyInt -RunAsSystem:$runAsSystem -OnlyWhenLoggedOn:$onlyWhenLoggedOn
            [System.Windows.Forms.MessageBox]::Show("Task '$name' created/updated successfully.", 'Success', 'OK', 'Information') | Out-Null
        } catch {
            $errorMsg = if ($_.Exception.Message) { $_.Exception.Message } else { $_.ToString() }
            [System.Windows.Forms.MessageBox]::Show("Failed to create/update task: $errorMsg", 'Error', 'OK', 'Error') | Out-Null
        }
        $ErrorActionPreference = 'Continue'
    } catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Error', 'OK', 'Error') | Out-Null
    }
})

$btnDelete.Add_Click({
    try {
        $name = $tbTask.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($name)) { throw 'Task Name is required.' }
        if (Get-TaskExists -Name $name) {
            Unregister-BackupTask -Name $name
            [System.Windows.Forms.MessageBox]::Show("Task '$name' deleted.", 'Deleted', 'OK', 'Information') | Out-Null
        } else {
            [System.Windows.Forms.MessageBox]::Show("Task '$name' not found.", 'Info', 'OK', 'Information') | Out-Null
        }
    } catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Error', 'OK', 'Error') | Out-Null
    }
})

$btnRun.Add_Click({
    try {
        Start-BackupNow -Script $tbScript.Text.Trim() -Arguments $tbArgs.Text
    } catch {
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Error', 'OK', 'Error') | Out-Null
    }
})

$btnShowTasks.Add_Click({
    try {
        $fromCmdlet = @()
        $fromExe = @()
        $cmd = Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue
        if ($null -ne $cmd) {
            $fromCmdlet = Get-ScheduledTask -ErrorAction SilentlyContinue | ForEach-Object {
                $t = $_
                $info = $null
                try { $info = Get-ScheduledTaskInfo -TaskName $t.TaskName -TaskPath $t.TaskPath -ErrorAction SilentlyContinue } catch {}
                # Normalize path: treat empty and \ as root
                $normalizedPath = if ([string]::IsNullOrWhiteSpace($t.TaskPath) -or $t.TaskPath -eq '\') { '\' } else { $t.TaskPath.TrimEnd('\') }
                [PSCustomObject]@{
                    TaskName    = $t.TaskName
                    TaskPath    = $normalizedPath
                    State       = $t.State
                    LastRunTime = if ($info) { $info.LastRunTime } else { $null }
                    NextRunTime = if ($info) { $info.NextRunTime } else { $null }
                }
            }
        }

        $csv = & schtasks.exe /Query /FO CSV /V 2>$null
        if ($LASTEXITCODE -eq 0 -and $csv) {
            try {
                $parsed = $csv | ConvertFrom-Csv
                $fromExe = $parsed | ForEach-Object {
                    $props = $_.psobject.Properties
                    # Try to get the task name using locale-agnostic matching; fall back to second column
                    $taskNameRaw = ($props | Where-Object { $_.Name -match 'Task.*Name' } | Select-Object -First 1).Value
                    if (-not $taskNameRaw) { $taskNameRaw = ($props[1].Value) }

                    $statusVal   = ($props | Where-Object { $_.Name -match 'Status|State' } | Select-Object -First 1).Value
                    $lastRunVal  = ($props | Where-Object { $_.Name -match 'Last.*Run' } | Select-Object -First 1).Value
                    $nextRunVal  = ($props | Where-Object { $_.Name -match 'Next.*Run' } | Select-Object -First 1).Value

                    $taskPath = ''
                    $taskName = $taskNameRaw
                    if ($taskName -and ($taskName -like "*\\*")) {
                        $lastSlash = $taskName.LastIndexOf('\\')
                        if ($lastSlash -ge 0) {
                            $taskPath = $taskName.Substring(0, $lastSlash)
                            $taskName = $taskName.Substring($lastSlash + 1)
                            # Normalize root path: empty or single \ becomes \
                            if ([string]::IsNullOrWhiteSpace($taskPath) -or $taskPath -eq '\') {
                                $taskPath = '\'
                            }
                        }
                    } elseif ($taskName -and $taskName.StartsWith('\')) {
                        # Task name starts with \ but no other slashes - it's a root task
                        $taskName = $taskName.TrimStart('\')
                        $taskPath = '\'
                    }

                    [PSCustomObject]@{
                        TaskName    = $taskName
                        TaskPath    = $taskPath
                        State       = $statusVal
                        LastRunTime = $lastRunVal
                        NextRunTime = $nextRunVal
                    }
                }
            } catch {
                $fromExe = @()
            }
        }

        # Get command line from CSV for faster filtering (no slow Get-ScheduledTask calls per task)
        $taskCommands = @{}
        if ($csv -and $LASTEXITCODE -eq 0) {
            try {
                $parsed = $csv | ConvertFrom-Csv
                foreach ($row in $parsed) {
                    $props = $row.psobject.Properties
                    $taskNameRaw = ($props | Where-Object { $_.Name -match 'Task.*Name' } | Select-Object -First 1).Value
                    if (-not $taskNameRaw) { $taskNameRaw = ($props[1].Value) }
                    
                    # Extract task name and path
                    $taskPath = ''
                    $taskName = $taskNameRaw
                    if ($taskName -and ($taskName -like "*\\*")) {
                        $lastSlash = $taskName.LastIndexOf('\\')
                        if ($lastSlash -ge 0) {
                            $taskPath = $taskName.Substring(0, $lastSlash)
                            $taskName = $taskName.Substring($lastSlash + 1)
                            # Normalize root path: empty or single \ becomes \
                            if ([string]::IsNullOrWhiteSpace($taskPath) -or $taskPath -eq '\') {
                                $taskPath = '\'
                            }
                        }
                    } elseif ($taskName -and $taskName.StartsWith('\')) {
                        # Task name starts with \ but no other slashes - it's a root task
                        $taskName = $taskName.TrimStart('\')
                        $taskPath = '\'
                    }
                    
                    # Get command/action from CSV (faster than Get-ScheduledTask)
                    $commandCol = ($props | Where-Object { $_.Name -match 'Task.*Run|Command|Action' } | Select-Object -First 1)
                    $command = if ($commandCol) { $commandCol.Value } else { "" }
                    
                    $key = "$taskPath|$taskName"
                    if (-not $taskCommands.ContainsKey($key)) {
                        $taskCommands[$key] = $command
                    }
                }
            } catch {
                # If CSV parsing fails, continue without command filtering
            }
        }
        
        # Deduplicate tasks by path and name (paths are already normalized)
        # Keep the task with most complete information (has LastRunTime or NextRunTime)
        # Also add command/arguments to each task
        $allTasks = @($fromCmdlet + $fromExe) | 
            Group-Object TaskPath, TaskName | ForEach-Object {
                $group = $_.Group
                # Prefer task with non-null LastRunTime or NextRunTime, otherwise take first
                $bestTask = $group | Where-Object { $_.LastRunTime -or $_.NextRunTime } | Select-Object -First 1
                if (-not $bestTask) {
                    $bestTask = $group[0]
                }
                
                # Add command/arguments to the task object
                $key = "$($bestTask.TaskPath)|$($bestTask.TaskName)"
                $command = if ($taskCommands.ContainsKey($key)) { $taskCommands[$key] } else { "" }
                
                # Extract just the script path and arguments (remove PowerShell.exe path and common flags)
                $arguments = ""
                if ($command) {
                    # Pattern 1: Match -File "script.ps1" arguments (with quotes around script)
                    if ($command -match '-File\s+"([^"]+\.ps1)"\s*(.*)$') {
                        $scriptPath = $matches[1]
                        $argsPart = $matches[2].Trim()
                        # Remove any trailing quotes and clean up
                        $argsPart = $argsPart -replace '^"|"$', ''
                        # Combine script path and arguments
                        if ([string]::IsNullOrWhiteSpace($argsPart)) {
                            $arguments = "`"$scriptPath`""
                        } else {
                            $arguments = "`"$scriptPath`" $argsPart"
                        }
                    }
                    # Pattern 2: Match -File script.ps1" arguments (no opening quote, but closing quote after .ps1)
                    elseif ($command -match '-File\s+([^"]+\.ps1)"\s*(.*)$') {
                        $scriptPath = $matches[1]
                        $argsPart = $matches[2].Trim()
                        # Remove any trailing quotes
                        $argsPart = $argsPart -replace '^"|"$', ''
                        if ([string]::IsNullOrWhiteSpace($argsPart)) {
                            $arguments = "`"$scriptPath`""
                        } else {
                            $arguments = "`"$scriptPath`" $argsPart"
                        }
                    }
                    # Pattern 3: Match script.ps1" arguments (with quote after .ps1, no -File)
                    elseif ($command -match '([A-Z]:[^"]+\.ps1)"\s*(.*)$') {
                        $scriptPath = $matches[1]
                        $argsPart = $matches[2].Trim()
                        # Remove any trailing quotes
                        $argsPart = $argsPart -replace '^"|"$', ''
                        if ([string]::IsNullOrWhiteSpace($argsPart)) {
                            $arguments = "`"$scriptPath`""
                        } else {
                            $arguments = "`"$scriptPath`" $argsPart"
                        }
                    }
                    # Pattern 4: Just script path without quotes (fallback)
                    elseif ($command -match '([A-Z]:[^"]+\.ps1)\s*(.*)$') {
                        $scriptPath = $matches[1]
                        $argsPart = $matches[2].Trim()
                        if ([string]::IsNullOrWhiteSpace($argsPart)) {
                            $arguments = $scriptPath
                        } else {
                            $arguments = "$scriptPath $argsPart"
                        }
                    }
                    # If no pattern matches, show the command as-is (truncated if too long)
                    else {
                        $arguments = $command
                        if ($arguments.Length -gt 200) {
                            $arguments = $arguments.Substring(0, 200) + "..."
                        }
                    }
                }
                
                # Add Arguments property to the task object
                $bestTask | Add-Member -MemberType NoteProperty -Name "Arguments" -Value $arguments -Force
                $bestTask
            } |
            Sort-Object TaskPath, TaskName

        # Filter to only show tasks related to this tool (PBI scripts) - FAST VERSION
        # Uses CSV command data instead of slow Get-ScheduledTask calls
        $pbiTaskNames = @("PBI Report Server Backup", "ConnectionString", "PBI Connection Strings Extraction")
        $pbiScriptNames = @("PowerBI-Backup.ps1", "PowerBI-ConnectionStrings.ps1", "PowerBI-Backup", "PowerBI-ConnectionStrings")
        
        $tasks = $allTasks | Where-Object {
            $task = $_
            $isPbiTask = $false
            
            # Fast check 1: Check if task name matches known PBI task names
            if ($pbiTaskNames -contains $task.TaskName) {
                $isPbiTask = $true
            }
            
            # Fast check 2: Check if task name contains PBI keywords
            if (-not $isPbiTask -and $task.TaskName -match "PBI|Connection|Backup") {
                $isPbiTask = $true
            }
            
            # Fast check 3: Check command line from CSV (much faster than Get-ScheduledTask)
            if (-not $isPbiTask) {
                $key = "$($task.TaskPath)|$($task.TaskName)"
                if ($taskCommands.ContainsKey($key)) {
                    $command = $taskCommands[$key]
                    foreach ($scriptName in $pbiScriptNames) {
                        if ($command -match [regex]::Escape($scriptName)) {
                            $isPbiTask = $true
                            break
                        }
                    }
                }
            }
            
            return $isPbiTask
        }

        if (-not $tasks -or $tasks.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show('No PBI-related scheduled tasks found. Only tasks created by this tool are displayed.', 'Show Tasks', 'OK', 'Information') | Out-Null
            return
        }

        $listForm = New-Object System.Windows.Forms.Form
        $listForm.Text = 'Scheduled Tasks'
        $listForm.StartPosition = 'CenterParent'
        $listForm.FormBorderStyle = 'FixedDialog'
        $listForm.Size = New-Object System.Drawing.Size(1200, 500)
        $listForm.MaximizeBox = $false

        $grid = New-Object System.Windows.Forms.DataGridView
        $grid.Dock = [System.Windows.Forms.DockStyle]::Fill
        $grid.ReadOnly = $true
        $grid.AutoGenerateColumns = $false
        $grid.AllowUserToAddRows = $false
        $grid.AllowUserToDeleteRows = $false
        # Enable cell selection for copying
        $grid.SelectionMode = [System.Windows.Forms.DataGridViewSelectionMode]::CellSelect
        $grid.MultiSelect = $true
        $grid.ClipboardCopyMode = [System.Windows.Forms.DataGridViewClipboardCopyMode]::EnableWithoutHeaderText
        $grid.AutoSizeColumnsMode = [System.Windows.Forms.DataGridViewAutoSizeColumnsMode]::Fill
        
        # Manually create columns for better control - reordered as requested
        # 1. Task Name
        $colTaskName = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $colTaskName.Name = "TaskName"
        $colTaskName.HeaderText = "Task Name"
        $colTaskName.DataPropertyName = "TaskName"
        $colTaskName.AutoSizeMode = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill
        $grid.Columns.Add($colTaskName) | Out-Null
        
        # 2. Arguments (after Task Name)
        $colArguments = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $colArguments.Name = "Arguments"
        $colArguments.HeaderText = "Command / Arguments"
        $colArguments.DataPropertyName = "Arguments"
        $colArguments.AutoSizeMode = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill
        $colArguments.Width = 400
        $grid.Columns.Add($colArguments) | Out-Null
        
        # 3. Last Run Time
        $colLastRun = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $colLastRun.Name = "LastRunTime"
        $colLastRun.HeaderText = "Last Run Time"
        $colLastRun.DataPropertyName = "LastRunTime"
        $colLastRun.AutoSizeMode = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill
        $grid.Columns.Add($colLastRun) | Out-Null
        
        # 4. Next Run Time
        $colNextRun = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $colNextRun.Name = "NextRunTime"
        $colNextRun.HeaderText = "Next Run Time"
        $colNextRun.DataPropertyName = "NextRunTime"
        $colNextRun.AutoSizeMode = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill
        $grid.Columns.Add($colNextRun) | Out-Null
        
        # 5. State (last column)
        $colState = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $colState.Name = "State"
        $colState.HeaderText = "State"
        $colState.DataPropertyName = "State"
        $colState.AutoSizeMode = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill
        $grid.Columns.Add($colState) | Out-Null
        
        # Convert tasks to DataTable for better binding (Task Path removed, columns reordered)
        $dataTable = New-Object System.Data.DataTable
        $dataTable.Columns.Add("TaskName", [string]) | Out-Null
        $dataTable.Columns.Add("Arguments", [string]) | Out-Null
        $dataTable.Columns.Add("LastRunTime", [string]) | Out-Null
        $dataTable.Columns.Add("NextRunTime", [string]) | Out-Null
        $dataTable.Columns.Add("State", [string]) | Out-Null
        
        foreach ($task in $tasks) {
            $row = $dataTable.NewRow()
            $row["TaskName"] = if ($task.TaskName) { $task.TaskName } else { "" }
            $row["Arguments"] = if ($task.Arguments) { $task.Arguments } else { "" }
            $row["LastRunTime"] = if ($task.LastRunTime) { $task.LastRunTime.ToString() } else { "Never" }
            $row["NextRunTime"] = if ($task.NextRunTime) { $task.NextRunTime.ToString() } else { "N/A" }
            $row["State"] = if ($task.State) { $task.State.ToString() } else { "" }
            $dataTable.Rows.Add($row) | Out-Null
        }
        
        # Add context menu for copying task name
        $contextMenu = New-Object System.Windows.Forms.ContextMenuStrip
        $copyTaskNameItem = New-Object System.Windows.Forms.ToolStripMenuItem
        $copyTaskNameItem.Text = "Copy Task Name"
        $copyTaskNameItem.Add_Click({
            if ($grid.SelectedCells.Count -gt 0) {
                $cell = $grid.SelectedCells[0]
                $row = $grid.Rows[$cell.RowIndex]
                $taskName = $row.Cells["TaskName"].Value
                if ($taskName) {
                    [System.Windows.Forms.Clipboard]::SetText($taskName)
                    [System.Windows.Forms.MessageBox]::Show("Task name copied to clipboard: $taskName", "Copied", 'OK', 'Information') | Out-Null
                }
            }
        })
        $contextMenu.Items.Add($copyTaskNameItem) | Out-Null
        
        $copyArgumentsItem = New-Object System.Windows.Forms.ToolStripMenuItem
        $copyArgumentsItem.Text = "Copy Arguments"
        $copyArgumentsItem.Add_Click({
            if ($grid.SelectedCells.Count -gt 0) {
                $cell = $grid.SelectedCells[0]
                $row = $grid.Rows[$cell.RowIndex]
                $arguments = $row.Cells["Arguments"].Value
                if ($arguments) {
                    [System.Windows.Forms.Clipboard]::SetText($arguments)
                    [System.Windows.Forms.MessageBox]::Show("Arguments copied to clipboard.", "Copied", 'OK', 'Information') | Out-Null
                }
            }
        })
        $contextMenu.Items.Add($copyArgumentsItem) | Out-Null
        
        $grid.ContextMenuStrip = $contextMenu
        
        $grid.DataSource = $dataTable
        $listForm.Controls.Add($grid)

        [void]$listForm.ShowDialog($form)
    } catch {
        $msg = if ($_.Exception -and $($_.Exception.Message)) { $_.Exception.ToString() } else { ($_ | Out-String) }
        [System.Windows.Forms.MessageBox]::Show($msg, 'Error', 'OK', 'Error') | Out-Null
    }
})

$btnClose.Add_Click({ $form.Close() })

if ($Show) { [void]$form.ShowDialog() } else { [void]$form.ShowDialog() }


