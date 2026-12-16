#Requires -RunAsAdministrator
<#
.SYNOPSIS
    BluFang - Bluetooth Device Renamer & Inspector for Windows 11
.DESCRIPTION
    Rename Bluetooth device friendly names and view nerdy connection stats.
    Named after Harald Bluetooth, the Viking king who united Denmark and Norway
    — just like this tool unites you with your device names.
.NOTES
    Requires Administrator privileges (registry and device-property writes).
    Works with Windows PowerShell 5.1 and PowerShell 7+.
#>

$ErrorActionPreference = 'Stop'

# ─── Lookup Tables ───

$Script:LmpVersionMap = @{
    0  = '1.0b'; 1 = '1.1'; 2 = '1.2'; 3 = '2.0'; 4 = '2.1+EDR'
    5  = '3.0+HS'; 6 = '4.0'; 7 = '4.1'; 8 = '4.2'; 9 = '5.0'
    10 = '5.1'; 11 = '5.2'; 12 = '5.3'; 13 = '5.4'; 14 = '6.0'
}

$Script:ManufacturerMap = @{
    2 = 'Intel'; 10 = 'Qualcomm'; 13 = 'Texas Instruments'; 15 = 'Broadcom'
    18 = 'Ericsson'; 29 = 'Qualcomm Technologies'; 57 = 'Harman'
    69 = 'Plantronics'; 76 = 'Apple'; 78 = 'Nokia'; 85 = 'Realtek'
    89 = 'Nordic Semiconductor'; 117 = 'Samsung'; 148 = 'Logitech'
    224 = 'Google'; 301 = 'Bose'; 343 = 'Sony'; 1046 = 'JBL'
    1177 = 'Jabra'; 1452 = 'Sennheiser'; 1520 = 'Samsung (Harman)'
}

$Script:MajorDeviceClassMap = @{
    0 = 'Miscellaneous'; 1 = 'Computer'; 2 = 'Phone'; 3 = 'LAN/Network'
    4 = 'Audio/Video'; 5 = 'Peripheral'; 6 = 'Imaging'; 7 = 'Wearable'
    8 = 'Toy'; 9 = 'Health'; 31 = 'Uncategorized'
}

$Script:MinorAudioMap = @{
    0 = 'Uncategorized'; 1 = 'Wearable Headset'; 2 = 'Hands-Free AG'
    4 = 'Microphone'; 5 = 'Loudspeaker'; 6 = 'Headphones'
    7 = 'Portable Audio'; 8 = 'Car Audio'; 9 = 'Set-Top Box'
    10 = 'Hi-Fi Audio'; 11 = 'VCR'; 12 = 'Video Camera'
    13 = 'Camcorder'; 14 = 'Video Monitor'; 15 = 'Video Display + Speaker'
}

$Script:MinorPeripheralMap = @{
    0 = 'Uncategorized'; 1 = 'Joystick'; 2 = 'Gamepad'
    3 = 'Remote Control'; 4 = 'Sensing Device'; 5 = 'Digitizer Tablet'
    6 = 'Card Reader'; 7 = 'Digital Pen'; 8 = 'Barcode Scanner'
}

# ─── UI Helpers ───

function Write-Banner {
    Clear-Host
    $banner = @"

    ____  __      ______
   / __ )/ /_  __/ ____/___ _____  ____ _
  / __  / / / / / /_  / __ ``/ __ \/ __ ``/
 / /_/ / / /_/ / __/ / /_/ / / / / /_/ /
/_____/_/\__,_/_/    \__,_/_/ /_/\__, /
                                /____/
"@
    Write-Host $banner -ForegroundColor Cyan
    Write-Host '  Bluetooth Device Renamer & Inspector' -ForegroundColor DarkCyan
    Write-Host "  A VAR$([char]0x00D8) Industries tool" -ForegroundColor DarkGray
    Write-Host "  Named for Harald Bluetooth $([char]0x2014) king, unifier, namer of things" -ForegroundColor DarkGray
    Write-Host ''
}

function Write-Separator {
    param([string]$Char = [char]0x2500, [int]$Width = 70, [ConsoleColor]$Color = 'DarkCyan')
    Write-Host ($Char * $Width) -ForegroundColor $Color
}

function Write-Field {
    param([string]$Label, [string]$Value, [ConsoleColor]$ValueColor = 'White', [int]$LabelWidth = 22)
    $pad = ' ' * [Math]::Max(0, $LabelWidth - $Label.Length)
    Write-Host "  $Label$pad" -ForegroundColor Gray -NoNewline
    Write-Host $Value -ForegroundColor $ValueColor
}

function Write-SectionHeader {
    param([string]$Title)
    Write-Host ''
    Write-Host "  $([char]0x25B6) $Title" -ForegroundColor Magenta
    Write-Host "  $([string]([char]0x2500) * 40)" -ForegroundColor DarkMagenta
}

function Format-MacAddress {
    param([string]$Mac)
    if ($Mac.Length -eq 12) {
        return ($Mac -replace '(.{2})', '$1:').TrimEnd(':').ToUpper()
    }
    return $Mac.ToUpper()
}

function Format-FileTime {
    param([byte[]]$Bytes)
    if (-not $Bytes -or $Bytes.Length -lt 8) { return $null }
    $ft = [BitConverter]::ToInt64($Bytes, 0)
    if ($ft -le 0) { return $null }
    try { return [DateTime]::FromFileTimeUtc($ft).ToLocalTime() }
    catch { return $null }
}

function Format-TimeAgo {
    param([DateTime]$Time)
    $span = (Get-Date) - $Time
    if ($span.TotalMinutes -lt 1)  { return 'just now' }
    if ($span.TotalMinutes -lt 60) { return "$([int]$span.TotalMinutes)m ago" }
    if ($span.TotalHours -lt 24)   { return "$([int]$span.TotalHours)h ago" }
    if ($span.TotalDays -lt 30)    { return "$([int]$span.TotalDays)d ago" }
    return $Time.ToString('yyyy-MM-dd')
}

function Get-BatteryBar {
    param([int]$Percent)
    $filled = [Math]::Round($Percent / 10)
    $empty  = 10 - $filled
    $bar    = ([char]0x2588).ToString() * $filled + ([char]0x2591).ToString() * $empty
    $color  = if ($Percent -le 20) { 'Red' } elseif ($Percent -le 50) { 'Yellow' } else { 'Green' }
    return @{ Bar = $bar; Color = $color; Text = "$Percent%" }
}

# ─── Device Discovery ───

function Get-BTHPORTDevices {
    $basePath = 'HKLM:\SYSTEM\CurrentControlSet\Services\BTHPORT\Parameters\Devices'
    if (-not (Test-Path $basePath)) { return @() }

    $devices = @()
    foreach ($key in Get-ChildItem $basePath -ErrorAction SilentlyContinue) {
        $mac = $key.PSChildName.ToUpper()
        $props = Get-ItemProperty -Path $key.PSPath -ErrorAction SilentlyContinue
        if (-not $props) { continue }

        # Decode Name (REG_BINARY, UTF-8 null-terminated)
        $originalName = ''
        if ($props.PSObject.Properties['Name'] -and $props.Name -is [byte[]]) {
            $nameBytes = $props.Name
            $len = [Array]::IndexOf($nameBytes, [byte]0)
            if ($len -lt 0) { $len = $nameBytes.Length }
            if ($len -gt 0) { $originalName = [System.Text.Encoding]::UTF8.GetString($nameBytes, 0, $len) }
        }

        # Decode FriendlyName override
        $customName = ''
        if ($props.PSObject.Properties['FriendlyName'] -and $props.FriendlyName -is [byte[]]) {
            $fnBytes = $props.FriendlyName
            $len = [Array]::IndexOf($fnBytes, [byte]0)
            if ($len -lt 0) { $len = $fnBytes.Length }
            if ($len -gt 0) { $customName = [System.Text.Encoding]::UTF8.GetString($fnBytes, 0, $len) }
        }

        # LEName (indicates BLE support)
        $leName = ''
        if ($props.PSObject.Properties['LEName'] -and $props.LEName -is [byte[]]) {
            $leBytes = $props.LEName
            $len = [Array]::IndexOf($leBytes, [byte]0)
            if ($len -lt 0) { $len = $leBytes.Length }
            if ($len -gt 0) { $leName = [System.Text.Encoding]::UTF8.GetString($leBytes, 0, $len) }
        }

        # Timestamps
        $lastSeen = $null
        if ($props.PSObject.Properties['LastSeen'] -and $props.LastSeen -is [byte[]]) {
            $lastSeen = Format-FileTime $props.LastSeen
        }
        $lastConnected = $null
        if ($props.PSObject.Properties['LastConnected'] -and $props.LastConnected -is [byte[]]) {
            $lastConnected = Format-FileTime $props.LastConnected
        }

        $devices += [PSCustomObject]@{
            Mac             = $mac
            OriginalName    = $originalName
            CustomName      = $customName
            DisplayName     = if ($customName) { $customName } else { $originalName }
            LEName          = $leName
            HasBLE          = [bool]$leName -or ($props.PSObject.Properties['LEAddressType'] -ne $null)
            ManufacturerId  = if ($props.PSObject.Properties['ManufacturerId']) { $props.ManufacturerId } else { $null }
            LmpVersion      = if ($props.PSObject.Properties['LmpVersion']) { $props.LmpVersion } else { $null }
            LmpSubversion   = if ($props.PSObject.Properties['LmpSubversion']) { $props.LmpSubversion } else { $null }
            COD             = if ($props.PSObject.Properties['COD']) { $props.COD } else { $null }
            LEAppearance    = if ($props.PSObject.Properties['LEAppearance']) { $props.LEAppearance } else { $null }
            LEAddressType   = if ($props.PSObject.Properties['LEAddressType']) { $props.LEAddressType } else { $null }
            VID             = if ($props.PSObject.Properties['VID']) { $props.VID } else { $null }
            PID             = if ($props.PSObject.Properties['PID']) { $props.PID } else { $null }
            LastSeen        = $lastSeen
            LastConnected   = $lastConnected
            RegistryPath    = $key.PSPath
        }
    }
    return $devices
}

function Get-PnPBluetoothDevices {
    $pnpDevices = @()

    $allBT = Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -match '^BTHENUM\\DEV_|^BTHLE\\DEV_' }

    foreach ($dev in $allBT) {
        $instId = $dev.InstanceId

        # Extract MAC from InstanceId
        $mac = ''
        if ($instId -match 'DEV_([0-9A-Fa-f]{12})') {
            $mac = $Matches[1].ToUpper()
        }
        if (-not $mac) { continue }

        # Get extended properties
        $allProps = Get-PnpDeviceProperty -InstanceId $instId -ErrorAction SilentlyContinue

        $friendlyName = ($allProps | Where-Object KeyName -eq 'DEVPKEY_Device_FriendlyName').Data
        $category     = ($allProps | Where-Object KeyName -eq 'DEVPKEY_DeviceContainer_Category').Data
        $containerId  = ($allProps | Where-Object KeyName -eq 'DEVPKEY_Device_ContainerId').Data

        # Battery
        $batteryProp  = $allProps | Where-Object KeyName -eq '{104EA319-6EE2-4701-BD47-8DDBF425BBE5} 2'
        $chargingProp = $allProps | Where-Object KeyName -eq '{104EA319-6EE2-4701-BD47-8DDBF425BBE5} 3'
        $batteryLevel = if ($batteryProp -and $batteryProp.Type -ne 'Empty') { $batteryProp.Data } else { $null }
        $isCharging   = if ($chargingProp -and $chargingProp.Type -ne 'Empty') { $chargingProp.Data } else { $null }

        # Formatted MAC
        $fmtMacProp = $allProps | Where-Object KeyName -eq '{A35996AB-11CF-4935-8B61-A6761081ECDF} 12'
        $formattedMac = if ($fmtMacProp -and $fmtMacProp.Type -ne 'Empty') { $fmtMacProp.Data } else { $null }

        $isBLE = $instId -match '^BTHLE\\'

        $pnpDevices += [PSCustomObject]@{
            InstanceId   = $instId
            Mac          = $mac
            FriendlyName = $friendlyName
            Category     = if ($category -is [string[]]) { $category -join ', ' } elseif ($category) { "$category" } else { '' }
            ContainerId  = $containerId
            BatteryLevel = $batteryLevel
            IsCharging   = $isCharging
            FormattedMac = $formattedMac
            IsBLE        = $isBLE
            Status       = $dev.Status
            PnPStatus    = $dev.Status
        }
    }
    return $pnpDevices
}

function Merge-DeviceLists {
    param($BTHPORTDevices, $PnPDevices)

    $merged = @()
    $pnpByMac = @{}

    # Group PnP entries by MAC, dedup by ContainerId
    foreach ($p in $PnPDevices) {
        if (-not $pnpByMac.ContainsKey($p.Mac)) {
            $pnpByMac[$p.Mac] = @()
        }
        $pnpByMac[$p.Mac] += $p
    }

    foreach ($bt in $BTHPORTDevices) {
        $pnpEntries = @()
        if ($pnpByMac.ContainsKey($bt.Mac)) {
            $pnpEntries = @($pnpByMac[$bt.Mac])
        }

        # Pick best PnP entry for display data (prefer one with battery or category)
        $bestPnp = $null
        $allInstanceIds = @()
        if ($pnpEntries.Count -gt 0) {
            $bestPnp = $pnpEntries | Sort-Object { if ($_.BatteryLevel -ne $null) { 0 } else { 1 } } | Select-Object -First 1
            $allInstanceIds = @($pnpEntries | ForEach-Object { $_.InstanceId })
        }

        $category = ''
        if ($bestPnp -and $bestPnp.Category) { $category = $bestPnp.Category }

        $deviceType = Get-DeviceType -COD $bt.COD -Category $category -LEAppearance $bt.LEAppearance

        $merged += [PSCustomObject]@{
            Mac              = $bt.Mac
            DisplayName      = $bt.DisplayName
            OriginalName     = $bt.OriginalName
            CustomName       = $bt.CustomName
            IsRenamed        = [bool]$bt.CustomName
            DeviceType       = $deviceType
            Category         = $category
            ManufacturerId   = $bt.ManufacturerId
            Manufacturer     = if ($bt.ManufacturerId -and $Script:ManufacturerMap.ContainsKey([int]$bt.ManufacturerId)) { $Script:ManufacturerMap[[int]$bt.ManufacturerId] } else { $null }
            LmpVersion       = $bt.LmpVersion
            BluetoothVersion = if ($bt.LmpVersion -ne $null -and $Script:LmpVersionMap.ContainsKey([int]$bt.LmpVersion)) { $Script:LmpVersionMap[[int]$bt.LmpVersion] } else { $null }
            LmpSubversion    = $bt.LmpSubversion
            COD              = $bt.COD
            LEAppearance     = $bt.LEAppearance
            LEAddressType    = $bt.LEAddressType
            HasBLE           = $bt.HasBLE
            VID              = $bt.VID
            PID              = $bt.PID
            LastSeen         = $bt.LastSeen
            LastConnected    = $bt.LastConnected
            BatteryLevel     = if ($bestPnp) { $bestPnp.BatteryLevel } else { $null }
            IsCharging       = if ($bestPnp) { $bestPnp.IsCharging } else { $null }
            ConnectionStatus = 'Unknown'
            RSSI             = $null
            InPnP            = ($pnpEntries.Count -gt 0)
            AllInstanceIds   = $allInstanceIds
            RegistryPath     = $bt.RegistryPath
        }
    }
    return $merged
}

# ─── Device Type Classification ───

function Get-DeviceType {
    param($COD, [string]$Category, $LEAppearance)

    # Priority 1: PnP category
    if ($Category) {
        $cat = $Category.Split('.') | Select-Object -Last 1
        $catMap = @{
            'Headset' = 'Headset'; 'Headphones' = 'Headphones'; 'Speaker' = 'Speaker'
            'Keyboard' = 'Keyboard'; 'Mouse' = 'Mouse'; 'Gamepad' = 'Gamepad'
            'Phone' = 'Phone'; 'Computer' = 'Computer'; 'Laptop' = 'Laptop'
            'Printer' = 'Printer'; 'Camera' = 'Camera'; 'Watch' = 'Smartwatch'
            'Microphone' = 'Microphone'
        }
        foreach ($k in $catMap.Keys) {
            if ($cat -match $k) { return $catMap[$k] }
        }
        if ($Category -match 'Multimedia|Audio') { return 'Audio Device' }
        if ($Category -match 'Input') { return 'Input Device' }
    }

    # Priority 2: COD
    if ($COD) {
        $major = ($COD -shr 8) -band 0x1F
        $minor = ($COD -shr 2) -band 0x3F

        if ($major -eq 4) {
            if ($Script:MinorAudioMap.ContainsKey([int]$minor)) { return $Script:MinorAudioMap[[int]$minor] }
            return 'Audio Device'
        }
        if ($major -eq 5) {
            # Peripheral — check feel bits
            $feel = ($minor -shr 4) -band 0x03
            $sub  = $minor -band 0x0F
            if ($feel -eq 1) { return 'Keyboard' }
            if ($feel -eq 2) { return 'Mouse/Pointing' }
            if ($feel -eq 3) { return 'Combo Keyboard/Mouse' }
            if ($Script:MinorPeripheralMap.ContainsKey([int]$sub)) { return $Script:MinorPeripheralMap[[int]$sub] }
            return 'Peripheral'
        }
        if ($Script:MajorDeviceClassMap.ContainsKey([int]$major)) { return $Script:MajorDeviceClassMap[[int]$major] }
    }

    # Priority 3: BLE Appearance
    if ($LEAppearance) {
        $appCat = ($LEAppearance -shr 6) -band 0x3FF
        $appMap = @{
            1 = 'Phone'; 2 = 'Computer'; 3 = 'Watch'; 4 = 'Clock'
            5 = 'Display'; 15 = 'HID Device'; 17 = 'Running Sensor'
            18 = 'Cycling Sensor'; 49 = 'Pulse Oximeter'; 50 = 'Weight Scale'
        }
        if ($appMap.ContainsKey([int]$appCat)) { return $appMap[[int]$appCat] }
    }

    return 'Bluetooth Device'
}

# ─── Connection Status (WinRT via STA Runspace) ───

function Update-ConnectionStatus {
    param([PSCustomObject[]]$Devices)

    # Build list of MAC addresses as UInt64
    $macList = @()
    foreach ($d in $Devices) {
        $macList += @{ Mac = $d.Mac; HasBLE = $d.HasBLE }
    }

    $scriptBlock = {
        param($macList)
        $results = @{}

        # Load WinRT types
        try {
            [void][Windows.Devices.Bluetooth.BluetoothDevice, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
            [void][Windows.Devices.Bluetooth.BluetoothLEDevice, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
        } catch {
            # WinRT types may already be loaded or unavailable
        }

        # Helper to await WinRT async
        Add-Type -TypeDefinition @"
using System;
using System.Threading;
using Windows.Foundation;
public static class WinRTAwait {
    public static T Await<T>(IAsyncOperation<T> op) {
        var evt = new ManualResetEvent(false);
        op.Completed = delegate { evt.Set(); };
        if (op.Status == AsyncStatus.Started) { evt.WaitOne(3000); }
        if (op.Status == AsyncStatus.Completed) { return op.GetResults(); }
        return default(T);
    }
}
"@ -ReferencedAssemblies @(
            'System.Runtime.WindowsRuntime',
            [Windows.Devices.Bluetooth.BluetoothDevice].Assembly.Location
        ) -ErrorAction SilentlyContinue

        foreach ($entry in $macList) {
            $mac = $entry.Mac
            $macUInt64 = [Convert]::ToUInt64($mac, 16)
            $status = 'Unknown'

            try {
                if ($entry.HasBLE) {
                    $op = [Windows.Devices.Bluetooth.BluetoothLEDevice]::FromBluetoothAddressAsync($macUInt64)
                    $dev = [WinRTAwait]::Await($op)
                } else {
                    $op = [Windows.Devices.Bluetooth.BluetoothDevice]::FromBluetoothAddressAsync($macUInt64)
                    $dev = [WinRTAwait]::Await($op)
                }
                if ($dev) {
                    $status = $dev.ConnectionStatus.ToString()
                    $dev.Dispose()
                }
            } catch {
                $status = 'Unknown'
            }
            $results[$mac] = $status
        }
        return $results
    }

    # Run in STA runspace for WinRT compatibility
    try {
        $runspace = [RunspaceFactory]::CreateRunspace()
        $runspace.ApartmentState = 'STA'
        $runspace.ThreadOptions = 'ReuseThread'
        $runspace.Open()

        $ps = [PowerShell]::Create()
        $ps.Runspace = $runspace
        [void]$ps.AddScript($scriptBlock)
        [void]$ps.AddArgument($macList)

        $statusMap = $ps.Invoke()

        if ($ps.HadErrors) {
            foreach ($e in $ps.Streams.Error) { Write-Verbose "WinRT error: $e" }
        }

        $ps.Dispose()
        $runspace.Close()
        $runspace.Dispose()

        if ($statusMap -and $statusMap -is [hashtable]) {
            foreach ($d in $Devices) {
                if ($statusMap.ContainsKey($d.Mac)) {
                    $d.ConnectionStatus = $statusMap[$d.Mac]
                }
            }
        }
    } catch {
        Write-Verbose "WinRT connection check unavailable: $_"
        # Fall back to PnP status
    }

    return $Devices
}

# ─── RSSI Scanner (BLE only, on-demand) ───

function Get-BLERSSI {
    param([string]$TargetMac, [int]$ScanSeconds = 4)

    $scriptBlock = {
        param($targetMac, $scanSec)

        try {
            [void][Windows.Devices.Bluetooth.Advertisement.BluetoothLEAdvertisementWatcher, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
        } catch {}

        $rssiValues = [System.Collections.ArrayList]::new()
        $target = $targetMac.ToUpper() -replace ':', ''

        $watcher = [Windows.Devices.Bluetooth.Advertisement.BluetoothLEAdvertisementWatcher]::new()
        $watcher.ScanningMode = [Windows.Devices.Bluetooth.Advertisement.BluetoothLEScanningMode]::Active

        $handler = Register-ObjectEvent -InputObject $watcher -EventName Received -Action {
            $args_ = $Event.SourceEventArgs
            $advMac = $args_.BluetoothAddress.ToString('X12')
            if ($advMac -eq $target) {
                [void]$rssiValues.Add($args_.RawSignalStrengthInDBm)
            }
        }

        $watcher.Start()
        Start-Sleep -Seconds $scanSec
        $watcher.Stop()
        Unregister-Event -SourceIdentifier $handler.Name -ErrorAction SilentlyContinue

        if ($rssiValues.Count -gt 0) {
            $avg = ($rssiValues | Measure-Object -Average).Average
            return @{
                Current = $rssiValues[-1]
                Average = [Math]::Round($avg, 1)
                Min     = ($rssiValues | Measure-Object -Minimum).Minimum
                Max     = ($rssiValues | Measure-Object -Maximum).Maximum
                Samples = $rssiValues.Count
            }
        }
        return $null
    }

    Write-Host "  Scanning for BLE signal ($ScanSeconds seconds)..." -ForegroundColor Yellow -NoNewline

    try {
        $runspace = [RunspaceFactory]::CreateRunspace()
        $runspace.ApartmentState = 'STA'
        $runspace.ThreadOptions = 'ReuseThread'
        $runspace.Open()

        $ps = [PowerShell]::Create()
        $ps.Runspace = $runspace
        [void]$ps.AddScript($scriptBlock)
        [void]$ps.AddArgument($TargetMac)
        [void]$ps.AddArgument($ScanSeconds)

        $result = $ps.Invoke() | Select-Object -First 1

        $ps.Dispose()
        $runspace.Close()
        $runspace.Dispose()

        Write-Host "`r$(' ' * 60)`r" -NoNewline
        return $result
    } catch {
        Write-Host ''
        return $null
    }
}

# ─── Registry Write Helpers ───

# Token privilege helper. Administrators hold SeTakeOwnershipPrivilege, but a
# privilege held in a token is not usable until it is enabled, and most are
# disabled by default. This follows Microsoft's "Enabling and Disabling
# Privileges in C++" sample: LookupPrivilegeValue, then AdjustTokenPrivileges,
# then a check for ERROR_NOT_ALL_ASSIGNED (AdjustTokenPrivileges can return
# success without changing anything).
if (-not ('BluFang.TokenPrivilege' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace BluFang {
    public static class TokenPrivilege {
        [StructLayout(LayoutKind.Sequential)]
        private struct LUID { public uint LowPart; public int HighPart; }

        [StructLayout(LayoutKind.Sequential)]
        private struct TOKEN_PRIVILEGES {
            public uint PrivilegeCount;
            public LUID Luid;
            public uint Attributes;
        }

        private const uint TOKEN_ADJUST_PRIVILEGES = 0x0020;
        private const uint TOKEN_QUERY = 0x0008;
        private const uint SE_PRIVILEGE_ENABLED = 0x00000002;
        private const int ERROR_NOT_ALL_ASSIGNED = 1300;

        [DllImport("kernel32.dll")]
        private static extern IntPtr GetCurrentProcess();

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool CloseHandle(IntPtr handle);

        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool OpenProcessToken(IntPtr processHandle, uint desiredAccess, out IntPtr tokenHandle);

        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool LookupPrivilegeValue(string systemName, string name, out LUID luid);

        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool AdjustTokenPrivileges(IntPtr tokenHandle, bool disableAllPrivileges,
            ref TOKEN_PRIVILEGES newState, uint bufferLength, IntPtr previousState, IntPtr returnLength);

        // Enables or disables one privilege in the current process token.
        // Returns null on success, or a short reason on failure.
        public static string Set(string privilege, bool enable) {
            IntPtr token;
            if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, out token)) {
                return "OpenProcessToken error " + Marshal.GetLastWin32Error();
            }
            try {
                LUID luid;
                if (!LookupPrivilegeValue(null, privilege, out luid)) {
                    return "LookupPrivilegeValue error " + Marshal.GetLastWin32Error();
                }
                TOKEN_PRIVILEGES tp = new TOKEN_PRIVILEGES();
                tp.PrivilegeCount = 1;
                tp.Luid = luid;
                tp.Attributes = enable ? SE_PRIVILEGE_ENABLED : 0;
                if (!AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero)) {
                    return "AdjustTokenPrivileges error " + Marshal.GetLastWin32Error();
                }
                if (Marshal.GetLastWin32Error() == ERROR_NOT_ALL_ASSIGNED) {
                    return "this account does not hold " + privilege;
                }
                return null;
            } finally {
                CloseHandle(token);
            }
        }
    }
}
"@
}

# ─── Device Property Helper ───
# Microsoft documents DEVPKEY_Device_FriendlyName as a property that
# installation applications may change, set with SetupDiSetDeviceProperty and
# read with SetupDiGetDeviceProperty, and says apps must not change device
# properties by writing the registry directly. This helper does it that way,
# through the Plug and Play manager, so Windows knows the name changed.
if (-not ('BluFang.DevNodeName' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

namespace BluFang {
    public static class DevNodeName {
        [StructLayout(LayoutKind.Sequential)]
        private struct SP_DEVINFO_DATA {
            public uint cbSize;
            public Guid ClassGuid;
            public uint DevInst;
            public IntPtr Reserved;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct DEVPROPKEY {
            public Guid fmtid;
            public uint pid;
        }

        private const uint DEVPROP_TYPE_STRING = 0x00000012;
        private const int ERROR_NOT_FOUND = 1168;
        private static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);

        // DEVPKEY_Device_FriendlyName (devpkey.h)
        private static DEVPROPKEY FriendlyNameKey() {
            DEVPROPKEY k = new DEVPROPKEY();
            k.fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0");
            k.pid = 14;
            return k;
        }

        [DllImport("setupapi.dll", SetLastError = true)]
        private static extern IntPtr SetupDiCreateDeviceInfoList(IntPtr classGuid, IntPtr hwndParent);

        [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool SetupDiOpenDeviceInfoW(IntPtr deviceInfoSet, string deviceInstanceId,
            IntPtr hwndParent, uint openFlags, ref SP_DEVINFO_DATA deviceInfoData);

        [DllImport("setupapi.dll", SetLastError = true)]
        private static extern bool SetupDiSetDevicePropertyW(IntPtr deviceInfoSet, ref SP_DEVINFO_DATA deviceInfoData,
            ref DEVPROPKEY propertyKey, uint propertyType, byte[] propertyBuffer, uint propertyBufferSize, uint flags);

        [DllImport("setupapi.dll", SetLastError = true)]
        private static extern bool SetupDiGetDevicePropertyW(IntPtr deviceInfoSet, ref SP_DEVINFO_DATA deviceInfoData,
            ref DEVPROPKEY propertyKey, out uint propertyType, byte[] propertyBuffer, uint propertyBufferSize,
            out uint requiredSize, uint flags);

        [DllImport("setupapi.dll", SetLastError = true)]
        private static extern bool SetupDiDestroyDeviceInfoList(IntPtr deviceInfoSet);

        private static IntPtr Open(string instanceId, ref SP_DEVINFO_DATA data, out string error) {
            error = null;
            IntPtr set = SetupDiCreateDeviceInfoList(IntPtr.Zero, IntPtr.Zero);
            if (set == INVALID_HANDLE_VALUE) {
                error = "SetupDiCreateDeviceInfoList error " + Marshal.GetLastWin32Error();
                return INVALID_HANDLE_VALUE;
            }
            data.cbSize = (uint)Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
            if (!SetupDiOpenDeviceInfoW(set, instanceId, IntPtr.Zero, 0, ref data)) {
                error = "SetupDiOpenDeviceInfo error " + Marshal.GetLastWin32Error();
                SetupDiDestroyDeviceInfoList(set);
                return INVALID_HANDLE_VALUE;
            }
            return set;
        }

        // Sets DEVPKEY_Device_FriendlyName on one device instance.
        // Returns null on success, or a short reason on failure.
        public static string Set(string instanceId, string name) {
            SP_DEVINFO_DATA data = new SP_DEVINFO_DATA();
            string error;
            IntPtr set = Open(instanceId, ref data, out error);
            if (set == INVALID_HANDLE_VALUE) { return error; }
            try {
                DEVPROPKEY key = FriendlyNameKey();
                // NULL-terminated UTF-16; the size includes the terminator.
                byte[] buffer = System.Text.Encoding.Unicode.GetBytes(name + "\0");
                if (!SetupDiSetDevicePropertyW(set, ref data, ref key, DEVPROP_TYPE_STRING, buffer, (uint)buffer.Length, 0)) {
                    return "SetupDiSetDeviceProperty error " + Marshal.GetLastWin32Error();
                }
                return null;
            } finally {
                SetupDiDestroyDeviceInfoList(set);
            }
        }

        // Reads DEVPKEY_Device_FriendlyName back. Returns the name, or null when
        // it is not set; error holds a reason when the read itself failed.
        public static string Get(string instanceId, out string error) {
            SP_DEVINFO_DATA data = new SP_DEVINFO_DATA();
            IntPtr set = Open(instanceId, ref data, out error);
            if (set == INVALID_HANDLE_VALUE) { return null; }
            try {
                DEVPROPKEY key = FriendlyNameKey();
                uint type;
                uint required;
                byte[] buffer = new byte[1024];
                if (!SetupDiGetDevicePropertyW(set, ref data, ref key, out type, buffer, (uint)buffer.Length, out required, 0)) {
                    int err = Marshal.GetLastWin32Error();
                    if (err == ERROR_NOT_FOUND) { return null; }
                    error = "SetupDiGetDeviceProperty error " + err;
                    return null;
                }
                if (type != DEVPROP_TYPE_STRING) {
                    error = "unexpected property type " + type;
                    return null;
                }
                return System.Text.Encoding.Unicode.GetString(buffer, 0, (int)required).TrimEnd('\0');
            } finally {
                SetupDiDestroyDeviceInfoList(set);
            }
        }
    }
}
"@
}

function Test-RegistryValueMatches {
    <#
    .SYNOPSIS
    Reads a value back from HKLM and checks that it holds exactly what was written.
    #>
    param(
        [string]$HivePath,
        [string]$ValueName,
        $ValueData,
        [Microsoft.Win32.RegistryValueKind]$Kind
    )

    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($HivePath, $false)
        if (-not $key) { return $false }
        try {
            if ($key.GetValueKind($ValueName) -ne $Kind) { return $false }
            $actual = $key.GetValue($ValueName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        } finally {
            $key.Close()
        }
    } catch {
        return $false
    }

    if ($Kind -eq [Microsoft.Win32.RegistryValueKind]::Binary) {
        $expected = [byte[]]$ValueData
        if ($actual -isnot [byte[]] -or $actual.Length -ne $expected.Length) { return $false }
        for ($i = 0; $i -lt $expected.Length; $i++) {
            if ($actual[$i] -ne $expected[$i]) { return $false }
        }
        return $true
    }

    return ([string]$actual) -ceq ([string]$ValueData)
}

function Set-RegistryValueWithPrivilege {
    <#
    .SYNOPSIS
    Writes an HKLM registry value, then reads it back to confirm it took.
    .DESCRIPTION
    Tries, in order, stopping at the first one that reads back correctly:
      1. A plain write, asking only for the rights a write needs.
      2. Taking ownership of the key for Administrators (with
         SeTakeOwnershipPrivilege enabled, per Microsoft's "Taking Object
         Ownership in C++" sample), then granting Administrators write access.
      3. reg.exe.
    Returns an object with Ok (read-back matched), Method and Detail.
    #>
    param(
        [string]$HivePath,      # e.g. "SYSTEM\CurrentControlSet\Services\BTHPORT\..."
        [string]$ValueName,
        $ValueData,
        [Microsoft.Win32.RegistryValueKind]$Kind
    )

    $errors = @()
    $permCheck = [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree
    $rights = [System.Security.AccessControl.RegistryRights]
    $adminSid = New-Object System.Security.Principal.SecurityIdentifier(
        [System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid, $null)

    # 1. Plain write
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($HivePath, $permCheck, ($rights::SetValue -bor $rights::QueryValues))
        if (-not $key) { throw "key not found" }
        try { $key.SetValue($ValueName, $ValueData, $Kind) } finally { $key.Close() }
    } catch {
        $errors += "direct: $($_.Exception.Message)"
    }
    if (Test-RegistryValueMatches -HivePath $HivePath -ValueName $ValueName -ValueData $ValueData -Kind $Kind) {
        return [PSCustomObject]@{ Ok = $true; Method = 'direct'; Detail = '' }
    }

    # 2. Take ownership, grant Administrators write access, write again
    try {
        $privError = [BluFang.TokenPrivilege]::Set('SeTakeOwnershipPrivilege', $true)
        if ($privError) { throw "could not enable SeTakeOwnershipPrivilege: $privError" }
        try {
            $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($HivePath, $permCheck, $rights::TakeOwnership)
            if (-not $key) { throw "key not found" }
            try {
                $acl = New-Object System.Security.AccessControl.RegistrySecurity
                $acl.SetOwner($adminSid)
                $key.SetAccessControl($acl)
            } finally {
                $key.Close()
            }
        } finally {
            # Microsoft's sample disables the privilege again as soon as ownership is set
            $null = [BluFang.TokenPrivilege]::Set('SeTakeOwnershipPrivilege', $false)
        }

        # As owner, Administrators can now change the key's permissions
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($HivePath, $permCheck, ($rights::ReadPermissions -bor $rights::ChangePermissions))
        if (-not $key) { throw "key not found after taking ownership" }
        try {
            $acl = $key.GetAccessControl()
            $rule = New-Object System.Security.AccessControl.RegistryAccessRule(
                $adminSid,
                ($rights::SetValue -bor $rights::QueryValues),
                [System.Security.AccessControl.AccessControlType]::Allow
            )
            $acl.AddAccessRule($rule)
            $key.SetAccessControl($acl)
        } finally {
            $key.Close()
        }

        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($HivePath, $permCheck, ($rights::SetValue -bor $rights::QueryValues))
        if (-not $key) { throw "key not found after granting access" }
        try { $key.SetValue($ValueName, $ValueData, $Kind) } finally { $key.Close() }
    } catch {
        $errors += "take-ownership: $($_.Exception.Message)"
    }
    if (Test-RegistryValueMatches -HivePath $HivePath -ValueName $ValueName -ValueData $ValueData -Kind $Kind) {
        return [PSCustomObject]@{ Ok = $true; Method = 'take-ownership'; Detail = '' }
    }

    # 3. reg.exe. Keep its error text from stopping the script ($ErrorActionPreference is 'Stop' at the top).
    try {
        $ErrorActionPreference = 'Continue'
        $regExe = Join-Path $env:SystemRoot 'System32\reg.exe'
        if ($Kind -eq [Microsoft.Win32.RegistryValueKind]::Binary) {
            $hexStr = ($ValueData | ForEach-Object { '{0:x2}' -f $_ }) -join ''
            $regOut = & $regExe add "HKLM\$HivePath" /v $ValueName /t REG_BINARY /d $hexStr /f 2>&1
        } else {
            $regOut = & $regExe add "HKLM\$HivePath" /v $ValueName /t REG_SZ /d "$ValueData" /f 2>&1
        }
        if ($LASTEXITCODE -ne 0) { $errors += "reg.exe: exit $LASTEXITCODE $(($regOut | Out-String).Trim())" }
    } catch {
        $errors += "reg.exe: $($_.Exception.Message)"
    } finally {
        $ErrorActionPreference = 'Stop'
    }
    if (Test-RegistryValueMatches -HivePath $HivePath -ValueName $ValueName -ValueData $ValueData -Kind $Kind) {
        return [PSCustomObject]@{ Ok = $true; Method = 'reg.exe'; Detail = '' }
    }

    $detail = if ($errors) { $errors -join '; ' } else { 'write reported no error, but the value read back differs' }
    return [PSCustomObject]@{ Ok = $false; Method = ''; Detail = $detail }
}

# ─── Rename Functions ───

function Get-BluetoothDevNodeIds {
    <#
    .SYNOPSIS
    Instance IDs of the device's own Plug and Play entries: BTHENUM\DEV_<mac>
    (classic Bluetooth) and BTHLE\DEV_<mac> (Bluetooth LE). Child entries such
    as profiles, GATT services and the HID keyboard are left alone.
    #>
    param([string]$Mac)
    $macHex = $Mac.ToUpper() -replace '[^0-9A-F]', ''
    $pattern = '^(BTHENUM|BTHLE)\\DEV_' + $macHex + '\\'
    @(Get-PnpDevice -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -match $pattern } |
        ForEach-Object { $_.InstanceId })
}

function Set-DevNodeFriendlyName {
    <#
    .SYNOPSIS
    Sets DEVPKEY_Device_FriendlyName through SetupDiSetDeviceProperty, then
    reads it back with SetupDiGetDeviceProperty. Returns Ok, Method, Detail.
    #>
    param([string]$InstanceId, [string]$Name)

    $setError = [BluFang.DevNodeName]::Set($InstanceId, $Name)
    $readError = $null
    $readBack = [BluFang.DevNodeName]::Get($InstanceId, [ref]$readError)
    if ($readBack -ceq $Name) {
        return [PSCustomObject]@{ Ok = $true; Method = 'device property'; Detail = '' }
    }

    $parts = @()
    if ($setError) { $parts += $setError }
    if ($readError) { $parts += "read-back: $readError" }
    elseif ($null -eq $readBack) { $parts += 'read-back: no name set' }
    else { $parts += "read-back: '$readBack'" }
    return [PSCustomObject]@{ Ok = $false; Method = ''; Detail = ($parts -join '; ') }
}

function Rename-BluetoothDevice {
    <#
    .SYNOPSIS
    Writes the new name to every place BluFang renames, and returns one result
    per value: Target, Ok (the value read back holds the new name), Method, Detail.
    #>
    param([PSCustomObject]$Device, [string]$NewName)

    $mac = $Device.Mac.ToLower()
    $macUpper = $Device.Mac.ToUpper()
    $results = @()

    # 1. BTHPORT — write as REG_BINARY (UTF-8 + null)
    $bthportKey = "SYSTEM\CurrentControlSet\Services\BTHPORT\Parameters\Devices\$mac"
    $nameBytes = [System.Text.Encoding]::UTF8.GetBytes($NewName + [char]0)
    $r = Set-RegistryValueWithPrivilege -HivePath $bthportKey -ValueName 'FriendlyName' -ValueData $nameBytes -Kind ([Microsoft.Win32.RegistryValueKind]::Binary)
    $results += [PSCustomObject]@{ Target = 'BTHPORT'; Ok = $r.Ok; Method = $r.Method; Detail = $r.Detail }

    # 2. The device's own Plug and Play entries, through the supported
    #    device-property API (SetupDiSetDeviceProperty). Entries set this way
    #    are skipped by the registry writes below.
    $setByApi = @{}
    foreach ($id in (Get-BluetoothDevNodeIds -Mac $Device.Mac)) {
        $label = ($id -split '\\')[0].ToUpper()
        $r = Set-DevNodeFriendlyName -InstanceId $id -Name $NewName
        $results += [PSCustomObject]@{ Target = "$label device property ($($id.Split('\')[-1]))"; Ok = $r.Ok; Method = $r.Method; Detail = $r.Detail }
        if ($r.Ok) { $setByApi[$id.ToUpper()] = $true }
    }

    # 3. BTHENUM / BTHLE registry — write as REG_SZ. Fallback for any entry the
    #    device-property API could not set, and for classic Bluetooth profile
    #    entries, which BluFang has always renamed this way.
    # Note: Microsoft documents the Enum tree as reserved for the OS ("Drivers and
    # Windows applications must not access the Enum tree directly"). These writes
    # are kept as a fallback.
    $enumTargets = @(
        @{ Label = 'BTHENUM'; Base = 'HKLM:\SYSTEM\CurrentControlSet\Enum\BTHENUM'; Match = $macUpper },
        @{ Label = 'BTHLE';   Base = 'HKLM:\SYSTEM\CurrentControlSet\Enum\BTHLE';   Match = $mac }
    )
    foreach ($t in $enumTargets) {
        if (-not (Test-Path $t.Base)) { continue }
        $keys = Get-ChildItem $t.Base -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -match $t.Match }
        foreach ($k in $keys) {
            $subKey = $k.Name -replace '^HKEY_LOCAL_MACHINE\\', ''
            $instanceId = ($subKey -replace '^SYSTEM\\CurrentControlSet\\Enum\\', '').ToUpper()
            if ($setByApi.ContainsKey($instanceId)) { continue }
            $fnProp = Get-ItemProperty -Path $k.PSPath -Name 'FriendlyName' -ErrorAction SilentlyContinue
            if ($fnProp -and $null -ne $fnProp.FriendlyName) {
                $r = Set-RegistryValueWithPrivilege -HivePath $subKey -ValueName 'FriendlyName' -ValueData $NewName -Kind ([Microsoft.Win32.RegistryValueKind]::String)
                $results += [PSCustomObject]@{ Target = "$($t.Label) ($($k.PSChildName))"; Ok = $r.Ok; Method = $r.Method; Detail = $r.Detail }
            }
        }
    }

    return $results
}

function Show-NameCheckAfterRestart {
    <#
    .SYNOPSIS
    After the Bluetooth service restarts, reads each name again and says
    whether it kept the new name or went back, so the output shows which
    place Windows resets.
    #>
    param([PSCustomObject]$Device, [string]$NewName)

    Write-Host ''
    Write-Host '  Name check after the restart:' -ForegroundColor Cyan

    $mac = $Device.Mac.ToLower()
    $bthportPath = "HKLM:\SYSTEM\CurrentControlSet\Services\BTHPORT\Parameters\Devices\$mac"
    $now = ''
    $props = Get-ItemProperty -Path $bthportPath -Name 'FriendlyName' -ErrorAction SilentlyContinue
    if ($props -and $props.FriendlyName -is [byte[]]) {
        $b = $props.FriendlyName
        $len = [Array]::IndexOf($b, [byte]0)
        if ($len -lt 0) { $len = $b.Length }
        if ($len -gt 0) { $now = [System.Text.Encoding]::UTF8.GetString($b, 0, $len) }
    }
    if ($now -ceq $NewName) {
        Write-Host '    BTHPORT: kept the new name' -ForegroundColor Green
    } else {
        Write-Host "    BTHPORT: now '$now'" -ForegroundColor Red
    }

    foreach ($id in (Get-BluetoothDevNodeIds -Mac $Device.Mac)) {
        $label = ($id -split '\\')[0].ToUpper()
        $readError = $null
        $now = [BluFang.DevNodeName]::Get($id, [ref]$readError)
        if ($readError) {
            Write-Host "    $label device property: could not read - $readError" -ForegroundColor Yellow
        } elseif ($now -ceq $NewName) {
            Write-Host "    $label device property: kept the new name" -ForegroundColor Green
        } else {
            Write-Host "    $label device property: now '$now'" -ForegroundColor Red
        }
    }
    Write-Host '  Settings may only show a change after the device reconnects.' -ForegroundColor DarkGray
}

function Restore-BluetoothDeviceName {
    param([PSCustomObject]$Device)
    $originalName = $Device.OriginalName
    if (-not $originalName) {
        Write-Host '  No original name on record to restore.' -ForegroundColor Red
        return $false
    }

    $mac = $Device.Mac.ToLower()
    $bthportKey = "SYSTEM\CurrentControlSet\Services\BTHPORT\Parameters\Devices\$mac"
    $cleared = [byte[]](0)

    # Clear BTHPORT FriendlyName (single null byte = use device-reported name)
    Set-RegistryValueWithPrivilege -HivePath $bthportKey -ValueName 'FriendlyName' -ValueData $cleared -Kind ([Microsoft.Win32.RegistryValueKind]::Binary) | Out-Null

    # Restore BTHENUM / BTHLE to original name
    $enumResults = Rename-BluetoothDevice -Device $Device -NewName $originalName

    # Re-clear BTHPORT so Windows uses the device name
    $final = Set-RegistryValueWithPrivilege -HivePath $bthportKey -ValueName 'FriendlyName' -ValueData $cleared -Kind ([Microsoft.Win32.RegistryValueKind]::Binary)

    foreach ($r in ($enumResults | Where-Object { $_.Target -ne 'BTHPORT' -and -not $_.Ok })) {
        Write-Host "    $($r.Target): FAILED - $($r.Detail)" -ForegroundColor Red
    }
    if (-not $final.Ok) {
        Write-Host "    BTHPORT: FAILED - $($final.Detail)" -ForegroundColor Red
    }
    return [bool]$final.Ok
}

# ─── Signal Strength Display ───

function Get-SignalBar {
    param([int]$RSSI)
    # RSSI ranges: -30 excellent, -50 good, -70 fair, -90 weak
    $quality = if ($RSSI -ge -40) { 5 }
               elseif ($RSSI -ge -55) { 4 }
               elseif ($RSSI -ge -70) { 3 }
               elseif ($RSSI -ge -85) { 2 }
               else { 1 }

    $bar = ([char]0x2588).ToString() * $quality + ([char]0x2591).ToString() * (5 - $quality)
    $color = switch ($quality) {
        5 { 'Green' }; 4 { 'Green' }; 3 { 'Yellow' }; 2 { 'Red' }; 1 { 'DarkRed' }
    }
    $label = switch ($quality) {
        5 { 'Excellent' }; 4 { 'Good' }; 3 { 'Fair' }; 2 { 'Weak' }; 1 { 'Very Weak' }
    }
    return @{ Bar = $bar; Color = $color; Label = $label; Quality = $quality }
}

# ─── Detail View ───

function Show-DeviceDetails {
    param([PSCustomObject]$Device)

    while ($true) {
        Clear-Host
        Write-Host ''
        Write-Host "  $([char]0x25C6) $(if ($Device.IsRenamed) { $Device.DisplayName } else { $Device.OriginalName })" -ForegroundColor Cyan
        if ($Device.IsRenamed) {
            Write-Host "    (originally: $($Device.OriginalName))" -ForegroundColor DarkGray
        }
        Write-Separator

        # ── Identity ──
        Write-SectionHeader 'IDENTITY'
        Write-Field 'Display Name' $Device.DisplayName 'White'
        if ($Device.IsRenamed) {
            Write-Field 'Original Name' $Device.OriginalName 'DarkGray'
        }
        Write-Field 'MAC Address' (Format-MacAddress $Device.Mac) 'Yellow'
        Write-Field 'Device Type' $Device.DeviceType 'Cyan'
        if ($Device.Category) {
            Write-Field 'PnP Category' $Device.Category 'DarkGray'
        }

        # ── Connection ──
        Write-SectionHeader 'CONNECTION'
        $statusColor = switch ($Device.ConnectionStatus) {
            'Connected'    { 'Green' }
            'Disconnected' { 'Yellow' }
            default        { 'DarkGray' }
        }
        Write-Field 'Status' $Device.ConnectionStatus $statusColor
        if ($Device.LastConnected) {
            Write-Field 'Last Connected' "$($Device.LastConnected.ToString('yyyy-MM-dd HH:mm:ss'))  ($(Format-TimeAgo $Device.LastConnected))" 'White'
        }
        if ($Device.LastSeen) {
            Write-Field 'Last Seen' "$($Device.LastSeen.ToString('yyyy-MM-dd HH:mm:ss'))  ($(Format-TimeAgo $Device.LastSeen))" 'DarkGray'
        }
        if (-not $Device.InPnP) {
            Write-Field 'PnP Status' 'Not registered (previously paired)' 'DarkGray'
        }

        # ── Hardware ──
        Write-SectionHeader 'HARDWARE'
        if ($Device.BluetoothVersion) {
            Write-Field 'Bluetooth Version' "v$($Device.BluetoothVersion) (LMP $($Device.LmpVersion))" 'White'
        }
        if ($Device.Manufacturer) {
            Write-Field 'Manufacturer' "$($Device.Manufacturer) (ID: $($Device.ManufacturerId))" 'White'
        } elseif ($Device.ManufacturerId) {
            Write-Field 'Manufacturer ID' "$($Device.ManufacturerId)" 'DarkGray'
        }
        if ($Device.COD) {
            $major = ($Device.COD -shr 8) -band 0x1F
            $minor = ($Device.COD -shr 2) -band 0x3F
            $codHex = '0x{0:X6}' -f $Device.COD
            $majorName = if ($Script:MajorDeviceClassMap.ContainsKey([int]$major)) { $Script:MajorDeviceClassMap[[int]$major] } else { 'Unknown' }
            Write-Field 'Class of Device' "$codHex  ($majorName, minor: $minor)" 'DarkGray'
        }
        if ($Device.HasBLE) {
            $addrType = if ($Device.LEAddressType -eq 0) { 'Public' } elseif ($Device.LEAddressType -eq 1) { 'Random' } else { 'Unknown' }
            Write-Field 'BLE Address Type' $addrType 'DarkGray'
        }
        if ($Device.VID -and $Device.PID) {
            Write-Field 'VID / PID' ('0x{0:X4} / 0x{1:X4}' -f $Device.VID, $Device.PID) 'DarkGray'
        }
        Write-Field 'Radio Type' $(if ($Device.HasBLE) { 'Bluetooth LE (or Dual-Mode)' } else { 'Classic Bluetooth' }) 'White'

        # ── Signal ──
        Write-SectionHeader 'SIGNAL'
        if ($Device.RSSI) {
            $sig = Get-SignalBar $Device.RSSI.Current
            Write-Host "  Signal Strength    " -ForegroundColor Gray -NoNewline
            Write-Host "$($sig.Bar)" -ForegroundColor $sig.Color -NoNewline
            Write-Host "  $($Device.RSSI.Current) dBm  ($($sig.Label))" -ForegroundColor $sig.Color
            Write-Field 'Average RSSI' "$($Device.RSSI.Average) dBm" 'DarkGray'
            Write-Field 'Range' "$($Device.RSSI.Min) to $($Device.RSSI.Max) dBm ($($Device.RSSI.Samples) samples)" 'DarkGray'
        } else {
            if ($Device.HasBLE) {
                Write-Field 'RSSI' 'Not scanned  [press S to scan]' 'DarkGray'
            } else {
                Write-Field 'RSSI' 'N/A (Classic BT only — no passive scanning)' 'DarkGray'
            }
        }

        # ── Power ──
        if ($Device.BatteryLevel -ne $null) {
            Write-SectionHeader 'POWER'
            $bat = Get-BatteryBar $Device.BatteryLevel
            Write-Host "  Battery Level      " -ForegroundColor Gray -NoNewline
            Write-Host "$($bat.Bar)" -ForegroundColor $bat.Color -NoNewline
            Write-Host "  $($bat.Text)" -ForegroundColor $bat.Color
            if ($Device.IsCharging -ne $null) {
                Write-Field 'Charging' $(if ($Device.IsCharging) { 'Yes' } else { 'No' }) $(if ($Device.IsCharging) { 'Green' } else { 'DarkGray' })
            }
        }

        # ── Footer ──
        Write-Host ''
        Write-Separator
        $options = @('[N]ame  = Rename')
        if ($Device.IsRenamed) { $options += '[O]riginal = Restore name' }
        if ($Device.HasBLE) { $options += '[S]ignal = Scan RSSI' }
        $options += '[B]ack'
        Write-Host "  $($options -join '    ')" -ForegroundColor DarkCyan
        Write-Host ''
        Write-Host '  > ' -ForegroundColor Cyan -NoNewline
        $input_ = Read-Host

        switch ($input_.ToUpper()) {
            'N' {
                Write-Host ''
                Write-Host '  Enter new name: ' -ForegroundColor Yellow -NoNewline
                $newName = Read-Host
                if ($newName -and $newName.Trim()) {
                    $newName = $newName.Trim()
                    $utf8Len = [System.Text.Encoding]::UTF8.GetByteCount($newName)
                    if ($utf8Len -gt 248) {
                        Write-Host "  Name too long ($utf8Len bytes). BT spec max is 248 bytes." -ForegroundColor Red
                        Start-Sleep -Seconds 2
                        continue
                    }
                    Write-Host ''
                    Write-Host "  $($Device.DisplayName)" -ForegroundColor DarkGray -NoNewline
                    Write-Host '  -->  ' -ForegroundColor DarkCyan -NoNewline
                    Write-Host $newName -ForegroundColor Green
                    Write-Host ''
                    Write-Host '  Confirm rename? [Y/n]: ' -ForegroundColor Yellow -NoNewline
                    $confirm = Read-Host
                    if ($confirm -ne 'n' -and $confirm -ne 'N') {
                        try {
                            $renameResults = @(Rename-BluetoothDevice -Device $Device -NewName $newName)
                            Write-Host ''
                            foreach ($r in $renameResults) {
                                if ($r.Ok) {
                                    Write-Host "    $($r.Target): OK (read back, $($r.Method))" -ForegroundColor Green
                                } else {
                                    Write-Host "    $($r.Target): FAILED - $($r.Detail)" -ForegroundColor Red
                                }
                            }
                            $okCount = @($renameResults | Where-Object { $_.Ok }).Count
                            $bthportOk = @($renameResults | Where-Object { $_.Target -eq 'BTHPORT' -and $_.Ok }).Count -gt 0

                            # BluFang's own list reads the name from BTHPORT, so only show the
                            # new name here once that value has been read back with it.
                            if ($bthportOk) {
                                $Device.DisplayName = $newName
                                $Device.CustomName = $newName
                                $Device.IsRenamed = $true
                            }

                            Write-Host ''
                            if ($okCount -eq $renameResults.Count) {
                                Write-Host "  Renamed: all $okCount names now read back with the new name." -ForegroundColor Green
                            } elseif ($okCount -gt 0) {
                                Write-Host "  Rename incomplete: $okCount of $($renameResults.Count) names read back with the new name." -ForegroundColor Yellow
                                Write-Host '  Windows may keep showing the old name. The FAILED lines above say why.' -ForegroundColor Yellow
                            } else {
                                Write-Host '  Rename failed: no name could be changed. The FAILED lines above say why.' -ForegroundColor Red
                            }
                            Write-Host '  You may need to reconnect the device or restart Bluetooth.' -ForegroundColor DarkGray
                            Write-Host ''
                            Write-Host '  Restart Bluetooth service now? [y/N]: ' -ForegroundColor Yellow -NoNewline
                            $restart = Read-Host
                            if ($restart -eq 'y' -or $restart -eq 'Y') {
                                Write-Host '  Restarting Bluetooth service...' -ForegroundColor Yellow
                                Restart-Service bthserv -Force -ErrorAction SilentlyContinue
                                Start-Sleep -Seconds 2
                                Write-Host '  Done.' -ForegroundColor Green
                                # Give the device a few seconds to reconnect, then check each name again
                                Start-Sleep -Seconds 8
                                Show-NameCheckAfterRestart -Device $Device -NewName $newName
                                Write-Host ''
                                Write-Host '  Press any key to continue...' -ForegroundColor DarkCyan
                                [void][Console]::ReadKey($true)
                            }
                        } catch {
                            Write-Host "  Error: $_" -ForegroundColor Red
                        }
                        Start-Sleep -Seconds 2
                    }
                }
            }
            'O' {
                if ($Device.IsRenamed) {
                    Write-Host ''
                    Write-Host "  Restore to: $($Device.OriginalName)?" -ForegroundColor Yellow
                    Write-Host '  Confirm? [Y/n]: ' -ForegroundColor Yellow -NoNewline
                    $confirm = Read-Host
                    if ($confirm -ne 'n' -and $confirm -ne 'N') {
                        try {
                            if (Restore-BluetoothDeviceName -Device $Device) {
                                $Device.DisplayName = $Device.OriginalName
                                $Device.CustomName = ''
                                $Device.IsRenamed = $false
                                Write-Host '  Name restored.' -ForegroundColor Green
                            }
                        } catch {
                            Write-Host "  Error: $_" -ForegroundColor Red
                        }
                        Start-Sleep -Seconds 2
                    }
                }
            }
            'S' {
                if ($Device.HasBLE) {
                    $rssi = Get-BLERSSI -TargetMac $Device.Mac
                    if ($rssi) {
                        $Device.RSSI = $rssi
                    } else {
                        Write-Host '  No BLE advertisements detected. Is the device nearby and awake?' -ForegroundColor DarkGray
                        Start-Sleep -Seconds 2
                    }
                }
            }
            'B' { return }
            default { }
        }
    }
}

# ─── Main Menu ───

function Show-DeviceList {
    param([PSCustomObject[]]$Devices)

    Write-Host ''
    $col1 = 4; $col2 = 30; $col3 = 20; $col4 = 14; $col5 = 18; $col6 = 10

    # Header
    $hdr = '  {0,-3} {1,-28} {2,-18} {3,-12} {4,-16} {5}' -f '#', 'DEVICE', 'MAC ADDRESS', 'STATUS', 'TYPE', 'BATTERY'
    Write-Host $hdr -ForegroundColor DarkCyan
    Write-Separator -Width 95

    for ($i = 0; $i -lt $Devices.Count; $i++) {
        $d = $Devices[$i]
        $num = ($i + 1).ToString()
        $name = if ($d.DisplayName.Length -gt 26) { $d.DisplayName.Substring(0, 24) + '..' } else { $d.DisplayName }
        $mac = Format-MacAddress $d.Mac
        if ($mac.Length -gt 17) { $mac = $mac.Substring(0, 17) }
        $status = $d.ConnectionStatus
        $type = if ($d.DeviceType.Length -gt 14) { $d.DeviceType.Substring(0, 13) + '.' } else { $d.DeviceType }

        # Battery display
        $battery = ''
        if ($d.BatteryLevel -ne $null) {
            $battery = "$($d.BatteryLevel)%"
        }

        # Color by status
        $lineColor = switch ($d.ConnectionStatus) {
            'Connected'    { 'Green' }
            'Disconnected' { 'Yellow' }
            default        { if (-not $d.InPnP) { 'DarkGray' } else { 'Gray' } }
        }

        $line = '  {0,-3} {1,-28} {2,-18} {3,-12} {4,-16} ' -f $num, $name, $mac, $status, $type
        Write-Host $line -ForegroundColor $lineColor -NoNewline

        # Battery with color
        if ($d.BatteryLevel -ne $null) {
            $batColor = if ($d.BatteryLevel -le 20) { 'Red' } elseif ($d.BatteryLevel -le 50) { 'Yellow' } else { 'Green' }
            Write-Host $battery -ForegroundColor $batColor
        } else {
            Write-Host '-' -ForegroundColor DarkGray
        }
    }

    Write-Host ''
    Write-Separator -Width 95
}

function Start-BluFang {
    $firstRun = $true

    while ($true) {
        Write-Banner

        if ($firstRun) {
            Write-Host '  Discovering Bluetooth devices...' -ForegroundColor Yellow
            $firstRun = $false
        } else {
            Write-Host '  Refreshing...' -ForegroundColor Yellow
        }

        # Discovery
        $bthport = @(Get-BTHPORTDevices)
        $pnp     = @(Get-PnPBluetoothDevices)
        $devices = @(Merge-DeviceLists -BTHPORTDevices $bthport -PnPDevices $pnp)

        if ($devices.Count -eq 0) {
            Write-Host ''
            Write-Host '  No Bluetooth devices found.' -ForegroundColor Red
            Write-Host '  Make sure Bluetooth is enabled and devices are paired.' -ForegroundColor DarkGray
            Write-Host ''
            Write-Host '  Press any key to exit...' -ForegroundColor DarkCyan
            [void][Console]::ReadKey($true)
            return
        }

        # Connection status check
        Write-Host "  Checking connection status for $($devices.Count) devices..." -ForegroundColor DarkGray
        $devices = Update-ConnectionStatus -Devices $devices

        # Sort: connected first, then by name
        $devices = $devices | Sort-Object @{Expression = { $_.ConnectionStatus -eq 'Connected' }; Descending = $true }, DisplayName

        # Redraw
        Write-Banner
        Show-DeviceList -Devices $devices
        Write-Host "  Enter device # for details   [R]efresh   [Q]uit" -ForegroundColor DarkCyan
        Write-Host ''
        Write-Host '  > ' -ForegroundColor Cyan -NoNewline
        $input_ = Read-Host

        if ($input_ -eq 'Q' -or $input_ -eq 'q') { return }
        if ($input_ -eq 'R' -or $input_ -eq 'r') { continue }

        # Try to parse as device number
        $num = 0
        if ([int]::TryParse($input_, [ref]$num) -and $num -ge 1 -and $num -le $devices.Count) {
            Show-DeviceDetails -Device $devices[$num - 1]
        }
    }
}

# ─── Entry Point ───

try {
    Start-BluFang
} catch {
    Write-Host ''
    Write-Host "  Fatal error: $_" -ForegroundColor Red
    Write-Host "  $($_.ScriptStackTrace)" -ForegroundColor DarkRed
} finally {
    [Console]::ResetColor()
    Write-Host ''
}
