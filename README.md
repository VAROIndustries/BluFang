# BluFang

**🌐 Tool page: [varo.industries/tools/blufang](https://varo.industries/tools/blufang)** — features, screenshots, install, and FAQ.


_Built by [VARØ Industries](https://varo.industries/apps#github)_

BluFang is an interactive PowerShell console tool for Windows 11 that lists every Bluetooth device paired with your PC, shows detailed stats for each one, and lets you rename a device's friendly name (or restore the original). It reads paired devices from the `BTHPORT` registry key, merges them with Plug and Play device data for battery level and category, checks live connection status through the Windows Runtime Bluetooth APIs, and can run an on-demand BLE scan to measure signal strength (RSSI). It is named after Harald Bluetooth.

## Requirements

- Windows 11 with a Bluetooth adapter and at least one paired device
- Windows PowerShell 5.1 or PowerShell 7+
- Administrator rights. The script declares `#Requires -RunAsAdministrator` and will not start from a non-elevated session, because renaming writes to protected registry keys under `HKLM`.

## Install

There is nothing to build or install. BluFang is a single script, `BluFang.ps1`.

```powershell
git clone https://github.com/VAROIndustries/BluFang.git
```

Or download `BluFang.ps1` on its own.

## Usage

Open PowerShell **as Administrator**, then run:

```powershell
cd BluFang
.\BluFang.ps1
```

If your execution policy blocks unsigned scripts, run it for this session only:

```powershell
powershell -ExecutionPolicy Bypass -File .\BluFang.ps1
```

The script takes no command-line parameters. Everything is driven from interactive menus.

### Device list

On start, BluFang discovers devices and checks their connection status, then shows a table with these columns: `#`, `DEVICE`, `MAC ADDRESS`, `STATUS`, `TYPE`, `BATTERY`. Connected devices are sorted to the top and shown in green, disconnected ones in yellow, and devices that are paired but no longer registered in Plug and Play in dark gray.

| Input | Action |
|---|---|
| a device number | Open the detail view for that device |
| `R` | Refresh the list |
| `Q` | Quit |

### Device detail view

The detail view groups what BluFang knows about a device into sections:

- **Identity**: display name, original name (if renamed), MAC address, device type, PnP category
- **Connection**: status, last connected and last seen times
- **Hardware**: Bluetooth version (from the LMP version), manufacturer, Class of Device, BLE address type, VID/PID, radio type (Classic or LE/Dual-Mode)
- **Signal**: RSSI from the last scan, with current, average, and min/max values
- **Power**: battery level and charging state, when Windows reports them

Fields only appear when the data is available for that device.

| Input | Action |
|---|---|
| `N` | Rename the device. You are asked for the new name and a confirmation. Names are limited to 248 bytes (UTF-8), the Bluetooth spec maximum. |
| `O` | Restore the original, device-reported name. Shown only when the device has been renamed. |
| `S` | Scan for BLE advertisements for 4 seconds and record the signal strength. Shown only for BLE or dual-mode devices. Classic-only devices do not support this. |
| `B` | Back to the device list |

### How renaming works

A rename writes the new name to:

1. `HKLM\SYSTEM\CurrentControlSet\Services\BTHPORT\Parameters\Devices\<mac>` as the `FriendlyName` value (REG_BINARY, UTF-8)
2. Any matching `FriendlyName` values under `HKLM\SYSTEM\CurrentControlSet\Enum\BTHENUM` and `...\Enum\BTHLE` (REG_SZ)

If a plain write is refused, BluFang enables the `SeTakeOwnershipPrivilege` privilege, takes ownership of the key for the Administrators group, grants Administrators write access, and writes again, falling back to `reg.exe` as a last resort. After every write it reads the value back. A value is reported as `OK` only when the read-back holds the new name; otherwise it is reported as `FAILED` with the reason. The device list shows the new name only once the `BTHPORT` value has been read back with it.

After a rename, BluFang offers to restart the Bluetooth Support Service (`bthserv`). You may still need to reconnect the device before the new name shows up everywhere in Windows.

## Screenshots

![Device list (MAC addresses blurred)](docs/device-list.png)

<!-- Device detail view not captured yet: run as Administrator, open a device, blur its MAC, save as docs/device-details.png -->

<!-- ![Device details](docs/device-details.png) -->
