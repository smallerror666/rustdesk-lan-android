<#
.SYNOPSIS
    Registers the SYSTEM scheduled task that keeps RustDesk ready for one-tap direct connections.

.DESCRIPTION
    Run this once from an elevated PowerShell (normal "Run as administrator" is enough;
    the registered task itself runs as SYSTEM, which RustDesk's CLI requires).
#>
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [string]$TaskName = 'RustDesk-LAN-Sync',
    [string]$RustDeskExe = 'D:\RustDesk\rustdesk.exe',
    [string]$LogFile = '',
    [int]$ProxyPort = 21119,
    [int]$ControlPort = 21120,
    [int]$DirectPort = 21118
)

$ErrorActionPreference = 'Stop'
if (-not $LogFile) { $LogFile = Join-Path $PSScriptRoot 'pc-sync.log' }
$syncScript = Join-Path $PSScriptRoot 'Sync-RustDeskLan.ps1'

function Fail([string]$Message) {
    Write-Host ("ERROR: " + $Message) -ForegroundColor Red
    exit 1
}

if (-not (Test-Path -LiteralPath $syncScript)) { Fail "Missing $syncScript" }
if (-not (Test-Path -LiteralPath $RustDeskExe)) { Fail "Missing $RustDeskExe" }

$taskArguments = "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$syncScript`" -RustDeskExe `"$RustDeskExe`" -LogFile `"$LogFile`" -ProxyPort $ProxyPort -ControlPort $ControlPort -DirectPort $DirectPort"
$taskArgumentsXml = [System.Security.SecurityElement]::Escape($taskArguments)
$startBoundary = (Get-Date).AddMinutes(1).ToString('yyyy-MM-ddTHH:mm:ss')
$networkProfileQuery = '&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"&gt;&lt;Select Path="Microsoft-Windows-NetworkProfile/Operational"&gt;*[System[EventID=10000]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;'

$taskXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Keep RustDesk ready for direct LAN access and push this PC's hotspot IP to the phone's local port-forward daemon.</Description>
  </RegistrationInfo>
  <Triggers>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>$networkProfileQuery</Subscription>
      <Delay>PT5S</Delay>
    </EventTrigger>
    <TimeTrigger>
      <Repetition>
        <Interval>PT1M</Interval>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
      <StartBoundary>$startBoundary</StartBoundary>
      <Enabled>true</Enabled>
    </TimeTrigger>
    <BootTrigger>
      <Enabled>true</Enabled>
      <Delay>PT15S</Delay>
    </BootTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>S-1-5-18</UserId>
      <LogonType>ServiceAccount</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT2M</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>powershell.exe</Command>
      <Arguments>$taskArgumentsXml</Arguments>
    </Exec>
  </Actions>
</Task>
"@

try {
    [xml]$null = $taskXml
} catch {
    Fail ("Generated task XML is invalid: " + $_.Exception.Message)
}

Write-Host "Registering scheduled task '$TaskName' (runs as SYSTEM)..."
try {
    Register-ScheduledTask -TaskName $TaskName -Xml $taskXml -Force | Out-Null
} catch {
    Fail ("Register-ScheduledTask failed: " + $_.Exception.Message)
}

Write-Host "Starting the task once to apply settings and push this PC's IP..."
Start-ScheduledTask -TaskName $TaskName

$deadline = (Get-Date).AddSeconds(30)
do {
    Start-Sleep -Milliseconds 500
    $task = Get-ScheduledTask -TaskName $TaskName
} while ($task.State -eq 'Running' -and (Get-Date) -lt $deadline)

$info = Get-ScheduledTaskInfo -TaskName $TaskName
Write-Host ("Task state: {0}, LastTaskResult: {1}" -f $task.State, $info.LastTaskResult)
Write-Host ''
Write-Host '--- pc-sync.log (tail) ---'
if (Test-Path -LiteralPath $LogFile) {
    Get-Content -LiteralPath $LogFile -Tail 30
} else {
    Write-Host "(no log yet: $LogFile)"
}
Write-Host ''

$serviceConfig = 'C:\Windows\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\config\RustDesk2.toml'
if (Test-Path -LiteralPath $serviceConfig) {
    Write-Host '--- RustDesk service config (options) ---'
    $text = Get-Content -LiteralPath $serviceConfig -Raw
    foreach ($name in @('allow-only-conn-window-open', 'direct-server', 'direct-access-port', 'verification-method', 'custom-rendezvous-server', 'relay-server')) {
        if ($text -match ("(?m)^\s*" + [regex]::Escape($name) + "\s*=\s*'([^']*)'\s*$")) {
            Write-Host ("{0} = {1}" -f $name, $Matches[1])
        } else {
            Write-Host ("{0} = <not set>" -f $name)
        }
    }
    Write-Host ''
}

if ($info.LastTaskResult -ne 0) {
    Write-Host 'The sync task did not finish successfully. See the log above.' -ForegroundColor Yellow
    exit 1
}

Write-Host ("Done. Favorite on the phone: 127.0.0.1:{0}. The task re-runs on network connect, at boot, and every minute." -f $ProxyPort) -ForegroundColor Green
