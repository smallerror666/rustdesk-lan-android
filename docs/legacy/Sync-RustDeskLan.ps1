<#
.SYNOPSIS
    Keep this PC ready for one-tap RustDesk direct connections and push its current LAN IP to the phone.

.DESCRIPTION
    Runs as SYSTEM from the "RustDesk-LAN-Sync" scheduled task (or manually with -DryRun).
    RustDesk's CLI (--option) only accepts changes when the process token is LOCAL SYSTEM,
    so a normal elevated PowerShell cannot apply these options.

    Every run:
      1. Finds the active IPv4 default gateway and this PC's IP on that interface.
      2. Sets allow-only-conn-window-open=N, direct-server=Y, direct-access-port=21118,
         verification-method=use-permanent-password, and keeps RustDesk's own server
         settings pointed at 127.0.0.1 so no public RustDesk server is contacted.
      3. Pushes "SET <pc-ip>" to the phone's local port-forward daemon at <gateway>:21120
         (TCP first, UDP unicast + broadcast as fallback).
#>
[CmdletBinding()]
param(
    [string]$RustDeskExe = 'D:\RustDesk\rustdesk.exe',
    [int]$ProxyPort = 21119,
    [int]$ControlPort = 21120,
    [int]$DirectPort = 21118,
    [string]$LogFile = '',
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
if (-not $LogFile) { $LogFile = Join-Path $PSScriptRoot 'pc-sync.log' }
$script:RustDeskExe = $RustDeskExe

function Write-Log {
    param([string]$Message)
    $line = ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message)
    try {
        $dir = Split-Path -Parent $LogFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        if ((Test-Path -LiteralPath $LogFile) -and ((Get-Item -LiteralPath $LogFile).Length -gt 524288)) {
            Move-Item -LiteralPath $LogFile -Destination ($LogFile + '.old') -Force
        }
        Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
    } catch {
        # Logging must never break the sync itself.
    }
    Write-Host $line
}

function Test-IsLocalSystem {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ($identity.User.Value -eq 'S-1-5-18')
}

function Get-DefaultGatewayInfo {
    $routes = @(Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        Where-Object { $_.NextHop -and $_.NextHop -ne '0.0.0.0' })

    $items = foreach ($r in $routes) {
        $iface = Get-NetIPInterface -InterfaceIndex $r.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
        $adapter = Get-NetAdapter -InterfaceIndex $r.ifIndex -ErrorAction SilentlyContinue
        $ifMetric = 0
        if ($iface) { $ifMetric = [int]$iface.InterfaceMetric }
        $media = ''
        $alias = ''
        if ($adapter) {
            $media = [string]$adapter.PhysicalMediaType
            $alias = [string]$adapter.Name
        }
        [pscustomobject]@{
            NextHop  = [string]$r.NextHop
            IfIndex  = [int]$r.ifIndex
            Alias    = $alias
            Media    = $media
            IsWifi   = (($media -match '802\.11|Wireless|Wi-Fi') -or ($alias -match 'WLAN|Wi-Fi|无线'))
            Metric   = ([int]$r.RouteMetric + $ifMetric)
            LocalIp  = ''
        }
    }

    $best = $items |
        Sort-Object Metric, @{ Expression = { if ($_.IsWifi) { 0 } else { 1 } } } |
        Select-Object -First 1
    if (-not $best) { return $null }

    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($best.NextHop, [ref]$parsed)) { return $null }
    if ($parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $null }

    try {
        $best.LocalIp = [string](Get-NetIPAddress -InterfaceIndex $best.IfIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -notlike '169.254.*' -and $_.IPAddress -ne '127.0.0.1' } |
            Select-Object -First 1).IPAddress
    } catch { }

    return $best
}

function Invoke-RustDeskCli {
    param([string[]]$CliArgs)
    # Piping through Out-String makes Windows PowerShell wait for this GUI-subsystem binary
    # and capture its stdout reliably.
    $out = (& $script:RustDeskExe @CliArgs 2>$null | Out-String)
    return $out.Trim()
}

function Get-RdOption {
    param([string]$Name)
    $value = Invoke-RustDeskCli -CliArgs @('--option', $Name)
    if ($value -like 'Installation and administrative privileges required!*') {
        throw 'RustDesk rejected --option: this script must run as SYSTEM (LocalSystem), not just as an elevated administrator.'
    }
    return $value
}

function Set-RdOption {
    param([string]$Name, [string]$Value)
    $current = Get-RdOption -Name $Name
    if ($current -eq $Value) {
        Write-Log ("{0} = '{1}' (unchanged)" -f $Name, $Value)
        return
    }
    [void](Invoke-RustDeskCli -CliArgs @('--option', $Name, $Value))
    $now = Get-RdOption -Name $Name
    if ($now -ne $Value) {
        throw ("Failed to set {0}: wanted '{1}', got '{2}'" -f $Name, $Value, $now)
    }
    Write-Log ("{0}: '{1}' -> '{2}'" -f $Name, $current, $Value)
}

function Send-PhoneUpdate {
    param([string]$Gateway, [string]$PcIp, [int]$Port = 21120, [int]$TimeoutMs = 900)
    $payload = [Text.Encoding]::ASCII.GetBytes(("SET {0}`n" -f $PcIp))
    $tcpOk = $false

    # 1) TCP to <gateway>:21120, expecting "OK ...".
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect($Gateway, $Port, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
            $client.EndConnect($iar)
            $stream = $client.GetStream()
            $stream.ReadTimeout = $TimeoutMs
            $stream.WriteTimeout = $TimeoutMs
            $stream.Write($payload, 0, $payload.Length)
            $stream.Flush()
            $buf = New-Object byte[] 128
            $n = $stream.Read($buf, 0, $buf.Length)
            if ($n -gt 0) {
                $reply = [Text.Encoding]::ASCII.GetString($buf, 0, $n).Trim()
                if ($reply -like 'OK*') { $tcpOk = $true }
            }
        }
    } catch {
    } finally {
        $client.Close()
    }

    if ($tcpOk) {
        return [pscustomobject]@{ Tcp = $true; Udp = $false }
    }

    # 2) UDP fallback: unicast to the gateway plus limited broadcast, expecting "OK ...".
    $udpOk = $false
    $udp = New-Object System.Net.Sockets.UdpClient
    try {
        $udp.Client.ReceiveTimeout = $TimeoutMs
        $udp.EnableBroadcast = $true
        foreach ($target in @($Gateway, '255.255.255.255')) {
            try {
                [void]$udp.Send($payload, $payload.Length, $target, $Port)
            } catch {
            }
        }
        $remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
        while ((Get-Date) -lt $deadline) {
            try {
                $replyBytes = $udp.Receive([ref]$remote)
                $reply = [Text.Encoding]::ASCII.GetString($replyBytes).Trim()
                if ($reply -like 'OK*') {
                    $udpOk = $true
                    break
                }
            } catch {
                break
            }
        }
    } catch {
    } finally {
        $udp.Close()
    }

    return [pscustomobject]@{ Tcp = $false; Udp = $udpOk }
}

try {
    Write-Log '--- sync start ---'

    $gw = Get-DefaultGatewayInfo
    if (-not $gw) {
        Write-Log 'no IPv4 default gateway (hotspot not connected); skipping'
        exit 0
    }
    if (-not $gw.LocalIp) {
        Write-Log ('gateway {0} found on {1}, but no local IPv4 address yet; skipping' -f $gw.NextHop, $gw.Alias)
        exit 0
    }
    Write-Log ("gateway={0} pc_ip={1} if={2}" -f $gw.NextHop, $gw.LocalIp, $gw.Alias)

    if (-not (Test-Path -LiteralPath $RustDeskExe)) {
        throw ("RustDesk executable not found: {0}" -f $RustDeskExe)
    }

    if ($DryRun) {
        Write-Log ("DRY-RUN planned: allow-only-conn-window-open=N direct-server=Y direct-access-port={0} push={1}:21118 to {2}:{3} (phone favorite 127.0.0.1:{4})" -f $DirectPort, $gw.LocalIp, $gw.NextHop, $ControlPort, $ProxyPort)
        exit 0
    }

    if (-not (Test-IsLocalSystem)) {
        throw 'Sync-RustDeskLan.ps1 must run as SYSTEM. Use Install-RustDeskLanTask.ps1, which registers and starts the SYSTEM task.'
    }

    $svc = Get-Service -Name 'rustdesk' -ErrorAction SilentlyContinue
    if (-not $svc) {
        throw 'RustDesk service (rustdesk) not found.'
    }
    if ($svc.Status -ne 'Running') {
        Write-Log ("service rustdesk is {0}; starting it" -f $svc.Status)
        Start-Service -Name 'rustdesk'
        Start-Sleep -Seconds 3
    }

    # If IPC is unavailable, --get-id falls back to SYSTEM's own empty config and returns "".
    $id = Invoke-RustDeskCli -CliArgs @('--get-id')
    if ($id -notmatch '^\d{9,10}$') {
        throw ("RustDesk service IPC is not ready (--get-id returned '{0}')." -f $id)
    }
    Write-Log ("rustdesk id={0}" -f $id)

    # Keep RustDesk's own rendezvous/relay settings local-only (no public RustDesk server).
    # custom-rendezvous-server is set last so any change restarts the mediator once.
    Set-RdOption -Name 'allow-only-conn-window-open' -Value 'N'
    Set-RdOption -Name 'direct-server' -Value 'Y'
    Set-RdOption -Name 'direct-access-port' -Value ([string]$DirectPort)
    Set-RdOption -Name 'verification-method' -Value 'use-permanent-password'
    Set-RdOption -Name 'api-server' -Value 'http://127.0.0.1'
    Set-RdOption -Name 'relay-server' -Value '127.0.0.1'
    Set-RdOption -Name 'custom-rendezvous-server' -Value '127.0.0.1'

    $windowGate = Get-RdOption -Name 'allow-only-conn-window-open'
    if ($windowGate -eq 'Y') {
        throw 'allow-only-conn-window-open is still Y after the update.'
    }
    $directOn = Get-RdOption -Name 'direct-server'
    if ($directOn -ne 'Y') {
        throw ("direct-server is '{0}' after the update (expected Y)." -f $directOn)
    }

    # Give the direct listener a moment to bind/rebind before advertising the IP.
    Start-Sleep -Milliseconds 1500

    $push = Send-PhoneUpdate -Gateway $gw.NextHop -PcIp $gw.LocalIp -Port $ControlPort
    Write-Log ("push to phone: tcp={0} udp={1} (target {2}:{3}, favorite 127.0.0.1:{4})" -f $push.Tcp, $push.Udp, $gw.LocalIp, $DirectPort, $ProxyPort)
    if (-not $push.Tcp -and -not $push.Udp) {
        throw ("Cannot push PC IP to the phone daemon at {0}:{1} (TCP and UDP both failed). Check that Termux is running the proxy and that ColorOS allows tethered clients to reach the phone." -f $gw.NextHop, $ControlPort)
    }

    Write-Log '--- sync ok ---'
    exit 0
} catch {
    Write-Log ("ERROR: {0}" -f $_.Exception.Message)
    exit 1
}
