# Copyright (C) 2026 LWGAME TEAM
# SPDX-License-Identifier: GPL-3.0-only
# Keep this file UTF-8 with BOM for Windows PowerShell.

function LocalText($r, $e) { if ($ru) { $r } else { $e } }

# Vendor strings can contain local paths or identifiers even in model fields.
$localNames = @([Environment]::UserName, [Environment]::MachineName) | Where-Object { $_ } | ForEach-Object { [regex]::Escape($_) }
$reportIdentity = '\b(?:' + ($localNames -join '|') + ')\b'
function Format-HardwareName([string]$value) {
    if ($value -match $reportIdentity -or $value -match '[\x00-\x1f\\@|]|[A-Z]:/|\bS-1-\d+-|\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b') { return }
    if ($value -match '::|\b(?:[0-9a-f]{1,4}:){3,}|\b(?:\d{1,3}\.){3}\d{1,3}\b|\b(?:[a-z0-9]{5}-){4}[a-z0-9]{5}\b') { return }
    if ($value -match '\b(?:(?:[0-9a-f]{2}[:. -]?){5}[0-9a-f]{2}|(?:[0-9a-f]{4}\.){2}[0-9a-f]{4})\b') { return }
    $value = $value.Trim() -replace ' +',' '
    if ($value -notmatch '^(Default string|To be filled by O\.E\.M\.?|System Product Name|System Manufacturer|x\.x|Unknown|None|N/A|)$') { $value }
}

function Format-InfoName($vendor, $product) {
    (@(Format-HardwareName $vendor; Format-HardwareName $product) -join ' ')
}

function Get-WindowsLabel($info) {
    $name = Format-HardwareName $info.ProductName
    if (!$name) { $name = 'Windows' }
    $number = [int]$info.CurrentBuildNumber
    if ($number -ge 22000 -and $info.InstallationType -eq 'Client') {
        $name = $name -replace '^Windows 10\b', 'Windows 11'
    }
    $release = $info.DisplayVersion
    if (!$release -and $number -ge 10240) { $release = $info.ReleaseId }
    if ($release -match '^[0-9]{2}(?:H[0-9]|[0-9]{2})$') { $name += " $release" }
    $revision = "$number"
    if ($info.UBR -match '^[0-9]+$') { $revision += ".$($info.UBR)" }
    $label = LocalText 'сборка' 'build'
    "$name | $label $revision"
}

function Set-SourceState($data, $name, $value, $failure) {
    if (!$data.Sources) { $data.Sources = [hashtable]::Synchronized(@{}) }
    $state = if ($failure) {
        if ($failure.FullyQualifiedErrorId -like 'NoMatchingEventsFound,*') { 'Empty' }
        elseif ($failure.CategoryInfo.Category -eq 'PermissionDenied' -or
                $failure.Exception.GetBaseException() -is [UnauthorizedAccessException]) { 'Denied' }
        elseif ($failure.CategoryInfo.Category -eq 'ResourceUnavailable') { 'Unavailable' }
        else { 'Failed' }
    } elseif ($null -eq $value -or @($value).Count -eq 0) { 'Empty' } else { 'OK' }
    # Keep a failed full query visible even when a smaller fallback succeeds.
    $label = $name
    $number = 1
    while ($data.Sources.ContainsKey($name)) { $number++; $name = "$label ($number)" }
    $data.Sources[$name] = $state
    if ($state -in 'Denied','Unavailable','Failed' -and $name -match '^(CIM|Win32_|MSFT_|SoftwareLicensing|Wmi|Battery)') {
        $data["Cim$state"] = $true
    }
}

function Get-SourceLines($sources, $includeAll) {
    if (!$sources) { return }
    $labels = @{
        OK = LocalText 'Получены данные' 'Data returned'
        Empty = LocalText 'Нет записей' 'No entries'
        Denied = LocalText 'Нет доступа' 'Access denied'
        Unavailable = LocalText 'Недоступно' 'Unavailable'
        Failed = LocalText 'Ошибка запроса' 'Query failed'
    }
    foreach ($state in 'Denied','Unavailable','Failed','Empty','OK') {
        if (!$includeAll -and $state -in 'OK','Empty') { continue }
        $names = @($sources.Keys | Where-Object { $sources[$_] -eq $state } | Sort-Object)
        if ($names) { "$($labels[$state]) — $($names -join ', ')" }
    }
}

function Read-CimData($query, $namespace = 'root/cimv2') {
    $source = if ($query -match '\bFROM\s+([a-z0-9_]+)') { $Matches[1] } else { 'CIM' }
    try { $rows = @(Get-CimInstance -Namespace $namespace -Query $query -OperationTimeoutSec 5 -ErrorAction Stop) }
    catch { Set-SourceState $data $source $null $_; return }
    Set-SourceState $data $source $rows
    $rows
}

function Read-Graphics($controllers) {
    $byDriver = @{}
    $rows = foreach ($gpu in $controllers) {
        $row = @{ Name=$gpu.Name; DriverVersion=$gpu.DriverVersion; DriverDate=$gpu.DriverDate }
        $row
        $id = $gpu.PNPDeviceID
        if (!$id -or $id -notmatch '^[^\\]+\\[^\\]+\\[^\\]+$') { continue }
        try {
            # AdapterRAM is only 32 bits. Never join adapters by model or enumeration order.
            $key = Get-ItemPropertyValue -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Enum\$id" -Name Driver -ErrorAction Stop
            if ($key -notmatch '^\{4d36e968-e325-11ce-bfc1-08002be10318\}\\\d{4}$') { continue }
            if ($byDriver.ContainsKey($key)) {
                $byDriver[$key].Remove('VideoMemoryBytes')
                continue
            }
            $byDriver[$key] = $row
            $bytes = Get-ItemPropertyValue -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Control\Class\$key" -Name 'HardwareInformation.qwMemorySize' -ErrorAction Stop
            if ($bytes -is [long] -and $bytes -ge 1MB -and $bytes % 1KB -eq 0) { $row.VideoMemoryBytes = $bytes }
        } catch { } # The driver may not publish a memory size.
    }
    $rows
}

function Get-PowerPlanCode($plan) {
    if (!$plan) { return }
    if ($plan -in 'Balanced','HighPerformance','PowerSaver','UltimatePerformance') { return $plan }
    switch ($plan) {
        '381b4222-f694-41f0-9685-ff5bb260df2e' { 'Balanced' }
        '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' { 'HighPerformance' }
        'a1841308-3541-4fab-bc81-f71556f20b4a' { 'PowerSaver' }
        'e9a42b02-d5df-448d-aa00-03f14749eb61' { 'UltimatePerformance' }
        default { 'Custom' }
    }
}

function Read-SystemTool($name, $arguments) {
    $p = New-Object Diagnostics.Process
    try {
        $p.StartInfo.FileName = Join-Path $toolDirectory $name
        $p.StartInfo.Arguments = $arguments
        $p.StartInfo.UseShellExecute = $false
        $p.StartInfo.CreateNoWindow = $true
        $p.StartInfo.RedirectStandardOutput = $true
        $p.StartInfo.StandardOutputEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
        if ($p.Start()) {
            $read = $p.StandardOutput.ReadToEndAsync()
            if ($p.WaitForExit(10000) -and $p.ExitCode -eq 0) { $read.Result }
        }
    } catch { } finally { $p.Dispose() }
}

function Read-LWInventory($data, $isAdmin, $isHealth, $detailed, $Section, $toolDirectory = [Environment]::SystemDirectory) {
    if (!$Section -or 'Windows' -in $Section -or 'Storage' -in $Section -or ('Memory' -in $Section -and $detailed)) {
        $data.OperatingSystem = Read-CimData 'SELECT OSArchitecture,InstallDate,OSLanguage,LastBootUpTime,TotalVisibleMemorySize,FreePhysicalMemory,NumberOfProcesses,SystemDrive FROM Win32_OperatingSystem'
    }
    if (!$Section -or 'Windows' -in $Section) {
        $data.CollectedAt = Get-Date
        $licenses = @(Read-CimData "SELECT LicenseStatus FROM SoftwareLicensingProduct WHERE ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL AND LicenseIsAddon=FALSE")
        if ($licenses.Count -eq 1) { $data.License = $licenses[0].LicenseStatus }
        if (!$isHealth) { $data.TimeZone = [TimeZoneInfo]::Local.DisplayName }
        if ($isHealth -or $detailed) {
            $services = Read-CimData "SELECT Name FROM Win32_Service WHERE State='Running'"
            if ($services) { $data.RunningServices = @($services).Count }
        }
        if (!$isHealth -and $detailed) {
            $data.Crash = Read-CimData 'SELECT DebugInfoType,AutoReboot FROM Win32_OSRecoveryConfiguration'
            $data.Sleep = Read-SystemTool 'powercfg.exe' '/a'
            Set-SourceState $data 'powercfg /a' $data.Sleep
            if (!$data.Sleep) { $data.Sources['powercfg /a'] = 'Unavailable' }
            elseif ($data.Sleep.Trim() -notmatch '[\r\n]') { $data.Sources['powercfg /a'] = 'Empty' }
            $data.FastBoot = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name HiberbootEnabled -ErrorAction SilentlyContinue).HiberbootEnabled
            $data.PageFiles = Read-CimData 'SELECT Name,AllocatedBaseSize,CurrentUsage,PeakUsage FROM Win32_PageFileUsage'
        }
    }
    if (!$isHealth -and (!$Section -or 'Computer' -in $Section -or 'Processor' -in $Section -or 'Memory' -in $Section -or 'Windows' -in $Section)) {
        $data.ComputerSystem = Read-CimData 'SELECT Manufacturer,Model,TotalPhysicalMemory,AutomaticManagedPagefile,HypervisorPresent FROM Win32_ComputerSystem'
    }
    if (!$isHealth -and (!$Section -or 'Computer' -in $Section)) {
        $enclosure = @(Read-CimData 'SELECT ChassisTypes FROM Win32_SystemEnclosure')
        if ($enclosure.Count -eq 1 -and $enclosure[0].ChassisTypes.Count -eq 1) {
            $data.ChassisType = $enclosure[0].ChassisTypes[0]
        }
    }
    if (!$Section -or 'Processor' -in $Section) {
        if ($isHealth) {
            $data.Processor = Read-CimData 'SELECT LoadPercentage FROM Win32_Processor'
        } else {
            $data.Processor = Read-CimData 'SELECT Name,NumberOfCores,NumberOfLogicalProcessors,L2CacheSize,L3CacheSize,MaxClockSpeed,SocketDesignation,VirtualizationFirmwareEnabled,Architecture,LoadPercentage,VMMonitorModeExtensions,SecondLevelAddressTranslationExtensions FROM Win32_Processor'
        }
    }
    if (!$isHealth -and (!$Section -or 'Memory' -in $Section)) {
        $data.PhysicalMemory = Read-CimData 'SELECT Capacity,DeviceLocator,BankLabel,DataWidth,SMBIOSMemoryType,ConfiguredClockSpeed,Manufacturer,PartNumber,FormFactor,Speed,ConfiguredVoltage FROM Win32_PhysicalMemory'
        if (!$data.PhysicalMemory) {
            $data.PhysicalMemory = Read-CimData 'SELECT Capacity,DeviceLocator,BankLabel,DataWidth,MemoryType FROM Win32_PhysicalMemory'
        }
        $data.PhysicalMemoryArray = Read-CimData 'SELECT MemoryDevices,MaxCapacityEx,MemoryErrorCorrection FROM Win32_PhysicalMemoryArray WHERE Use=3'
    }
    if (!$isHealth) {
        if (!$Section -or 'Motherboard' -in $Section) { $data.BaseBoard = Read-CimData 'SELECT Manufacturer,Product,Version FROM Win32_BaseBoard' }
        if (!$Section -or 'BIOS' -in $Section) { $data.BIOS = Read-CimData 'SELECT Manufacturer,SMBIOSBIOSVersion,ReleaseDate,SMBIOSMajorVersion,SMBIOSMinorVersion FROM Win32_BIOS' }
        if (!$Section -or 'Graphics' -in $Section) {
            $data.VideoController = Read-Graphics (Read-CimData 'SELECT Name,DriverVersion,DriverDate,PNPDeviceID FROM Win32_VideoController')
        }
        if (!$Section -or 'Network' -in $Section) { $data.Network = Read-CimData 'SELECT InterfaceDescription,MediaConnectState,ReceiveLinkSpeed,TransmitLinkSpeed,PnPDeviceID FROM MSFT_NetAdapter WHERE HardwareInterface=TRUE AND Hidden=FALSE' 'root/StandardCimv2' }
        if (($detailed -and !$Section) -or 'Sound' -in $Section) {
            $data.Sound = Read-CimData 'SELECT Name,PNPDeviceID FROM Win32_SoundDevice'
        }
        if ($data.Network -or ($detailed -and $data.Sound)) {
            $data.Drivers = @{}
            foreach ($driver in (Read-CimData "SELECT DeviceID,DriverDate,DriverVersion,Manufacturer FROM Win32_PnPSignedDriver WHERE DeviceClass='NET' OR DeviceClass='MEDIA'")) {
                if (!$driver.DeviceID) { continue }
                # Multiple matches cannot establish which version is active.
                $data.Drivers[$driver.DeviceID] = if (!$data.Drivers.ContainsKey($driver.DeviceID)) { $driver }
            }
        }
    }
    if (!$isHealth -and (!$Section -or 'Battery' -in $Section -or 'Monitors' -in $Section)) {
        try { Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop } catch { }
    }
    if (!$isHealth -and (!$Section -or 'Battery' -in $Section)) {
        try {
            $power = [Windows.Forms.SystemInformation]::PowerStatus
            if ($power -and !([int]$power.BatteryChargeStatus -band 128)) {
                $data.Battery = @{ Charge = $power.BatteryLifePercent; AC = [int]$power.PowerLineStatus; Seconds = $power.BatteryLifeRemaining }
                $design = Read-CimData 'SELECT InstanceName,DesignedCapacity,Capabilities FROM BatteryStaticData WHERE Active=TRUE' 'root/wmi'
                $charged = Read-CimData 'SELECT InstanceName,FullChargedCapacity FROM BatteryFullChargedCapacity WHERE Active=TRUE' 'root/wmi'
                if ($detailed) {
                    $cycles = Read-CimData 'SELECT InstanceName,CycleCount FROM BatteryCycleCount WHERE Active=TRUE' 'root/wmi'
                }
                $data.Battery.Packs = foreach ($pack in $design) {
                    $full = $charged | Where-Object { $_.InstanceName -eq $pack.InstanceName }
                    $cycle = $cycles | Where-Object { $_.InstanceName -eq $pack.InstanceName }
                    @{ Design=$pack.DesignedCapacity; Full=$full.FullChargedCapacity; Cycles=$cycle.CycleCount; Relative=($pack.Capabilities -band 0x40000000) }
                }
            }
        } catch { }
    }
    if (!$Section -or 'Storage' -in $Section) {
        $data.LogicalDisk = Read-CimData 'SELECT DeviceID,DriveType,FileSystem,Size,FreeSpace FROM Win32_LogicalDisk WHERE DriveType=3 OR DriveType=2'
        $storage = 'root/Microsoft/Windows/Storage'
        $data.DiskDrive = Read-CimData 'SELECT DeviceId,Model,FriendlyName,Size,MediaType,BusType,HealthStatus,FirmwareVersion FROM MSFT_PhysicalDisk' $storage
        $data.Disks = Read-CimData 'SELECT Number,Model,FriendlyName,Size,BusType,PartitionStyle,HealthStatus,FirmwareVersion,AllocatedSize,PhysicalSectorSize,LogicalSectorSize FROM MSFT_Disk' $storage
        if (!$isHealth -or $isAdmin) {
            $fields = 'DiskNumber,PartitionNumber,DriveLetter,Size,IsSystem,GptType,MbrType'
            if ($isHealth) { $fields += ',AccessPaths' }
            $data.Partitions = Read-CimData "SELECT $fields FROM MSFT_Partition" $storage
        }
        if (!$data.DiskDrive) {
            $data.DiskDrive = if ($data.Disks) { $data.Disks } else { Read-CimData 'SELECT Model,Size,FirmwareRevision FROM Win32_DiskDrive' }
        }
        if (!$isHealth -and $isAdmin) {
            $encrypted = Read-CimData 'SELECT DriveLetter,ProtectionStatus FROM Win32_EncryptableVolume' 'root/cimv2/Security/MicrosoftVolumeEncryption'
            $data.Encryption = foreach ($volume in $encrypted) {
                if ($volume.DriveLetter -notmatch '^[A-Za-z]:$') { continue }
                $conversion = $null
                try {
                    $info = Invoke-CimMethod -InputObject $volume -MethodName GetConversionStatus -OperationTimeoutSec 5 -ErrorAction Stop
                    if ($info.ReturnValue -eq 0) { $conversion = $info.ConversionStatus }
                    else { throw 'Conversion status unavailable' }
                    Set-SourceState $data 'BitLocker (GetConversionStatus)' $conversion
                } catch { Set-SourceState $data 'BitLocker (GetConversionStatus)' $null $_ }
                @{ Drive = $volume.DriveLetter; Protection = $volume.ProtectionStatus; Conversion = $conversion }
            }
            $data.Reliability = foreach ($disk in $data.DiskDrive) {
                if ($null -eq $disk.DeviceId) { continue }
                try {
                    $stats = Storage\Get-StorageReliabilityCounter -PhysicalDisk $disk -ErrorAction Stop
                    Set-SourceState $data 'StorageReliabilityCounter' $stats
                    if ($stats) { @{ Disk = $disk; Stats = $stats } }
                } catch { Set-SourceState $data 'StorageReliabilityCounter' $null $_ }
            }
        }
    }
    if ($isHealth) { return }
    if (!$Section -or 'BIOS' -in $Section -or 'Windows' -in $Section -or 'Monitors' -in $Section) {
        try {
            if (!('LWGAME.Hardware' -as [type])) {
                Add-Type -Namespace LWGAME -Name Hardware -ErrorAction Stop -MemberDefinition @'
[DllImport("kernel32.dll")]
public static extern bool GetFirmwareType(out int type);

[DllImport("powrprof.dll")]
static extern uint PowerGetActiveScheme(IntPtr root, out IntPtr scheme);
[DllImport("kernel32.dll")]
static extern IntPtr LocalFree(IntPtr memory);
public static string ActivePowerPlan() {
    IntPtr scheme;
    if (PowerGetActiveScheme(IntPtr.Zero, out scheme) != 0) return null;
    try {
        return Marshal.PtrToStructure(scheme, typeof(Guid)).ToString();
    } finally { LocalFree(scheme); }
}

// DEVMODEW uses the same fixed layout on 32-bit and 64-bit Windows.
[StructLayout(LayoutKind.Explicit, Size = 220)]
public struct Mode {
    [FieldOffset(68)] public ushort Size;
    [FieldOffset(172)] public int Width;
    [FieldOffset(176)] public int Height;
    [FieldOffset(184)] public int Frequency;
}
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
static extern bool EnumDisplaySettings(string device, int index, ref Mode mode);

[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
struct Device {
    public int Size;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
    public int Flags;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Id;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Key;
}
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
static extern bool EnumDisplayDevices(string device, int index, ref Device monitor, int flags);

[StructLayout(LayoutKind.Sequential)]
struct Point { public int X, Y; }
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
struct MonitorInfo {
    public int Size;
    public Point TopLeft, BottomRight, WorkTopLeft, WorkBottomRight;
    public int Flags;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
}
[DllImport("user32.dll")]
static extern IntPtr MonitorFromPoint(Point point, uint flags);
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);
[DllImport("shcore.dll")]
static extern int GetScaleFactorForMonitor(IntPtr monitor, out int scale);
public static int? ScalePercent(string device, int x, int y) {
    IntPtr monitor = MonitorFromPoint(new Point { X=x, Y=y }, 0);
    MonitorInfo info = new MonitorInfo { Size = Marshal.SizeOf(typeof(MonitorInfo)) };
    if (monitor == IntPtr.Zero || !GetMonitorInfo(monitor, ref info) ||
        !String.Equals(info.Name, device, StringComparison.OrdinalIgnoreCase)) return null;
    int scale;
    // On failure Windows can still supply a fallback percentage.
    if (GetScaleFactorForMonitor(monitor, out scale) != 0 || scale < 100 || scale > 500) return null;
    return scale;
}

public static Mode CurrentMode(string device) {
    Mode mode = new Mode { Size = (ushort)Marshal.SizeOf(typeof(Mode)) };
    return EnumDisplaySettings(device, -1, ref mode) ? mode : new Mode();
}
public static System.Collections.Generic.IEnumerable<string> MonitorIds(string device) {
    Device monitor = new Device { Size = Marshal.SizeOf(typeof(Device)) };
    for (int i = 0; EnumDisplayDevices(device, i, ref monitor, 1); i++) {
        if ((monitor.Flags & 1) != 0) yield return monitor.Id;
    }
}
'@
            }
        } catch { }
    }
    if (!$Section -or 'Windows' -in $Section) {
        try {
            $data.PowerPlan = [LWGAME.Hardware]::ActivePowerPlan()
            Set-SourceState $data 'PowerPlan' $data.PowerPlan
        } catch { Set-SourceState $data 'PowerPlan' $null $_ }
    }
    if (!$Section -or 'Monitors' -in $Section) {
        function Read-Monitors($query) {
            $byId = @{}
            foreach ($monitor in (Read-CimData "$query WHERE Active=TRUE" 'root/wmi')) {
                $key = $monitor.InstanceName -replace '_\d+$',''
                if ($key) { $byId[$key] = $monitor }
            }
            $byId
        }
        $names = Read-Monitors 'SELECT InstanceName,UserFriendlyName,YearOfManufacture FROM WmiMonitorID'
        $sizes = @{}
        if ($detailed) {
            $sizes = Read-Monitors 'SELECT InstanceName,MaxHorizontalImageSize,MaxVerticalImageSize FROM WmiMonitorBasicDisplayParams'
        }
        $ports = Read-Monitors 'SELECT InstanceName,VideoOutputTechnology FROM WmiMonitorConnectionParams'
        # A custom desktop-wide scale may not match any DEVICE_SCALE_FACTOR value.
        $customScale = (Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Desktop' -Name Win8DpiScaling -ErrorAction SilentlyContinue).Win8DpiScaling
        $screens = try { [Windows.Forms.Screen]::AllScreens } catch { Set-SourceState $data 'Screen' $null $_ }
        $data.Monitors = foreach ($screen in $screens) {
            try {
                $display = [LWGAME.Hardware]::CurrentMode($screen.DeviceName)
                $ids = @([LWGAME.Hardware]::MonitorIds($screen.DeviceName))
                $scale = if (!$customScale -and $ids.Count -le 1) {
                    try { [LWGAME.Hardware]::ScalePercent($screen.DeviceName, $screen.Bounds.X, $screen.Bounds.Y) } catch { }
                }
                if (!$ids.Count) { $ids = @('') }
                foreach ($id in $ids) {
                    # Match the monitor interface to its WMI instance, never by enumeration order.
                    $key = ($id -replace '^\\\\\?\\|#\{.*$','').Replace('#','\')
                    @{ Name = (-join [char[]]$names[$key].UserFriendlyName).Trim([char]0).Trim(); Primary = $screen.Primary
                       Width = $display.Width; Height = $display.Height; Frequency = $display.Frequency; ScalePercent = $scale
                       Year = $names[$key].YearOfManufacture; Port = $ports[$key].VideoOutputTechnology
                       WidthCm = $sizes[$key].MaxHorizontalImageSize; HeightCm = $sizes[$key].MaxVerticalImageSize }
                }
            } catch { Set-SourceState $data 'Monitor' $null $_ }
        }
        Set-SourceState $data 'Display' $data.Monitors
    }
    if (!$Section -or 'BIOS' -in $Section) {
        try {
            $mode = 0
            if ([LWGAME.Hardware]::GetFirmwareType([ref]$mode)) { $data.Firmware = $mode }
            Set-SourceState $data 'Firmware' $data.Firmware
        } catch { Set-SourceState $data 'Firmware' $null $_ }
        $state = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -Name UEFISecureBootEnabled -ErrorAction SilentlyContinue
        $data.SecureBoot = $state.UEFISecureBootEnabled
        Set-SourceState $data 'SecureBoot' $data.SecureBoot
        if ($isAdmin) {
            try {
                $data.Tpm = TrustedPlatformModule\Get-Tpm -ErrorAction Stop | Select-Object TpmPresent,TpmReady
                Set-SourceState $data 'TPM' $data.Tpm
            } catch { Set-SourceState $data 'TPM' $null $_ }
            $data.TpmVersion = (Read-CimData 'SELECT SpecVersion FROM Win32_Tpm' 'root/cimv2/Security/MicrosoftTpm').SpecVersion
        }
    }
}

function Format-Capacity($bytes) {
    '{0:0.##} {1}' -f ($bytes / 1GB), $unit
}
function Format-Space($bytes) {
    if ($bytes -ge 1GB) { return Format-Capacity $bytes }
    (LocalText '{0:0.##} МиБ' '{0:0.##} MiB') -f ($bytes / 1MB)
}
function Get-DriverDetails($device) {
    $driver = if ($device.PNPDeviceID -and $data.Drivers) { $data.Drivers[$device.PNPDeviceID] } else { $device }
    $version = if ($detailed -and $driver.DriverVersion -match '^[0-9]+(?:\.[0-9]+)*$') { (LocalText 'Драйвер: ' 'Driver: ') + $driver.DriverVersion }
    $date = if ($detailed -and $driver.DriverDate -is [datetime]) { $driver.DriverDate.ToString('d') }
    @{ Version=$version; Date=$date; Manufacturer=(Format-HardwareName $driver.Manufacturer) }
}
function Format-InfoLine($parts) {
    $line = ($parts | Where-Object { $_ }) -join ' | '
    if ($line) { $line }
}
function Format-InfoTable($rows) {
    $widths = @{}
    foreach ($row in $rows) {
        for ($i = 0; $i -lt $row.Count; $i++) {
            $widths[$i] = [Math]::Max([int]$widths[$i], "$($row[$i])".Length)
        }
    }
    foreach ($row in $rows) {
        if (!($row -join '')) { continue }
        $cells = for ($i = 0; $i -lt $row.Count; $i++) {
            if (!$widths[$i]) { continue }
            $value = if ($row[$i]) { $row[$i] } else { '-' }
            $value.PadRight($widths[$i])
        }
        ($cells -join ' | ').TrimEnd()
    }
}

function Get-WindowsLines($data, $isHealth, $detailed) {
    $os = $data.OperatingSystem
    if ($os.OSArchitecture) { (LocalText 'Разрядность: ' 'Architecture: ') + (Format-HardwareName $os.OSArchitecture) }
    $license = switch ($data.License) {
        0 { LocalText 'Без лицензии' 'Unlicensed' }
        1 { LocalText 'Активирована' 'Activated' }
        { $_ -in 2,3,4,6 } { LocalText 'Льготный период' 'Grace period' }
        5 { LocalText 'Режим уведомлений' 'Notification mode' }
    }
    if ($license) { (LocalText 'Активация Windows: ' 'Windows activation: ') + $license }
    if (!$isHealth) {
        if ($data.ComputerSystem.HypervisorPresent -eq $true) { LocalText 'Гипервизор запущен' 'Hypervisor running' }
        if ($data.ComputerSystem.HypervisorPresent -eq $false) { LocalText 'Гипервизор не запущен' 'Hypervisor not running' }
    } elseif ($detailed) {
        if ($data.Boot.Milliseconds -gt 0 -and $data.Boot.Date -is [datetime]) {
            (LocalText 'Загрузка по журналу ({0}): {1:0.##} с' 'Recorded boot ({0}): {1:0.##} s') -f $data.Boot.Date.ToString('g'), ($data.Boot.Milliseconds / 1000)
        } elseif ($data.BootUnavailable) {
            LocalText 'Журнал загрузки недоступен.' 'The boot log is unavailable.'
        }
    }
    if ($os.InstallDate -is [datetime]) { (LocalText 'Дата установки: ' 'Installed on: ') + $os.InstallDate.ToString('d') }
    if (!$isHealth) {
        if ($os.OSLanguage) {
            try {
                $language = [Globalization.CultureInfo]::GetCultureInfo([int]$os.OSLanguage)
                (LocalText 'Язык Windows: ' 'Windows language: ') + "$($language.DisplayName) ($($language.Name))"
            } catch { }
        }
        if ($data.TimeZone) { (LocalText 'Часовой пояс: ' 'Time zone: ') + (Format-HardwareName $data.TimeZone) }
        if ($data.PowerPlan) {
            $planName = switch (Get-PowerPlanCode $data.PowerPlan) {
                'Balanced' { LocalText 'Сбалансированная' 'Balanced' }
                'HighPerformance' { LocalText 'Высокая производительность' 'High performance' }
                'PowerSaver' { LocalText 'Экономия энергии' 'Power saver' }
                'UltimatePerformance' { LocalText 'Максимальная производительность' 'Ultimate performance' }
                default { LocalText 'Пользовательская' 'Custom' }
            }
            (LocalText 'Схема электропитания: ' 'Power plan: ') + $planName
        }
    }
    if ($isHealth -or $detailed) {
        Format-InfoLine @(
            if ($os.NumberOfProcesses) { (LocalText 'Процессов: ' 'Processes: ') + $os.NumberOfProcesses }
            if ($data.RunningServices) { (LocalText 'Запущено служб: ' 'Running services: ') + $data.RunningServices }
        )
    }
    if ($os.LastBootUpTime -is [datetime]) {
        (LocalText 'Последняя загрузка: ' 'Last boot: ') + $os.LastBootUpTime.ToString('g')
        $now = if ($data.CollectedAt -is [datetime]) { $data.CollectedAt } else { Get-Date }
        $uptime = $now - $os.LastBootUpTime
        if ($uptime.Ticks -ge 0) {
            (LocalText 'Время работы: {0} д {1:00}:{2:00}:{3:00}' 'Uptime: {0} d {1:00}:{2:00}:{3:00}') -f $uptime.Days,$uptime.Hours,$uptime.Minutes,$uptime.Seconds
        }
    }
}

function Add-ComputerSections($sections, $data, $isHealth, $detailed, $admin) {
    $unit = LocalText 'ГиБ' 'GiB'
    $os = $data.OperatingSystem
    $pc = $data.ComputerSystem
    if ($isHealth) {
        $sections[(LocalText 'Нагрузка' 'Resource usage')] = @(Get-ResourceLines $data)
        return
    }
    $bios = $data.BIOS
    $sections[(LocalText 'Компьютер и прошивка' 'Computer and firmware')] = @(
        $computer = Format-InfoName $pc.Manufacturer $pc.Model
        if ($computer) { (LocalText 'Компьютер: ' 'Computer: ') + $computer }
        $chassis = switch ($data.ChassisType) {
            { $_ -in 3,4,6,7 } { LocalText 'Настольный компьютер' 'Desktop' }
            { $_ -in 9,10,14 } { LocalText 'Ноутбук' 'Laptop' }
            13 { LocalText 'Моноблок' 'All-in-one' }
            30 { LocalText 'Планшет' 'Tablet' }
        }
        if ($chassis) { (LocalText 'Тип компьютера: ' 'Computer type: ') + $chassis }
        foreach ($board in $data.BaseBoard) {
            $model = Format-InfoName $board.Manufacturer $board.Product
            if ($model -and $model -ne $computer) { (LocalText 'Материнская плата: ' 'Motherboard: ') + $model }
            $revision = Format-HardwareName $board.Version
            if ($detailed -and $revision) { (LocalText 'Ревизия платы: ' 'Board revision: ') + $revision }
        }
        $version = Format-InfoLine @(
            Format-InfoName $bios.Manufacturer $bios.SMBIOSBIOSVersion
            if ($bios.ReleaseDate -is [datetime]) { $bios.ReleaseDate.ToString('d') }
        )
        if ($version) { "BIOS: $version" }
        if ($detailed -and $bios.SMBIOSMajorVersion -and $null -ne $bios.SMBIOSMinorVersion) { "SMBIOS: $($bios.SMBIOSMajorVersion).$($bios.SMBIOSMinorVersion)" }
        if ($data.Firmware -eq 1) { LocalText 'Режим загрузки: Legacy BIOS' 'Boot mode: Legacy BIOS' }
        if ($data.Firmware -eq 2) { LocalText 'Режим загрузки: UEFI' 'Boot mode: UEFI' }
        if ($data.SecureBoot -eq 1) { LocalText 'Secure Boot: включена' 'Secure Boot: enabled' }
        if ($data.SecureBoot -eq 0) { LocalText 'Secure Boot: отключена' 'Secure Boot: disabled' }
        if ($admin) {
            if ($data.Tpm.TpmPresent -eq $false) { LocalText 'TPM: не обнаружен' 'TPM: not detected' }
            elseif ($data.Tpm.TpmPresent -or $data.TpmVersion) {
                Format-InfoLine @(
                    if ($data.TpmVersion -match '^(\d+\.\d+)\b') { "TPM $($matches[1])" }
                    else { LocalText 'TPM: обнаружен' 'TPM: present' }
                    if ($data.Tpm.TpmReady -eq $true) { LocalText 'Готов к работе' 'Ready' }
                    if ($data.Tpm.TpmReady -eq $false) { LocalText 'Не готов к работе' 'Not ready' }
                )
            }
        }
    )
    $sections[(LocalText 'Процессор' 'Processor')] = @(
        foreach ($cpu in $data.Processor) {
            Format-InfoLine @(
                Format-HardwareName $cpu.Name
                $counts = @(
                    if ($cpu.NumberOfCores -gt 0) { (LocalText 'ядер ' 'cores ') + $cpu.NumberOfCores }
                    if ($cpu.NumberOfLogicalProcessors -gt 0) { (LocalText 'потоков ' 'threads ') + $cpu.NumberOfLogicalProcessors }
                )
                $counts -join ', '
            )
            if ($detailed -and $null -ne $cpu.LoadPercentage -and $cpu.LoadPercentage -in 0..100) {
                (LocalText 'Загрузка: {0}%' 'Load: {0}%') -f $cpu.LoadPercentage
            }
            Format-InfoLine @(
                foreach ($level in 'L2','L3') {
                    $size = $cpu."$($level)CacheSize"
                    if ($size -gt 0) { (LocalText 'Кэш {0}: {1:0.##} МиБ' '{0} cache: {1:0.##} MiB') -f $level, ($size / 1024) }
                }
            )
            Format-InfoLine @(
                if ($cpu.MaxClockSpeed -gt 0) { (LocalText 'Максимальная частота: {0} МГц' 'Maximum clock: {0} MHz') -f $cpu.MaxClockSpeed }
                $socket = Format-HardwareName $cpu.SocketDesignation
                if ($socket) { (LocalText 'Сокет: ' 'Socket: ') + $socket }
                if ($cpu.VirtualizationFirmwareEnabled -eq $true) { LocalText 'Виртуализация в BIOS: включена' 'Firmware virtualization: enabled' }
                elseif ($cpu.VirtualizationFirmwareEnabled -eq $false -and !$pc.HypervisorPresent) { LocalText 'Виртуализация в BIOS: отключена' 'Firmware virtualization: disabled' }
            )
            if ($detailed) {
                Format-InfoLine @(
                    $arch = @{ '0'='x86'; '5'='ARM'; '6'='IA64'; '9'='x64'; '12'='ARM64' }[[string]$cpu.Architecture]
                    if ($arch) { (LocalText 'Архитектура: ' 'Architecture: ') + $arch }
                    if ($cpu.VMMonitorModeExtensions -or $cpu.VirtualizationFirmwareEnabled) { LocalText 'Виртуализация поддерживается' 'Virtualization supported' }
                    elseif ($cpu.VMMonitorModeExtensions -eq $false -and !$pc.HypervisorPresent) { LocalText 'Виртуализация не заявлена' 'Virtualization not reported' }
                    if ($cpu.SecondLevelAddressTranslationExtensions -eq $true) { LocalText 'SLAT поддерживается' 'SLAT supported' }
                )
            }
        }
    )
    $sections[(LocalText 'Оперативная память' 'Memory')] = @(
        $modules = @($data.PhysicalMemory | Where-Object { $_ })
        $memory = $modules | ForEach-Object { if ($_.Capacity -gt 0) { $_.Capacity } } | Measure-Object -Sum
        if ($memory.Count -and $memory.Count -eq $modules.Count) {
            (LocalText 'Установлено: ' 'Installed: ') + (Format-Capacity $memory.Sum)
        } elseif ($pc.TotalPhysicalMemory -gt 0) {
            (LocalText 'Доступно Windows: ' 'Usable by Windows: ') + (Format-Capacity $pc.TotalPhysicalMemory)
        }
        if ($detailed) { Get-MemoryUsage $os }
        $slots = ($data.PhysicalMemoryArray | ForEach-Object { $_.MemoryDevices } | Measure-Object -Sum).Sum
        if ($modules.Count -and $slots -ge $modules.Count) {
            (LocalText 'Слоты: занято {0}, свободно {1}' 'Slots: {0} used, {1} free') -f $modules.Count, ($slots - $modules.Count)
        }
        $limits = $data.PhysicalMemoryArray | ForEach-Object { if ($_.MaxCapacityEx -gt 0) { $_.MaxCapacityEx } } | Measure-Object -Sum
        if ($limits.Count -and $limits.Count -eq @($data.PhysicalMemoryArray).Count -and $limits.Sum * 1KB -ge $memory.Sum) {
            (LocalText 'Максимум по данным BIOS: ' 'Firmware memory limit: ') + (Format-Capacity ($limits.Sum * 1KB))
        }
        if ($detailed -and $data.PhysicalMemoryArray -and !($data.PhysicalMemoryArray | Where-Object { $_.MemoryErrorCorrection -notin 5,6 })) {
            LocalText 'Коррекция ошибок по данным BIOS: ECC' 'Firmware-reported error correction: ECC'
        }
        $locations = @($modules | ForEach-Object { Format-HardwareName $_.DeviceLocator })
        $banks = @($modules | ForEach-Object { Format-HardwareName $_.BankLabel })
        $types = @{ 18='DDR'; 19='DDR2'; 24='DDR3'; 26='DDR4'; 27='LPDDR'; 28='LPDDR2'; 29='LPDDR3'; 30='LPDDR4'; 34='DDR5'; 35='LPDDR5' }
        $forms = @{ 8='DIMM'; 12='SO-DIMM'; 21='BGA'; 22='FPBGA'; 23='LGA' }
        Format-InfoTable @(
            $index = 0
            foreach ($module in $modules) {
                $index++
                $location = Format-HardwareName $module.DeviceLocator
                if ($location -and @($locations -eq $location).Count -gt 1) {
                    $bank = Format-HardwareName $module.BankLabel
                    if ($bank -and @($banks -eq $bank).Count -eq 1) { $location = $bank }
                    else { $location = (LocalText 'Модуль ' 'Module ') + $index }
                }
                $capacity = if ($module.Capacity -gt 0) { Format-Capacity $module.Capacity }
                $type = if ($module.SMBIOSMemoryType) { $types[[int]$module.SMBIOSMemoryType] }
                        else { $types[[int]$module.MemoryType] }
                $speed = if ($module.ConfiguredClockSpeed -gt 0 -and $module.ConfiguredClockSpeed -lt 65535) {
                    (LocalText '{0} МТ/с' '{0} MT/s') -f $module.ConfiguredClockSpeed
                }
                $rated = if ($detailed -and $module.Speed -gt 0 -and $module.Speed -lt 65535) { (LocalText 'Номинал: {0} МТ/с' 'Rated: {0} MT/s') -f $module.Speed }
                $voltage = if ($module.ConfiguredVoltage -gt 0 -and $module.ConfiguredVoltage -lt 65535) { (LocalText '{0:0.###} В' '{0:0.###} V') -f ($module.ConfiguredVoltage / 1000) }
                $factor = if ($detailed) { $forms[[int]$module.FormFactor] }
                $width = if ($detailed -and $module.DataWidth -gt 0 -and $module.DataWidth -lt 65535) { (LocalText 'Шина: {0} бит' 'Data width: {0} bits') -f $module.DataWidth }
                ,@($location, $capacity, $type, $speed, $factor,
                    (Format-HardwareName $module.Manufacturer), (Format-HardwareName $module.PartNumber), $rated, $voltage, $width)
            }
        )
    )
}

function Get-ResourceLines($data) {
    foreach ($cpu in $data.Processor) {
        if ($null -ne $cpu.LoadPercentage -and $cpu.LoadPercentage -in 0..100) {
            (LocalText 'Загрузка процессора: {0}%' 'CPU load: {0}%') -f $cpu.LoadPercentage
        }
    }
    $usage = Get-MemoryUsage $data.OperatingSystem
    if ($usage) { (LocalText 'Память | ' 'Memory | ') + $usage }
}

function Get-MemoryUsage($os) {
    $total = $os.TotalVisibleMemorySize
    $free = $os.FreePhysicalMemory
    if ($total -gt 0 -and $null -ne $free -and $free -ge 0 -and $free -le $total) {
        $used = $total - $free
        (LocalText 'Занято: {0} ({1:0.#}%) | Свободно: {2}' 'In use: {0} ({1:0.#}%) | Free: {2}') -f (Format-Capacity ($used * 1KB)), (100.0 * $used / $total), (Format-Capacity ($free * 1KB))
    }
}

function Add-PeripheralSections($sections, $data, $detailed) {
    $unit = LocalText 'ГиБ' 'GiB'
    $battery = $data.Battery
    $sections[(LocalText 'Аккумулятор' 'Battery')] = @(
        if ($detailed) {
            if ($null -ne $battery.Charge -and $battery.Charge -ge 0 -and $battery.Charge -le 1) {
                (LocalText 'Заряд: {0:0}%' 'Charge: {0:0}%') -f (100 * $battery.Charge)
            }
            if ($battery.AC -eq 1) { LocalText 'Питание от сети' 'Plugged in' }
            if ($battery.AC -eq 0) {
                LocalText 'Питание от аккумулятора' 'On battery'
                if ($battery.Seconds -gt 0) {
                    (LocalText 'Осталось примерно {0} мин' 'Estimated time remaining: {0} min') -f [Math]::Ceiling($battery.Seconds / 60)
                }
            }
        }
        Format-InfoTable @(
            foreach ($pack in $battery.Packs) {
                $design = if ($pack.Design -gt 0 -and $pack.Design -lt [uint32]::MaxValue) { $pack.Design }
                $full = if ($pack.Full -gt 0 -and $pack.Full -lt [uint32]::MaxValue) { $pack.Full }
                $rated = if ($design -and !$pack.Relative) { (LocalText 'Проектная ёмкость: {0} мВт·ч' 'Design: {0} mWh') -f $design }
                $actual = if ($full -and !$pack.Relative) { (LocalText 'Полная ёмкость: {0} мВт·ч' 'Full charge: {0} mWh') -f $full }
                $wear = if ($detailed -and $full -and $design) { (LocalText 'Оценка износа: {0:0.#}%' 'Estimated wear: {0:0.#}%') -f [Math]::Max(0.0, 100.0 - 100.0 * $full / $design) }
                $cycles = if ($detailed -and $pack.Cycles -gt 0 -and $pack.Cycles -lt [uint32]::MaxValue) { (LocalText 'Циклов: ' 'Cycles: ') + $pack.Cycles }
                ,@($rated,$actual,$wear,$cycles)
            }
        )
    )
    $sections[(LocalText 'Видеокарты' 'Graphics adapters')] = @(Format-InfoTable @(
        foreach ($gpu in $data.VideoController) {
            $memory = if ($gpu.VideoMemoryBytes -gt 0) { Format-Space $gpu.VideoMemoryBytes }
            $driver = if ($gpu.DriverVersion -match '^[0-9]+(?:\.[0-9]+)*$') { (LocalText 'Драйвер: ' 'Driver: ') + $gpu.DriverVersion }
            $date = if ($gpu.DriverDate -is [datetime]) { $gpu.DriverDate.ToString('d') }
            ,@((Format-HardwareName $gpu.Name), $memory, $driver, $date)
        }
    ))
    if ($data.Sound) {
        $sections[(LocalText 'Звуковые устройства' 'Sound devices')] = @(Format-InfoTable @(
            foreach ($sound in $data.Sound) {
                $driver = Get-DriverDetails $sound
                ,@((Format-HardwareName $sound.Name), $driver.Version, $driver.Date)
            }
        ))
    }
    $sections[(LocalText 'Мониторы' 'Monitors')] = @(Format-InfoTable @(
        $internal = LocalText 'Встроенный' 'Internal'
        $ports = @{ '0'='VGA'; '4'='DVI'; '5'='HDMI'; '6'='LVDS'; '10'='DisplayPort'; '11'='eDP'; '15'='Miracast'; '2147483648'=$internal }
        foreach ($monitor in $data.Monitors) {
            $resolution = if ($monitor.Width -gt 0 -and $monitor.Height -gt 0) { "$($monitor.Width) x $($monitor.Height)" }
            $refresh = if ($monitor.Frequency -gt 1) { (LocalText '{0} Гц' '{0} Hz') -f $monitor.Frequency }
            $scale = if ($monitor.ScalePercent -ge 100 -and $monitor.ScalePercent -le 500) { "$($monitor.ScalePercent)%" }
            $primary = if ($monitor.Primary) { LocalText 'Основной' 'Primary' }
            $dimensions = if ($detailed -and $monitor.WidthCm -gt 0 -and $monitor.HeightCm -gt 0) {
                $diagonal = [Math]::Sqrt($monitor.WidthCm * $monitor.WidthCm + $monitor.HeightCm * $monitor.HeightCm) / 2.54
                (LocalText '{0} x {1} см (~{2:0.#}″)' '{0} x {1} cm (~{2:0.#}″)') -f $monitor.WidthCm,$monitor.HeightCm,$diagonal
            }
            $year = if ($detailed -and $monitor.Year -ge 1990 -and $monitor.Year -le (Get-Date).Year) { [string]$monitor.Year }
            ,@((Format-HardwareName $monitor.Name), $resolution, $refresh, $scale, $primary, $ports[[string]$monitor.Port], $dimensions, $year)
        }
    ))
    $sections[(LocalText 'Сетевые адаптеры' 'Network adapters')] = @(Format-InfoTable @(
        foreach ($adapter in $data.Network) {
            $name = Format-HardwareName $adapter.InterfaceDescription
            $driver = Get-DriverDetails $adapter
            if (!$detailed) { ,@($name, $driver.Manufacturer); continue }
            $state = switch ($adapter.MediaConnectState) {
                1 { LocalText 'Подключён' 'Connected' }
                2 { LocalText 'Нет связи' 'Disconnected' }
            }
            $receive = $adapter.ReceiveLinkSpeed
            $send = $adapter.TransmitLinkSpeed
            $rx = if ($adapter.MediaConnectState -eq 1 -and $receive -gt 0 -and $receive -lt [uint64]::MaxValue) {
                (LocalText 'Приём: {0:0.###} Мбит/с' 'Receive: {0:0.###} Mbps') -f ($receive / 1000000)
            }
            $tx = if ($adapter.MediaConnectState -eq 1 -and $send -gt 0 -and $send -lt [uint64]::MaxValue) {
                (LocalText 'Передача: {0:0.###} Мбит/с' 'Send: {0:0.###} Mbps') -f ($send / 1000000)
            }
            ,@($name, $state, $rx, $tx, $driver.Manufacturer, $driver.Version, $driver.Date)
        }
    ))
}

# Importing Storage can replace numeric CIM codes with display strings such as SATA.
function Get-StorageCode($row, $field) {
    if ($row.CimInstanceProperties -and $row.CimInstanceProperties[$field]) {
        return $row.CimInstanceProperties[$field].Value
    }
    $row.$field
}

function Find-StorageDisk($disk, $disks) {
    if ($null -ne $disk.PartitionStyle -or $null -eq $disk.DeviceId -or !$disk.Size) { return }
    # Storage providers can list disks in different orders and reuse model names.
    $matched = @($disks | Where-Object {
        [string]$_.Number -eq [string]$disk.DeviceId -and $_.Size -eq $disk.Size -and (Get-StorageCode $_ 'BusType') -eq (Get-StorageCode $disk 'BusType') -and
        (($disk.FriendlyName -and $_.FriendlyName -eq $disk.FriendlyName) -or ($disk.Model -and $_.Model -eq $disk.Model))
    })
    if ($matched.Count -eq 1) { $matched[0] }
}

function Get-InventorySettings($data) {
    # Never export powercfg output or the original page file paths.
    $settings = [ordered]@{}
    if ($data.Crash) { $settings.Crash = Select-InventoryFields $data.Crash 'DebugInfoType AutoReboot' }
    if ($null -ne $data.ComputerSystem.AutomaticManagedPagefile) {
        $settings.AutomaticManagedPagefile = $data.ComputerSystem.AutomaticManagedPagefile
    }
    $settings.PageFiles = @(foreach ($file in $data.PageFiles) {
        $page = [ordered]@{}
        if ($file.Name -match '^[A-Za-z]:') { $page.Drive = $matches[0] }
        foreach ($key in 'AllocatedBaseSize','CurrentUsage','PeakUsage') {
            if ($file.$key -is [ValueType] -and $file.$key -ge 0) { $page[$key] = $file.$key }
        }
        if ($page.Count) { [pscustomobject]$page }
    })
    # Only the first block of powercfg /a lists available states.
    $available, $unavailable = $data.Sleep -split '\r?\n(?:[ \t]*\r?\n|(?=[ \t]*(?:The following sleep states are not available|В данной системе недоступны)))',2
    if ($available -match '(?i)^\s*(?:В данной системе доступны следующие состояния спящего режима|The following sleep states are available on this system):') {
        $settings.SleepStates = @(foreach ($line in ($available -split '\r?\n')) {
            if ($line -match '\b(S[0-3])\b') { $matches[1] }
            if ($line.Trim() -in 'Hybrid Sleep','Гибридный спящий режим') { 'Hybrid' }
        })
        $hibernate = '(?im)^\s*(Hibernate|Гибернация)\s*$'
        $startup = '(?im)^\s*(Fast Startup|Быстрый запуск)\s*$'
        if ($available -match $hibernate) { $settings.Hibernation = $true }
        elseif ($unavailable -match $hibernate) { $settings.Hibernation = $false }
        if ($available -match $startup) {
            $settings.FastStartupAvailable = $true
            if ($data.FastBoot -in 0,1) { $settings.FastBoot = [int]$data.FastBoot }
        } elseif ($unavailable -match $startup) { $settings.FastStartupAvailable = $false }
    }
    [pscustomobject]$settings
}

function Add-WindowsSettings($sections, $settings) {
    if (!$settings) { return }
    $sections[(LocalText 'После системного сбоя' 'System failure settings')] = @(
        $dump = switch ($settings.Crash.DebugInfoType) {
            0 { LocalText 'отключён' 'disabled' }
            1 { LocalText 'полный' 'complete' }
            2 { LocalText 'ядра' 'kernel' }
            3 { LocalText 'малый' 'small' }
            7 { LocalText 'автоматический' 'automatic' }
        }
        if ($dump) { (LocalText 'Дамп памяти: ' 'Memory dump: ') + $dump }
        if ($settings.Crash.AutoReboot -eq $true) { LocalText 'Автоматическая перезагрузка включена' 'Automatic restart enabled' }
        if ($settings.Crash.AutoReboot -eq $false) { LocalText 'Автоматическая перезагрузка отключена' 'Automatic restart disabled' }
    )
    $sections[(LocalText 'Сон и запуск' 'Sleep and startup')] = @(
        $modes = foreach ($mode in $settings.SleepStates) {
            if ($mode -eq 'Hybrid') { LocalText 'Гибридный сон' 'Hybrid sleep' } else { $mode }
        }
        if ($modes) { (LocalText 'Режимы сна: ' 'Sleep states: ') + ($modes -join ', ') }
        if ($settings.Hibernation -eq $true) { LocalText 'Гибернация доступна' 'Hibernation available' }
        elseif ($settings.Hibernation -eq $false) { LocalText 'Гибернация недоступна' 'Hibernation unavailable' }
        if ($settings.FastStartupAvailable -eq $false) { LocalText 'Быстрый запуск недоступен' 'Fast startup unavailable' }
        elseif ($settings.FastBoot -eq 1) { LocalText 'Быстрый запуск включён' 'Fast startup enabled' }
        elseif ($settings.FastBoot -eq 0) { LocalText 'Быстрый запуск отключён' 'Fast startup disabled' }
    )
    $sections[(LocalText 'Файл подкачки' 'Page file')] = @(
        if ($null -ne $settings.AutomaticManagedPagefile) {
            if ($settings.AutomaticManagedPagefile) { LocalText 'Автоматическое управление: включено' 'Automatic management: enabled' }
            else { LocalText 'Автоматическое управление: отключено' 'Automatic management: disabled' }
        }
        Format-InfoTable @(
            foreach ($file in $settings.PageFiles) {
                $size = if ($file.AllocatedBaseSize -ge 0) { (LocalText 'Размер: {0} МиБ' 'Size: {0} MiB') -f $file.AllocatedBaseSize }
                $current = if ($file.CurrentUsage -ge 0) { (LocalText 'Занято: {0} МиБ' 'In use: {0} MiB') -f $file.CurrentUsage }
                $peak = if ($file.PeakUsage -ge 0) { (LocalText 'Пик: {0} МиБ' 'Peak: {0} MiB') -f $file.PeakUsage }
                ,@($file.Drive, $size, $current, $peak)
            }
        )
    )
}

function Get-InventoryStorage($data, $detailed, $admin) {
    $drives = foreach ($disk in ($data.DiskDrive | Sort-Object Number, { $_.DeviceId -as [int] })) {
        $item = Select-InventoryFields $disk 'Number Model Size MediaType BusType PartitionStyle HealthStatus' 'FirmwareVersion FirmwareRevision'
        $other = Find-StorageDisk $disk $data.Disks
        if (!$disk.Model -or !$disk.Model.Trim()) {
            $model = Format-HardwareName $other.Model
            if (!$model) { $model = Format-HardwareName $disk.FriendlyName }
            if ($model) {
                if (!$item) { $item = [pscustomobject]@{} }
                $item | Add-Member -NotePropertyName Model -NotePropertyValue $model
            }
        }
        if (!$item) { continue }
        if ($other) {
            $item | Add-Member -Force -NotePropertyMembers @{
                Number=$other.Number
                PartitionStyle=Get-StorageCode $other 'PartitionStyle'
                DiskHealthStatus=Get-StorageCode $other 'HealthStatus'
            }
        }
        if ($admin) {
            $entry = $data.Reliability | Where-Object { [object]::ReferenceEquals($_.Disk,$disk) }
            $stats = [ordered]@{}
            if ($entry.Stats.Temperature -gt 0 -and $entry.Stats.Temperature -lt 255) { $stats.Temperature = $entry.Stats.Temperature }
            if ($item.MediaType -eq 4 -and $entry.Stats.Wear -ge 0 -and $entry.Stats.Wear -le 100) { $stats.Wear = $entry.Stats.Wear }
            if ($detailed) {
                foreach ($key in 'PowerOnHours','ReadErrorsTotal','WriteErrorsTotal','ReadErrorsCorrected','ReadErrorsUncorrected','WriteErrorsCorrected','WriteErrorsUncorrected') {
                    if ($entry.Stats.$key -is [ValueType] -and $entry.Stats.$key -ge 0) { $stats[$key] = $entry.Stats.$key }
                }
            }
            if ($stats.Count) { $item | Add-Member -NotePropertyName Stats -NotePropertyValue ([pscustomobject]$stats) }
        }
        $item
    }
    $volumes = foreach ($volume in $data.LogicalDisk) {
        if ($volume.DeviceID -match '^[A-Z]:$') { Select-InventoryFields $volume 'DeviceID DriveType FileSystem Size FreeSpace' }
    }
    $types = @{ 'c12a7328-f81f-11d2-ba4b-00a0c93ec93b'='EFI'; 'e3c9e316-0b5c-4db8-817d-f92df00215ae'='MSR'; 'de94bba4-06d1-4d40-a16a-bfd50179d6ac'='Recovery' }
    [pscustomobject]@{
        Drives = @($drives)
        Disks = @(if ($detailed) { Select-InventoryFields $data.Disks 'Number Size AllocatedSize PhysicalSectorSize LogicalSectorSize' })
        Partitions = @(Select-InventoryFields ($data.Partitions | Where-Object { $_.DriveLetter -match '^[A-Z]$' }) 'DiskNumber PartitionNumber DriveLetter')
        SystemPartitions = @(foreach ($part in $data.Partitions) {
            $kind = $types[([string]$part.GptType).Trim('{}')]
            if (!$part.GptType -and $part.MbrType -eq 0xEF) { $kind = 'EFI' }
            if (!$part.GptType -and $part.MbrType -eq 0x27) { $kind = 'Utility' }
            if ($kind -and $null -ne $part.DiskNumber -and $part.PartitionNumber) {
                [pscustomobject]@{ Kind=$kind; DiskNumber=$part.DiskNumber; PartitionNumber=$part.PartitionNumber; Size=$part.Size; IsSystem=$part.IsSystem }
            }
        })
        Encryption = @(if ($admin) {
            Select-InventoryFields ($data.Encryption | Where-Object { $_.Drive -match '^[A-Z]:$' }) 'Drive Protection Conversion'
        })
        Volumes = @($volumes)
        SystemDrive = if ($data.OperatingSystem.SystemDrive -match '^[A-Z]:$') { $data.OperatingSystem.SystemDrive }
    }
}

function Add-StorageSections($sections, $storage, $isHealth, $detailed) {
    $unit = LocalText 'ГиБ' 'GiB'
    $problems = @()
    $diskLabel = LocalText 'Диск ' 'Disk '
    $sections[(LocalText 'Накопители' 'Physical drives')] = @(Format-InfoTable @(
        $media = @{ '3'='HDD'; '4'='SSD'; '5'='SCM' }
        $bus = @{ '1'='SCSI'; '3'='ATA'; '7'='USB'; '8'='RAID'; '9'='iSCSI'; '10'='SAS'; '11'='SATA'; '12'='SD'; '13'='MMC'; '17'='NVMe' }
        $styles = @{ '1'='MBR'; '2'='GPT' }
        $health = @{ '0'=(LocalText 'Исправен' 'Healthy'); '1'=(LocalText 'Предупреждение' 'Warning'); '2'=(LocalText 'Неисправен' 'Unhealthy') }
        foreach ($disk in $storage.Drives) {
            $model = Format-HardwareName $disk.Model
            $size = if ($disk.Size -gt 0) { Format-Capacity $disk.Size }
            $style = $disk.PartitionStyle
            $number = $disk.Number
            $otherStatus = $disk.DiskHealthStatus
            $label = if ($null -ne $number) { $diskLabel + $number }
            $statusText = $health[[string]$disk.HealthStatus]
            $otherHealth = $health[[string]$otherStatus]
            $conflict = $otherHealth -and $statusText -and $otherHealth -ne $statusText
            if ($conflict) { $statusText = "MSFT_PhysicalDisk: $statusText, MSFT_Disk: $otherHealth" }
            if (!$statusText -and $otherHealth) { $statusText = "MSFT_Disk: $otherHealth" }
            if ($isHealth) {
                if ($conflict -or $disk.HealthStatus -in 1,2 -or $otherStatus -in 1,2) {
                    $device = if ($label) { $label } elseif ($model) { $model } else { LocalText 'Накопитель' 'Drive' }
                    $problems += ,@($device, $statusText)
                }
                continue
            }
            $version = if ($disk.FirmwareVersion) { $disk.FirmwareVersion } else { $disk.FirmwareRevision }
            $firmware = if ($detailed -and $version) { (LocalText 'Прошивка: ' 'Firmware: ') + (Format-HardwareName $version) }
            ,@($label, $model, $media[[string]$disk.MediaType], $bus[[string]$disk.BusType], $size, $styles[[string]$style], $statusText, $firmware)
        }
    ))
    if (!$isHealth -and $detailed) {
        $sections[(LocalText 'Секторы и нераспределённое место' 'Sectors and unallocated space')] = @(Format-InfoTable @(
            foreach ($disk in ($storage.Disks | Sort-Object Number)) {
                if ($null -eq $disk.Number) { continue }
                $logical = if ($disk.LogicalSectorSize -gt 0) { (LocalText 'Логический: {0} Б' 'Logical: {0} B') -f $disk.LogicalSectorSize }
                $physical = if ($disk.PhysicalSectorSize -gt 0) { (LocalText 'Физический: {0} Б' 'Physical: {0} B') -f $disk.PhysicalSectorSize }
                $space = if ($disk.Size -gt 0 -and $disk.AllocatedSize -ge 0 -and $disk.AllocatedSize -le $disk.Size) {
                    (LocalText 'Не распределено: ' 'Unallocated: ') + (Format-Space ($disk.Size - $disk.AllocatedSize))
                }
                if ($logical -or $physical -or $space) { ,@(($diskLabel + $disk.Number), $logical, $physical, $space) }
            }
        ))
    }
    $sections[(LocalText 'Локальные тома' 'Local volumes')] = @(Format-InfoTable @(
        foreach ($volume in ($storage.Volumes | Sort-Object { $_.DeviceID })) {
            if ($volume.DeviceID -notmatch '^[A-Z]:$' -or (!$volume.Size -and !$volume.FileSystem)) { continue }
            $total = if ($volume.Size -gt 0) { (LocalText 'Всего: ' 'Total: ') + (Format-Capacity $volume.Size) }
            $free = if ($volume.FreeSpace -ge 0 -and ($null -eq $volume.Size -or $volume.FreeSpace -le $volume.Size)) {
                (LocalText 'Свободно: ' 'Free: ') + (Format-Capacity $volume.FreeSpace)
            }
            if ($free -and $total) {
                $percent = 100.0 * $volume.FreeSpace / $volume.Size
                if ($percent -lt 10 -and [math]::Round($percent,1) -eq 10) { $free += ' (<10%)' }
                else { $free += ' ({0:0.#}%)' -f $percent }
                if ($isHealth -and $volume.DriveType -eq 3 -and $percent -lt 10) {
                    $problems += ,@(((LocalText 'Том ' 'Volume ') + $volume.DeviceID), $free)
                }
            }
            if ($isHealth) { continue }
            $parts = @($storage.Partitions | Where-Object { $_.DriveLetter -match '^[A-Za-z]$' -and "$($_.DriveLetter):" -eq $volume.DeviceID })
            $label = if ($parts.Count -eq 1 -and $null -ne $parts[0].DiskNumber) { $diskLabel + $parts[0].DiskNumber }
            $part = if ($parts.Count -eq 1 -and $parts[0].PartitionNumber) { (LocalText 'Раздел ' 'Partition ') + $parts[0].PartitionNumber }
            $windowsVolume = if ($storage.SystemDrive -and $volume.DeviceID -eq $storage.SystemDrive) { 'Windows' }
            $fs = if ($volume.FileSystem -match '^[a-z0-9._-]{1,16}$') { $volume.FileSystem }
            ,@($volume.DeviceID, $label, $part, $fs, $total, $free, $windowsVolume)
        }
    ))
    if ($isHealth) { return ,$problems }

    $sections[(LocalText 'Служебные разделы' 'System partitions')] = @(Format-InfoTable @(
        foreach ($part in ($storage.SystemPartitions | Sort-Object DiskNumber,PartitionNumber)) {
            $kind = $part.Kind
            if ($kind -eq 'Recovery') { $kind = LocalText 'Восстановление' 'Recovery' }
            if ($kind -eq 'Utility') { $kind = LocalText 'Служебный (0x27)' 'Utility (0x27)' }
            if ($kind -eq 'EFI' -and $part.IsSystem) { $kind = LocalText 'EFI (системный)' 'EFI (system)' }
            $size = if ($part.Size -gt 0) { Format-Space $part.Size }
            ,@(($diskLabel + $part.DiskNumber), ((LocalText 'Раздел ' 'Partition ') + $part.PartitionNumber), $kind, $size)
        }
    ))
    $monitored = @($storage.Drives | Where-Object { $_.Stats })
    $sections[(LocalText 'Показатели накопителей' 'Drive statistics')] = @(Format-InfoTable @(
        foreach ($item in $monitored) {
            $stats = $item.Stats
            $temperature = if ($stats.Temperature) { "$($stats.Temperature) °C" }
            $wear = if ($null -ne $stats.Wear) {
                (LocalText 'Износ: {0}%' 'Wear: {0}%') -f $stats.Wear
            }
            $hours = if ($detailed -and $stats.PowerOnHours -ge 0) { (LocalText 'Наработка: {0} ч' 'Power-on: {0} h') -f $stats.PowerOnHours }
            $read = if ($detailed -and $stats.ReadErrorsTotal -ge 0) { (LocalText 'Ошибки чтения: ' 'Read errors: ') + $stats.ReadErrorsTotal }
            $write = if ($detailed -and $stats.WriteErrorsTotal -ge 0) { (LocalText 'Ошибки записи: ' 'Write errors: ') + $stats.WriteErrorsTotal }
            if ($temperature -or $wear -or $hours -or $read -or $write) {
                ,@($(if ($null -ne $item.Number) { $diskLabel + $item.Number } else { $item.Model }), $temperature, $wear, $hours, $read, $write)
            }
        }
    ))
    if ($detailed) {
        $sections[(LocalText 'Ошибки накопителей' 'Drive errors')] = @(Format-InfoTable @(
            foreach ($item in $monitored) {
                foreach ($op in 'Read','Write') {
                    $corrected = $item.Stats."$($op)ErrorsCorrected"
                    $uncorrected = $item.Stats."$($op)ErrorsUncorrected"
                    if ($corrected -lt 0 -and $uncorrected -lt 0) { continue }
                    $action = if ($op -eq 'Read') { LocalText 'Чтение' 'Read' } else { LocalText 'Запись' 'Write' }
                    $fixed = if ($corrected -ge 0) { (LocalText 'Исправлено: ' 'Corrected: ') + $corrected }
                    $failed = if ($uncorrected -ge 0) { (LocalText 'Не исправлено: ' 'Uncorrected: ') + $uncorrected }
                    ,@($(if ($null -ne $item.Number) { $diskLabel + $item.Number } else { $item.Model }), $action, $fixed, $failed)
                }
            }
        ))
    }
    $sections['BitLocker'] = @(Format-InfoTable @(
        $states = @(
            LocalText 'Не зашифрован' 'Decrypted'
            LocalText 'Зашифрован' 'Encrypted'
            LocalText 'Идёт шифрование' 'Encrypting'
            LocalText 'Идёт расшифровка' 'Decrypting'
            LocalText 'Шифрование приостановлено' 'Encryption paused'
            LocalText 'Расшифровка приостановлена' 'Decryption paused'
        )
        foreach ($entry in ($storage.Encryption | Sort-Object Drive)) {
            $state = if ($null -ne $entry.Conversion -and $entry.Conversion -in 0..5) { $states[$entry.Conversion] }
            $protection = switch ($entry.Protection) {
                0 { LocalText 'Защита отключена' 'Protection off' }
                1 { LocalText 'Защита включена' 'Protection on' }
            }
            if (!$state -and !$protection) {
                ,@('-', '?', (LocalText 'Шифрование и защита неизвестны' 'Encryption and protection unknown'))
                continue
            }
            if (!$state) { $state = LocalText 'Шифрование неизвестно' 'Encryption unknown' }
            if (!$protection) { $protection = LocalText 'Защита неизвестна' 'Protection unknown' }
            if ($entry.Drive -match '^[A-Z]:$') { ,@($entry.Drive, $state, $protection) }
        }
    ))
    return ,$problems
}

function Format-InventorySections($sections) {
    foreach ($section in $sections.GetEnumerator()) {
        if ($section.Value.Count) { "[$($section.Key)]`r`n" + ($section.Value -join "`r`n") }
    }
}

# Copy only scalar properties. CIM objects carry host names and instance paths.
function Select-InventoryFields($rows, $fields, $extra) {
    if ($detailed -and $extra) { $fields += " $extra" }
    foreach ($row in $rows) {
        if (!$row) { continue }
        $item = [ordered]@{}
        foreach ($field in $fields.Split(' ')) {
            $value = if ($field -in 'MediaType','BusType','PartitionStyle','HealthStatus') {
                Get-StorageCode $row $field
            } else { $row.$field }
            if ($value -is [string]) {
                if ($field -eq 'DriverVersion') {
                    if ($value -notmatch '^[0-9]+(?:\.[0-9]+)*$') { continue }
                } else {
                    $value = Format-HardwareName $value
                    if (!$value) { continue }
                }
            } elseif ($value -isnot [ValueType]) { continue }
            $item[$field] = $value
        }
        if ($item.Count) { [pscustomobject]$item }
    }
}

function Get-InventoryDevices($devices, $fields) {
    foreach ($device in $devices) {
        $item = Select-InventoryFields $device $fields 'MediaConnectState ReceiveLinkSpeed TransmitLinkSpeed'
        if (!$item) { continue }
        if ($device.PNPDeviceID -and $data.Drivers) {
            $driver = Select-InventoryFields $data.Drivers[$device.PNPDeviceID] 'Manufacturer' 'DriverVersion DriverDate'
            if ($driver) { $item | Add-Member -NotePropertyMembers ([ordered]@{
                Manufacturer=$driver.Manufacturer; DriverVersion=$driver.DriverVersion; DriverDate=$driver.DriverDate
            }) }
        }
        $item
    }
}

function ConvertTo-Inventory($data, $Section, $detailed, $version, $isAdmin) {
    $result = [ordered]@{ Detailed=[bool]$detailed }
    if (!$Section -or 'Windows' -in $Section) {
        $result.Windows = [pscustomobject]@{
            CollectedAt = $data.CollectedAt
            Version = Select-InventoryFields $version 'ProductName CurrentBuildNumber InstallationType DisplayVersion ReleaseId UBR'
            System = Select-InventoryFields $data.OperatingSystem 'OSArchitecture InstallDate OSLanguage LastBootUpTime' 'NumberOfProcesses'
            RunningServices = $(if ($detailed) { $data.RunningServices })
            Settings = $(if ($detailed) { Get-InventorySettings $data })
            HypervisorPresent = $data.ComputerSystem.HypervisorPresent
            License = $data.License
            TimeZone = Format-HardwareName $data.TimeZone
            PowerPlan = Get-PowerPlanCode $data.PowerPlan
        }
    }
    if (!$Section -or 'Computer' -in $Section) {
        $result.Computer = Select-InventoryFields $data.ComputerSystem 'Manufacturer Model'
        if ($data.ChassisType -is [ValueType]) {
            if (!$result.Computer) { $result.Computer = [pscustomobject]@{} }
            $result.Computer | Add-Member -NotePropertyName ChassisType -NotePropertyValue $data.ChassisType
        }
    }
    if (!$Section -or 'Motherboard' -in $Section) {
        $result.Motherboard = @(Select-InventoryFields $data.BaseBoard 'Manufacturer Product' 'Version')
    }
    if (!$Section -or 'BIOS' -in $Section) {
        $result.BIOS = [pscustomobject]@{
            Vendor = Select-InventoryFields $data.BIOS 'Manufacturer SMBIOSBIOSVersion ReleaseDate' 'SMBIOSMajorVersion SMBIOSMinorVersion'
            Firmware = $data.Firmware
            SecureBoot = $data.SecureBoot
            Tpm = $(if ($isAdmin) { Select-InventoryFields $data.Tpm 'TpmPresent TpmReady' })
            TpmVersion = if ($isAdmin -and $data.TpmVersion -match '^(\d+\.\d+)\b') { $matches[1] }
        }
    }
    if (!$Section -or 'Processor' -in $Section) {
        $result.Processor = @(Select-InventoryFields $data.Processor 'Name NumberOfCores NumberOfLogicalProcessors L2CacheSize L3CacheSize MaxClockSpeed SocketDesignation VirtualizationFirmwareEnabled' 'Architecture VMMonitorModeExtensions SecondLevelAddressTranslationExtensions LoadPercentage')
        if ($data.ComputerSystem.HypervisorPresent) {
            foreach ($cpu in $result.Processor) {
                # A running hypervisor can mask these capabilities.
                foreach ($field in 'VirtualizationFirmwareEnabled','VMMonitorModeExtensions','SecondLevelAddressTranslationExtensions') {
                    if ($cpu.$field -eq $false) { $cpu.PSObject.Properties.Remove($field) }
                }
            }
        }
    }
    if (!$Section -or 'Memory' -in $Section) {
        $result.Memory = [pscustomobject]@{
            TotalPhysicalMemory = $data.ComputerSystem.TotalPhysicalMemory
            Usage = $(if ($detailed) { Select-InventoryFields $data.OperatingSystem 'TotalVisibleMemorySize FreePhysicalMemory' })
            Modules = @(Select-InventoryFields $data.PhysicalMemory 'Capacity DeviceLocator BankLabel SMBIOSMemoryType MemoryType ConfiguredClockSpeed Manufacturer PartNumber ConfiguredVoltage' 'FormFactor Speed DataWidth')
            Arrays = @(Select-InventoryFields $data.PhysicalMemoryArray 'MemoryDevices MaxCapacityEx' 'MemoryErrorCorrection')
        }
    }
    if (!$Section -or 'Battery' -in $Section) {
        $result.Battery = @(Select-InventoryFields $data.Battery.Packs 'Design Full Relative' 'Cycles')
        if ($detailed) { $result.BatteryStatus = Select-InventoryFields $data.Battery 'AC Charge Seconds' }
    }
    if (!$Section -or 'Graphics' -in $Section) {
        $result.Graphics = @(Select-InventoryFields $data.VideoController 'Name VideoMemoryBytes DriverVersion DriverDate')
    }
    if (!$Section -or 'Monitors' -in $Section) {
        $result.Monitors = @(Select-InventoryFields $data.Monitors 'Name Primary Width Height Frequency ScalePercent Port' 'Year WidthCm HeightCm')
    }
    if (!$Section -or 'Storage' -in $Section) {
        $result.Storage = Get-InventoryStorage $data $detailed $isAdmin
    }
    if (!$Section -or 'Network' -in $Section) {
        $result.Network = @(Get-InventoryDevices $data.Network 'InterfaceDescription')
    }
    if (($detailed -and !$Section) -or 'Sound' -in $Section) {
        $result.Sound = @(Get-InventoryDevices $data.Sound 'Name')
    }
    if ($data.Sources) { $result.Sources = $data.Sources.Clone() }
    [pscustomobject]$result
}

function Get-LWSystemInfo {
    [CmdletBinding()]
    param(
        [ValidateSet('Windows','Computer','Motherboard','BIOS','Processor','Memory','Battery','Graphics','Sound','Monitors','Storage','Network')]
        [ValidateNotNullOrEmpty()][string[]]$Section,
        [switch]$Detailed
    )
    $data = @{}
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    $isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Read-LWInventory $data $isAdmin $false $Detailed $Section
    $version = if (!$Section -or 'Windows' -in $Section) {
        Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    }
    ConvertTo-Inventory $data $Section $Detailed $version $isAdmin
}

function Format-LWSystemInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]$InputObject,
        [ValidateSet('ru','en')][string]$Language = $(if ($PSUICulture -like 'ru*') { 'ru' } else { 'en' })
    )
    process {
        $ru = $Language -eq 'ru'
        $info = $InputObject
        $detailed = $info.Detailed
        $data = @{
            CollectedAt = $info.Windows.CollectedAt
            ChassisType = $info.Computer.ChassisType
            OperatingSystem = $info.Windows.System
            TimeZone = $info.Windows.TimeZone
            License = $info.Windows.License
            PowerPlan = $info.Windows.PowerPlan
            RunningServices = $info.Windows.RunningServices
            ComputerSystem = @{
                Model = $info.Computer.Model
                Manufacturer = $info.Computer.Manufacturer
                TotalPhysicalMemory = $info.Memory.TotalPhysicalMemory
                HypervisorPresent = $info.Windows.HypervisorPresent
            }
            BaseBoard = $info.Motherboard
            BIOS = $info.BIOS.Vendor
            Firmware = $info.BIOS.Firmware
            SecureBoot = $info.BIOS.SecureBoot
            Tpm = $info.BIOS.Tpm
            TpmVersion = $info.BIOS.TpmVersion
            Processor = $info.Processor
            PhysicalMemory = $info.Memory.Modules
            PhysicalMemoryArray = $info.Memory.Arrays
            Battery = @{ Packs=$info.Battery; AC=$info.BatteryStatus.AC; Charge=$info.BatteryStatus.Charge; Seconds=$info.BatteryStatus.Seconds }
            VideoController = $info.Graphics
            Monitors = $info.Monitors
            Sound = $info.Sound
            Network = $info.Network
        }
        $sections = [ordered]@{}
        $sections['Windows'] = @(
            if ($info.Windows.Version.CurrentBuildNumber) { Get-WindowsLabel $info.Windows.Version }
            Get-WindowsLines $data $false $detailed
        )
        if ($detailed) { Add-WindowsSettings $sections $info.Windows.Settings }
        $data.OperatingSystem = $info.Memory.Usage
        Add-ComputerSections $sections $data $false $detailed $true
        Add-PeripheralSections $sections $data $detailed
        [void](Add-StorageSections $sections $info.Storage $false $detailed)
        $sections[(LocalText 'Источники' 'Sources')] = @(Get-SourceLines $info.Sources $detailed)
        (Format-InventorySections $sections) -join "`r`n`r`n"
    }
}

if ($ExecutionContext.SessionState.Module) {
    # Only the interactive CMD launcher calls this. Importing the module stays silent.
    function Show-InventoryMenu($info, $text, $folder) {
        $ru = $PSUICulture -like 'ru*'
        $menu = LocalText '[1] Сохранить TXT   [2] Сохранить JSON   [3] Копировать текст   [0] Выход' '[1] Save TXT   [2] Save JSON   [3] Copy text   [0] Exit'
        while ($true) {
            Write-Host "`n$menu"
            $choice = [Console]::ReadLine()
            if ($null -eq $choice -or $choice -eq '0') { return }
            if ($choice -eq '3') {
                try {
                    Set-Clipboard -Value $text -ErrorAction Stop
                    Write-Host (LocalText 'Отчёт скопирован в буфер обмена.' 'Report copied to the clipboard.')
                } catch { Write-Host (LocalText 'Не удалось скопировать отчёт.' 'Could not copy the report.') }
                continue
            }
            if ($choice -notin '1','2') { continue }
            try {
                $extension = if ($choice -eq '1') { 'txt' } else { 'json' }
                $content = if ($choice -eq '1') { $text } else { $info | ConvertTo-Json -Depth 6 }
                $path = [IO.Path]::Combine($folder, ('SystemInfo-{0:yyyyMMdd-HHmmss-fff}.{1}' -f (Get-Date), $extension))
                $stream = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
                try {
                    $bytes = [Text.Encoding]::UTF8.GetBytes($content)
                    $stream.Write($bytes, 0, $bytes.Length)
                } finally { $stream.Dispose() }
                Write-Host ((LocalText 'Сохранено в ' 'Saved to ') + $path)
            } catch { Write-Host (LocalText 'Не удалось сохранить отчёт рядом с SystemInfo.cmd.' 'Could not save the report beside SystemInfo.cmd.') }
        }
    }

    Export-ModuleMember -Function Get-LWSystemInfo, Format-LWSystemInfo
}
