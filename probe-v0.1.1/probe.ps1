<#
.SYNOPSIS
LLM+ AutoProfiler hardware probe for Windows.

.DESCRIPTION
Collects a privacy-filtered hardware profile and runtime snapshot.
The script does not install software, download models, change settings,
send telemetry, or read documents.

Outputs:
  hardware_profile.json
  hardware_report.md

Compatible with Windows PowerShell 5.1 and PowerShell 7 on Windows.

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\probe.ps1

.EXAMPLE
powershell -ExecutionPolicy Bypass -File .\probe.ps1 -OutputDirectory .\result
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$OutputDirectory,

    [Parameter(Mandatory = $false)]
    [string]$OutputPath,

    [Parameter(Mandatory = $false)]
    [string]$ReportPath,

    [Parameter(Mandatory = $false)]
    [switch]$NoReport,

    [Parameter(Mandatory = $false)]
    [switch]$Quiet
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:ProbeVersion = '0.1.1'
$script:Warnings = New-Object System.Collections.ArrayList
$script:Sources = New-Object System.Collections.ArrayList

function Add-ProbeWarning {
    param([Parameter(Mandatory = $true)][string]$Message)
    if (-not $script:Warnings.Contains($Message)) {
        [void]$script:Warnings.Add($Message)
    }
}

function Add-ProbeSource {
    param([Parameter(Mandatory = $true)][string]$Source)
    if (-not $script:Sources.Contains($Source)) {
        [void]$script:Sources.Add($Source)
    }
}

function ConvertTo-Int64OrNull {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '' -or "$Value" -eq 'N/A') {
        return $null
    }
    try {
        return [int64][math]::Round([double]$Value)
    }
    catch {
        return $null
    }
}

function ConvertTo-PositiveInt64OrNull {
    param($Value)
    $converted = ConvertTo-Int64OrNull $Value
    if ($null -eq $converted -or $converted -le 0) {
        return $null
    }
    return $converted
}

function ConvertTo-DoubleOrNull {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '' -or "$Value" -eq 'N/A') {
        return $null
    }
    try {
        return [double]::Parse(
            "$Value",
            [System.Globalization.CultureInfo]::InvariantCulture
        )
    }
    catch {
        try { return [double]$Value }
        catch { return $null }
    }
}

function Get-SafeCim {
    param(
        [Parameter(Mandatory = $true)][string]$ClassName,
        [string]$Filter
    )
    try {
        if ($Filter) {
            return @(Get-CimInstance -ClassName $ClassName -Filter $Filter -ErrorAction Stop)
        }
        return @(Get-CimInstance -ClassName $ClassName -ErrorAction Stop)
    }
    catch {
        Add-ProbeWarning "CIM class $ClassName could not be read: $($_.Exception.Message)"
        return @()
    }
}

function Get-ObjectPropertyOrNull {
    param(
        $InputObject,
        [Parameter(Mandatory = $true)][string]$Name
    )
    if ($null -eq $InputObject) { return $null }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-RegistryValueOrNull {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Name
    )
    try {
        $item = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop
        return $item.$Name
    }
    catch {
        return $null
    }
}

function Format-GiB {
    param($Bytes)
    if ($null -eq $Bytes) { return 'unknown' }
    return ('{0:N2} GiB' -f ([double]$Bytes / 1GB))
}

function Get-CpuInstructionSets {
    param($WindowsBuild)

    $result = [ordered]@{
        sse4_1   = $null
        sse4_2   = $null
        avx      = $null
        avx2     = $null
        fma      = $null
        f16c     = $null
        avx512   = $null
        avx_vnni = $null
        amx      = $null
    }

    if ($null -eq $WindowsBuild -or [int]$WindowsBuild -lt 19041) {
        Add-ProbeWarning 'CPU instruction detection through IsProcessorFeaturePresent requires Windows build 19041 or newer. AVX values are unknown.'
        return $result
    }

    try {
        if (-not ('LlmPlusNativeMethods' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class LlmPlusNativeMethods
{
    [DllImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool IsProcessorFeaturePresent(uint processorFeature);
}
'@
        }

        # Microsoft processor feature constants from winnt.h:
        # PF_SSE4_1 37, PF_SSE4_2 38, PF_AVX 39, PF_AVX2 40,
        # PF_AVX512F 41. There is no PF constant for FMA or F16C,
        # so those fields stay null instead of being guessed.
        $result.sse4_1 = [bool][LlmPlusNativeMethods]::IsProcessorFeaturePresent(37)
        $result.sse4_2 = [bool][LlmPlusNativeMethods]::IsProcessorFeaturePresent(38)
        $result.avx = [bool][LlmPlusNativeMethods]::IsProcessorFeaturePresent(39)
        $result.avx2 = [bool][LlmPlusNativeMethods]::IsProcessorFeaturePresent(40)
        $result.avx512 = [bool][LlmPlusNativeMethods]::IsProcessorFeaturePresent(41)
        Add-ProbeSource 'windows_is_processor_feature_present'
    }
    catch {
        Add-ProbeWarning "CPU instruction detection failed: $($_.Exception.Message)"
    }

    return $result
}

function Get-CommandVersion {
    param(
        [Parameter(Mandatory = $true)][string]$CommandName,
        [string[]]$VersionArguments = @('--version')
    )

    $command = Get-Command $CommandName -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if ($null -eq $command) {
        return [ordered]@{
            present = $false
            version = $null
        }
    }

    $version = $null
    if ($command.Source -like '*\WindowsApps\python*.exe') {
        return [ordered]@{
            present = $false
            version = $null
        }
    }
    try {
        $output = & $command.Source @VersionArguments 2>&1 |
            Select-Object -First 3
        $text = (($output | ForEach-Object { "$_" }) -join ' ').Trim()
        $text = $text -replace "`0", ''
        if ($text -match '(\d+(?:\.\d+){1,4}(?:[-+][0-9A-Za-z.-]+)?)') {
            $version = $Matches[1]
        }
    }
    catch {
        $version = $null
    }

    return [ordered]@{
        present = $true
        version = $version
    }
}

function Get-GpuVendor {
    param([string]$Name)
    if ($Name -match 'NVIDIA|GeForce|Quadro|Tesla|RTX|GTX') { return 'nvidia' }
    if ($Name -match 'AMD|Radeon|ATI') { return 'amd' }
    if ($Name -match 'Intel|Iris|UHD Graphics|HD Graphics|Arc') { return 'intel' }
    if ($Name -match 'Qualcomm|Adreno') { return 'qualcomm' }
    return 'unknown'
}

function Get-GpuKind {
    param(
        [string]$Name,
        [string]$Vendor
    )
    if ($Name -match 'Microsoft Basic|Remote Display|Virtual|VMware|Hyper-V') {
        return 'virtual'
    }
    if ($Vendor -eq 'nvidia') { return 'discrete' }
    if ($Vendor -eq 'intel' -and $Name -notmatch 'Arc') { return 'integrated' }
    if ($Vendor -eq 'amd' -and $Name -match 'Radeon RX|Radeon Pro|FirePro') {
        return 'discrete'
    }
    if ($Vendor -eq 'amd' -and $Name -match 'Vega|Radeon Graphics') {
        return 'integrated'
    }
    return 'unknown'
}

function Get-GpuBackends {
    param([string]$Vendor)
    switch ($Vendor) {
        'nvidia' { return @('cuda', 'vulkan', 'directml') }
        'amd' { return @('vulkan', 'directml') }
        'intel' { return @('vulkan', 'directml') }
        default { return @('directml') }
    }
}

function Get-DisplayRegistryMemory {
    param([string]$AdapterName)

    $classPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    try {
        $keys = Get-ChildItem -LiteralPath $classPath -ErrorAction Stop |
            Where-Object { $_.PSChildName -match '^\d{4}$' }

        foreach ($key in $keys) {
            $driverDesc = Get-RegistryValueOrNull -Path $key.PSPath -Name 'DriverDesc'
            if ($driverDesc -and $AdapterName -and
                ($driverDesc -eq $AdapterName -or $AdapterName -like "*$driverDesc*" -or $driverDesc -like "*$AdapterName*")) {

                $dedicated = Get-RegistryValueOrNull -Path $key.PSPath -Name 'HardwareInformation.qwMemorySize'
                if ($null -eq $dedicated) {
                    $dedicated = Get-RegistryValueOrNull -Path $key.PSPath -Name 'HardwareInformation.MemorySize'
                }

                return ConvertTo-Int64OrNull $dedicated
            }
        }
    }
    catch {
        Add-ProbeWarning "Display adapter registry memory could not be read: $($_.Exception.Message)"
    }

    return $null
}

function Get-NvidiaSmiData {
    $command = Get-Command 'nvidia-smi.exe' -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if ($null -eq $command) {
        $knownPath = Join-Path $env:SystemRoot 'System32\nvidia-smi.exe'
        if (Test-Path -LiteralPath $knownPath) {
            $commandPath = $knownPath
        }
        else {
            return @()
        }
    }
    else {
        $commandPath = $command.Source
    }

    $queries = @(
        'index,name,driver_version,memory.total,memory.used,memory.free,utilization.gpu,temperature.gpu,power.draw,compute_cap',
        'index,name,driver_version,memory.total,memory.used,memory.free,utilization.gpu,temperature.gpu,power.draw'
    )

    foreach ($query in $queries) {
        try {
            $lines = @(& $commandPath "--query-gpu=$query" '--format=csv,noheader,nounits' 2>$null)
            if ($LASTEXITCODE -ne 0 -or $lines.Count -eq 0) {
                continue
            }

            $items = New-Object System.Collections.ArrayList
            foreach ($line in $lines) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                $parts = @($line -split ',' | ForEach-Object { $_.Trim() })
                if ($parts.Count -lt 9) { continue }

                $computeCapability = $null
                if ($parts.Count -ge 10 -and $parts[9] -match '^\d+\.\d+$') {
                    $computeCapability = $parts[9]
                }

                [void]$items.Add([ordered]@{
                    index = ConvertTo-Int64OrNull $parts[0]
                    name = $parts[1]
                    driver_version = $parts[2]
                    memory_total_mib = ConvertTo-DoubleOrNull $parts[3]
                    memory_used_mib = ConvertTo-DoubleOrNull $parts[4]
                    memory_free_mib = ConvertTo-DoubleOrNull $parts[5]
                    utilization_percent = ConvertTo-DoubleOrNull $parts[6]
                    temperature_c = ConvertTo-DoubleOrNull $parts[7]
                    power_w = ConvertTo-DoubleOrNull $parts[8]
                    compute_capability = $computeCapability
                })
            }

            if ($items.Count -gt 0) {
                Add-ProbeSource 'nvidia_smi_nvml'
                return @($items)
            }
        }
        catch {
            continue
        }
    }

    Add-ProbeWarning 'nvidia-smi was found but GPU data could not be queried.'
    return @()
}

function Get-StorageProfile {
    $storage = New-Object System.Collections.ArrayList
    $systemDrive = $env:SystemDrive
    $volumeIndex = 0

    $physicalDisks = @()
    try {
        $physicalDisks = @(Get-PhysicalDisk -ErrorAction Stop)
        Add-ProbeSource 'windows_storage_cmdlets'
    }
    catch {
        Add-ProbeWarning "Get-PhysicalDisk failed: $($_.Exception.Message)"
    }

    try {
        $volumes = @(Get-Volume -ErrorAction Stop |
            Where-Object {
                $_.DriveLetter -and
                $_.DriveType -eq 'Fixed' -and
                $null -ne $_.Size -and
                [int64]$_.Size -gt 0
            } |
            Sort-Object DriveLetter)

        foreach ($volume in $volumes) {
            $volumeIndex++
            $drive = "$($volume.DriveLetter):"
            $label = if ($drive -eq $systemDrive) { 'system' } else { "volume_$volumeIndex" }
            $mediaType = 'unknown'

            try {
                $partition = Get-Partition -DriveLetter $volume.DriveLetter -ErrorAction Stop |
                    Select-Object -First 1
                if ($null -ne $partition) {
                    $disk = Get-Disk -Number $partition.DiskNumber -ErrorAction Stop |
                        Select-Object -First 1
                    $physical = $physicalDisks |
                        Where-Object {
                            "$($_.DeviceId)" -eq "$($partition.DiskNumber)" -or
                            $_.FriendlyName -eq $disk.FriendlyName
                        } |
                        Select-Object -First 1

                    $busType = if ($null -ne $physical) { "$($physical.BusType)" } else { "$($disk.BusType)" }
                    $physicalMedia = if ($null -ne $physical) { "$($physical.MediaType)" } else { '' }

                    if ($busType -match 'NVMe') {
                        $mediaType = 'nvme_ssd'
                    }
                    elseif ($physicalMedia -match 'SSD') {
                        $mediaType = 'sata_ssd'
                    }
                    elseif ($physicalMedia -match 'HDD') {
                        $mediaType = 'hdd'
                    }
                    elseif ($busType -match 'USB') {
                        $mediaType = 'removable'
                    }
                }
            }
            catch {
                Add-ProbeWarning "Storage media type for $label could not be determined."
            }

            $filesystem = Get-ObjectPropertyOrNull -InputObject $volume -Name 'FileSystem'
            if (-not $filesystem) {
                $filesystem = Get-ObjectPropertyOrNull -InputObject $volume -Name 'FileSystemType'
            }

            [void]$storage.Add([ordered]@{
                volume_label = $label
                free_bytes = [int64]$volume.SizeRemaining
                total_bytes = [int64]$volume.Size
                media_type = $mediaType
                filesystem = if ($filesystem) { "$filesystem" } else { $null }
                sequential_read_mb_s_measured = $null
            })
        }
    }
    catch {
        Add-ProbeWarning "Get-Volume failed, falling back to Win32_LogicalDisk: $($_.Exception.Message)"
    }

    if ($storage.Count -eq 0) {
        $logicalDisks = Get-SafeCim -ClassName 'Win32_LogicalDisk' -Filter 'DriveType=3'
        foreach ($disk in $logicalDisks) {
            $volumeIndex++
            $label = if ("$($disk.DeviceID)" -eq $systemDrive) { 'system' } else { "volume_$volumeIndex" }
            [void]$storage.Add([ordered]@{
                volume_label = $label
                free_bytes = [int64](ConvertTo-Int64OrNull $disk.FreeSpace)
                total_bytes = [int64](ConvertTo-Int64OrNull $disk.Size)
                media_type = 'unknown'
                filesystem = if ($disk.FileSystem) { "$($disk.FileSystem)" } else { $null }
                sequential_read_mb_s_measured = $null
            })
        }
    }

    return @($storage)
}

function Get-HeavyProcessCategories {
    $categories = New-Object System.Collections.ArrayList

    try {
        $names = @(Get-Process -ErrorAction Stop |
            Select-Object -ExpandProperty ProcessName -Unique)

        $map = [ordered]@{
            browser = @('chrome', 'msedge', 'firefox', 'brave', 'opera', 'vivaldi', 'arc')
            ide = @('code', 'devenv', 'idea64', 'pycharm64', 'webstorm64', 'clion64', 'rider64', 'cursor')
            video_editor = @('Adobe Premiere Pro', 'Resolve', 'Vegas', 'AfterFX')
            virtual_machine = @('vmware', 'vmwp', 'VirtualBox', 'VBoxHeadless', 'qemu-system-x86_64')
            other_gpu_app = @('obs64', 'blender', 'UnrealEditor', 'Unity')
        }

        foreach ($category in $map.Keys) {
            foreach ($processName in $map[$category]) {
                if ($names -contains $processName) {
                    [void]$categories.Add($category)
                    break
                }
            }
        }
    }
    catch {
        Add-ProbeWarning "Heavy process categories could not be determined: $($_.Exception.Message)"
    }

    return @($categories)
}

function Get-PreliminaryRecommendation {
    param(
        [int64]$RamBytes,
        $BestVramBytes,
        $Avx2,
        [int]$PhysicalCores
    )

    $ramGiB = [double]$RamBytes / 1GB
    $vramGiB = if ($null -eq $BestVramBytes) { 0 } else { [double]$BestVramBytes / 1GB }

    if ($Avx2 -eq $false) {
        return [ordered]@{
            profile = 'retrieval_only'
            summary = 'AVX2 не обнаружен. Генеративная автономность не обещается. Возможны локальный retrieval, классификация и облачный резерв.'
            layers = @('retrieval')
        }
    }

    if ($null -eq $Avx2) {
        return [ordered]@{
            profile = 'unknown_cpu'
            summary = 'Поддержка AVX2 не подтверждена. Сначала нужна проверка CPU или обновление Windows.'
            layers = @('retrieval')
        }
    }

    if ($ramGiB -ge 15 -and $vramGiB -ge 7.5) {
        return [ordered]@{
            profile = 'old_pc_strong'
            summary = 'Предварительно доступны local-fast, local-smart и local-smart-plus. Нужна калибровка скорости и качества.'
            layers = @('local-fast 3B', 'local-smart 7B', 'local-smart-plus 8B', 'retrieval')
        }
    }

    if ($ramGiB -ge 15 -and $vramGiB -ge 3.5) {
        return [ordered]@{
            profile = 'reference_old_pc'
            summary = 'Предварительно доступны local-fast и local-smart. Модель 7B на 4 GiB VRAM будет работать с частичным GPU offload.'
            layers = @('local-fast 3B', 'local-smart 7B partial offload', 'retrieval')
        }
    }

    if ($ramGiB -ge 15 -and $vramGiB -ge 1.5) {
        return [ordered]@{
            profile = 'lite_gpu_assist'
            summary = 'Предварительно доступны лёгкие локальные слои. Тяжёлые задачи уйдут в fallback.'
            layers = @('local-fast 1.5B or 3B', 'retrieval')
        }
    }

    if ($ramGiB -ge 15) {
        return [ordered]@{
            profile = 'cpu_offline'
            summary = 'Предварительно возможен CPU контур для коротких атомарных задач и ночной очереди.'
            layers = @('local-fast 1.5B', 'local-smart 3B CPU', 'retrieval')
        }
    }

    if ($ramGiB -ge 7.5) {
        return [ordered]@{
            profile = 'lite_cpu_or_gpu'
            summary = 'Предварительно возможен только лёгкий контур. RAM является главным ограничением.'
            layers = @('local-fast 1.5B', 'retrieval')
        }
    }

    return [ordered]@{
        profile = 'retrieval_terminal'
        summary = 'Оперативной памяти мало для надёжного генеративного контура. Рекомендуется retrieval узел.'
        layers = @('retrieval')
    }
}

function Write-Utf8File {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )

    $directory = Split-Path -Parent $Path
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }

    $temporaryPath = "$Path.tmp-$([guid]::NewGuid().ToString('N'))"
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($temporaryPath, $Content, $encoding)
    Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
}

if ($env:OS -ne 'Windows_NT') {
    throw 'LLM+ AutoProfiler probe.ps1 must run on Windows.'
}

$scriptDirectory = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path $scriptDirectory 'output'
}
if (-not $OutputPath) {
    $OutputPath = Join-Path $OutputDirectory 'hardware_profile.json'
}
if (-not $ReportPath) {
    $ReportPath = Join-Path $OutputDirectory 'hardware_report.md'
}

$now = [DateTime]::UtcNow
$nowText = $now.ToString('yyyy-MM-ddTHH:mm:ssZ')

Add-ProbeSource 'windows_cim'

$osCim = Get-SafeCim -ClassName 'Win32_OperatingSystem' | Select-Object -First 1
$computerCim = Get-SafeCim -ClassName 'Win32_ComputerSystem' | Select-Object -First 1
$cpuCimItems = @(Get-SafeCim -ClassName 'Win32_Processor')
$memoryCimItems = @(Get-SafeCim -ClassName 'Win32_PhysicalMemory')
$pageFileItems = @(Get-SafeCim -ClassName 'Win32_PageFileUsage')
$videoCimItems = @(Get-SafeCim -ClassName 'Win32_VideoController')
$batteryItems = @(Get-SafeCim -ClassName 'Win32_Battery')

$windowsRegistryPath = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$windowsBuild = ConvertTo-Int64OrNull (
    Get-RegistryValueOrNull -Path $windowsRegistryPath -Name 'CurrentBuildNumber'
)
if ($null -eq $windowsBuild -and $null -ne $osCim) {
    $windowsBuild = ConvertTo-Int64OrNull $osCim.BuildNumber
}

$windowsVersion = Get-RegistryValueOrNull -Path $windowsRegistryPath -Name 'DisplayVersion'
if (-not $windowsVersion) {
    $windowsVersion = Get-RegistryValueOrNull -Path $windowsRegistryPath -Name 'ReleaseId'
}
if (-not $windowsVersion -and $null -ne $osCim) {
    $windowsVersion = "$($osCim.Version)"
}

$windowsEdition = Get-RegistryValueOrNull -Path $windowsRegistryPath -Name 'EditionID'
if (-not $windowsEdition -and $null -ne $osCim) {
    $windowsEdition = "$($osCim.Caption)"
}

$architecture = switch ($env:PROCESSOR_ARCHITECTURE) {
    'AMD64' { 'x86_64' }
    'ARM64' { 'arm64' }
    'x86' { 'x86' }
    default { 'unknown' }
}

# wsl.exe exists on many Windows installs without a working WSL2
# distribution, so its mere presence does not prove WSL2. The value
# is resolved after the runtime version check below.
$wslAvailable = $null

$powerPlan = $null
try {
    $powerOutput = & powercfg.exe /getactivescheme 2>$null
    if ($powerOutput -match '\(([^)]+)\)\s*$') {
        $powerPlan = $Matches[1].Trim()
    }
    Add-ProbeSource 'windows_powercfg'
}
catch {
    Add-ProbeWarning "Active power plan could not be read: $($_.Exception.Message)"
}

$onAcPower = $null
if ($batteryItems.Count -gt 0) {
    # Win32_Battery BatteryStatus: 1 discharging, 2 AC power,
    # 3 fully charged, 4 low, 5 critical, 6 charging,
    # 7 charging and high, 8 charging and low,
    # 9 charging and critical, 10 undefined, 11 partially charged.
    # Charging and fully charged states also mean AC is connected.
    # A charging laptop must not be reported as running on battery.
    $acStates = @(2, 3, 6, 7, 8, 9)
    $batteryStates = @(1, 4, 5)
    if (@($batteryItems | Where-Object { $acStates -contains [int]$_.BatteryStatus }).Count -gt 0) {
        $onAcPower = $true
    }
    elseif (@($batteryItems | Where-Object { $batteryStates -contains [int]$_.BatteryStatus }).Count -gt 0) {
        $onAcPower = $false
    }
    else {
        $onAcPower = $null
    }
}
else {
    Add-ProbeWarning 'No battery was reported. AC power state is unknown.'
}

$physicalCores = 0
$logicalProcessors = 0
foreach ($cpuItem in $cpuCimItems) {
    $physicalCores += [int](ConvertTo-Int64OrNull $cpuItem.NumberOfCores)
    $logicalProcessors += [int](ConvertTo-Int64OrNull $cpuItem.NumberOfLogicalProcessors)
}
if ($physicalCores -lt 1) { $physicalCores = [Environment]::ProcessorCount }
if ($logicalProcessors -lt 1) { $logicalProcessors = [Environment]::ProcessorCount }

$cpuFirst = $cpuCimItems | Select-Object -First 1
$cpuVendor = $null
$cpuModel = $null
$cpuFamily = $null
$cpuModelId = $null
$cpuStepping = $null
$cpuBaseClock = $null
$cpuMaxClock = $null
$cacheL2Bytes = $null
$cacheL3Bytes = $null

if ($null -ne $cpuFirst) {
    $cpuModel = ("$($cpuFirst.Name)").Trim()
    if (-not $cpuModel) { $cpuModel = $null }
    switch ("$($cpuFirst.Manufacturer)") {
        'GenuineIntel' { $cpuVendor = 'Intel' }
        'AuthenticAMD' { $cpuVendor = 'AMD' }
        default {
            $cpuVendor = ("$($cpuFirst.Manufacturer)").Trim()
            if (-not $cpuVendor) { $cpuVendor = $null }
        }
    }
    $cpuMaxClock = ConvertTo-PositiveInt64OrNull $cpuFirst.MaxClockSpeed
    # Win32_Processor has no base clock field. CurrentClockSpeed is a
    # momentary value and must not be stored as the base clock.
    $cpuBaseClock = $null
    # Caption normally looks like: Intel64 Family 6 Model 158 Stepping 10
    $cpuCaption = "$($cpuFirst.Caption)"
    if ($cpuCaption -match 'Family\s+(\d+)\s+Model\s+(\d+)\s+Stepping\s+(\d+)') {
        $cpuFamily = [int]$Matches[1]
        $cpuModelId = [int]$Matches[2]
        $cpuStepping = [int]$Matches[3]
    }

    $l2 = ConvertTo-Int64OrNull $cpuFirst.L2CacheSize
    $l3 = ConvertTo-Int64OrNull $cpuFirst.L3CacheSize
    if ($null -ne $l2 -and $l2 -gt 0) { $cacheL2Bytes = $l2 * 1024 }
    if ($null -ne $l3 -and $l3 -gt 0) { $cacheL3Bytes = $l3 * 1024 }
}

$instructionSets = Get-CpuInstructionSets -WindowsBuild $windowsBuild
if ($null -ne $instructionSets.avx2) {
    Add-ProbeWarning 'FMA and F16C are not measured by this probe. Their profile values are null and must not be assumed from AVX2.'
}

$memoryModules = New-Object System.Collections.ArrayList
[int64]$installedRamBytes = 0

foreach ($module in $memoryCimItems) {
    $capacity = ConvertTo-Int64OrNull $module.Capacity
    if ($null -eq $capacity) { continue }
    $installedRamBytes += $capacity

    $memoryType = switch ([int](ConvertTo-Int64OrNull $module.SMBIOSMemoryType)) {
        20 { 'DDR' }
        21 { 'DDR2' }
        24 { 'DDR3' }
        26 { 'DDR4' }
        34 { 'DDR5' }
        default { $null }
    }

    $formFactor = switch ([int](ConvertTo-Int64OrNull $module.FormFactor)) {
        8 { 'DIMM' }
        12 { 'SODIMM' }
        default { $null }
    }

    [void]$memoryModules.Add([ordered]@{
        capacity_bytes = $capacity
        speed_mt_s = ConvertTo-PositiveInt64OrNull $module.Speed
        configured_speed_mt_s = ConvertTo-PositiveInt64OrNull $module.ConfiguredClockSpeed
        memory_type = $memoryType
        form_factor = $formFactor
    })
}

if ($installedRamBytes -le 0 -and $null -ne $computerCim) {
    $installedRamBytes = [int64](ConvertTo-Int64OrNull $computerCim.TotalPhysicalMemory)
}
if ($installedRamBytes -le 0 -and $null -ne $osCim) {
    $installedRamBytes = [int64](ConvertTo-Int64OrNull $osCim.TotalVisibleMemorySize) * 1024
}
if ($installedRamBytes -le 0) {
    throw 'Total RAM could not be determined.'
}

$usableRamBytes = $null
$availableRamBytes = 0
$commitAvailableBytes = $null
if ($null -ne $osCim) {
    $usableRamKiB = ConvertTo-PositiveInt64OrNull $osCim.TotalVisibleMemorySize
    if ($null -ne $usableRamKiB) {
        $usableRamBytes = [int64]$usableRamKiB * 1024
    }
    $availableRamKiB = ConvertTo-Int64OrNull $osCim.FreePhysicalMemory
    if ($null -ne $availableRamKiB -and $availableRamKiB -ge 0) {
        $availableRamBytes = [int64]$availableRamKiB * 1024
    }
    else {
        Add-ProbeWarning 'Available RAM could not be determined. The snapshot value is zero and must not be trusted.'
    }
    $commitAvailableKiB = ConvertTo-Int64OrNull $osCim.FreeVirtualMemory
    if ($null -ne $commitAvailableKiB -and $commitAvailableKiB -ge 0) {
        $commitAvailableBytes = [int64]$commitAvailableKiB * 1024
    }
}
else {
    Add-ProbeWarning 'Available RAM could not be determined. The snapshot value is zero and must not be trusted.'
}

[int64]$pageFileTotalBytes = 0
[int64]$pageFileUsedBytes = 0
foreach ($pageFile in $pageFileItems) {
    $pageFileTotalBytes += [int64](ConvertTo-Int64OrNull $pageFile.AllocatedBaseSize) * 1MB
    $pageFileUsedBytes += [int64](ConvertTo-Int64OrNull $pageFile.CurrentUsage) * 1MB
}

$channelsEstimated = $null
if ($memoryModules.Count -eq 1) { $channelsEstimated = 1 }
elseif ($memoryModules.Count -eq 2) { $channelsEstimated = 2 }

$gpus = New-Object System.Collections.ArrayList
$gpuSnapshots = New-Object System.Collections.ArrayList
$nvidiaItems = @(Get-NvidiaSmiData)

foreach ($nvidia in $nvidiaItems) {
    $gpuIndex = $gpus.Count
    $computeCapability = $nvidia.compute_capability
    $cudaRuntime = $null
    $tensorCores = $null

    if ($computeCapability -match '^(\d+)\.(\d+)$') {
        $major = [int]$Matches[1]
        $minor = [int]$Matches[2]
        if ($major -lt 7 -or ($major -eq 7 -and $minor -lt 5)) {
            $cudaRuntime = 'cuda12'
        }
        else {
            $cudaRuntime = 'cuda13'
        }
        $tensorCores = ($major -ge 7)
        # Turing GTX 16 series and Quadro T1000 or T2000 are compute
        # capability 7.5 but have no tensor cores.
        if ("$($nvidia.name)" -match 'GTX\s*16\d\d|Quadro\s+T(1000|2000)\b') {
            $tensorCores = $false
        }
    }
    else {
        Add-ProbeWarning "CUDA compute capability was not reported for $($nvidia.name)."
    }

    $dedicatedVram = $null
    $usedVram = $null
    $freeVram = $null
    if ($null -ne $nvidia.memory_total_mib) {
        $dedicatedVram = [int64][math]::Round($nvidia.memory_total_mib * 1MB)
    }
    if ($null -ne $nvidia.memory_used_mib) {
        $usedVram = [int64][math]::Round($nvidia.memory_used_mib * 1MB)
    }
    if ($null -ne $nvidia.memory_free_mib) {
        $freeVram = [int64][math]::Round($nvidia.memory_free_mib * 1MB)
    }

    [void]$gpus.Add([ordered]@{
        vendor = 'nvidia'
        model = "$($nvidia.name)"
        kind = 'discrete'
        dedicated_vram_bytes = $dedicatedVram
        shared_memory_bytes = $null
        driver_version = "$($nvidia.driver_version)"
        backends = @('cuda', 'vulkan', 'directml')
        cuda_compute_capability = $computeCapability
        cuda_runtime_recommended = $cudaRuntime
        tensor_cores = $tensorCores
        memory_bandwidth_gb_s_estimated = $null
        vram_source = 'nvidia_nvml'
    })

    [void]$gpuSnapshots.Add([ordered]@{
        gpu_index = $gpuIndex
        vram_used_bytes = $usedVram
        vram_free_bytes = $freeVram
        utilization_percent = $nvidia.utilization_percent
        temperature_c = $nvidia.temperature_c
        power_w = $nvidia.power_w
    })
}

foreach ($video in $videoCimItems) {
    $name = ("$($video.Name)").Trim()
    if (-not $name) { continue }
    if ($name -match 'Microsoft Basic Display|Remote Display|Virtual Display') {
        continue
    }

    $vendor = Get-GpuVendor -Name $name
    if ($vendor -eq 'nvidia' -and $nvidiaItems.Count -gt 0) {
        continue
    }

    $gpuIndex = $gpus.Count
    $dedicatedVram = Get-DisplayRegistryMemory -AdapterName $name
    $vramSource = if ($null -ne $dedicatedVram) {
        'windows_cim_untrusted'
    }
    else {
        'unknown'
    }

    if ($null -eq $dedicatedVram) {
        Add-ProbeWarning "Dedicated VRAM could not be verified for $name. AdapterRAM was not trusted."
    }

    [void]$gpus.Add([ordered]@{
        vendor = $vendor
        model = $name
        kind = Get-GpuKind -Name $name -Vendor $vendor
        dedicated_vram_bytes = $dedicatedVram
        shared_memory_bytes = $null
        driver_version = if ($video.DriverVersion) { "$($video.DriverVersion)" } else { $null }
        backends = @(Get-GpuBackends -Vendor $vendor)
        cuda_compute_capability = $null
        cuda_runtime_recommended = $null
        tensor_cores = $null
        memory_bandwidth_gb_s_estimated = $null
        vram_source = $vramSource
    })

    [void]$gpuSnapshots.Add([ordered]@{
        gpu_index = $gpuIndex
        vram_used_bytes = $null
        vram_free_bytes = $null
        utilization_percent = $null
        temperature_c = $null
        power_w = $null
    })
}

if ($gpus.Count -eq 0) {
    Add-ProbeWarning 'No GPU adapter was reported by Windows.'
}

$storage = @(Get-StorageProfile)

$runtimeDefinitions = @(
    [ordered]@{ name = 'ollama'; commands = @('ollama'); arguments = @('--version') },
    [ordered]@{ name = 'llama_cpp'; commands = @('llama-server', 'llama-cli'); arguments = @('--version') },
    [ordered]@{ name = 'litellm'; commands = @('litellm'); arguments = @('--version') },
    [ordered]@{ name = 'python'; commands = @('python', 'py'); arguments = @('--version') },
    [ordered]@{ name = 'git'; commands = @('git'); arguments = @('--version') },
    [ordered]@{ name = 'node'; commands = @('node'); arguments = @('--version') },
    [ordered]@{ name = 'docker'; commands = @('docker'); arguments = @('--version') },
    [ordered]@{ name = 'wsl2'; commands = @('wsl'); arguments = @('--version') }
)

$installedRuntimes = New-Object System.Collections.ArrayList
foreach ($definition in $runtimeDefinitions) {
    $found = [ordered]@{ present = $false; version = $null }
    foreach ($commandName in $definition.commands) {
        $candidate = Get-CommandVersion -CommandName $commandName -VersionArguments $definition.arguments
        if ($candidate.present) {
            $found = $candidate
            break
        }
    }

    [void]$installedRuntimes.Add([ordered]@{
        name = $definition.name
        present = [bool]$found.present
        version = $found.version
        backend = $null
    })
}

$wslRuntime = $installedRuntimes |
    Where-Object { $_.name -eq 'wsl2' } |
    Select-Object -First 1
if ($null -eq $wslRuntime -or -not $wslRuntime.present) {
    $wslAvailable = $false
}
elseif ($wslRuntime.version -match '^2\.') {
    $wslAvailable = $true
}
elseif ($wslRuntime.version) {
    $wslAvailable = $false
}
else {
    $wslAvailable = $null
    Add-ProbeWarning 'wsl.exe was found but its version could not be read. WSL2 availability is unknown.'
}

$cpuLoadValues = @($cpuCimItems |
    ForEach-Object { ConvertTo-DoubleOrNull $_.LoadPercentage } |
    Where-Object { $null -ne $_ })
$cpuLoad = $null
if ($cpuLoadValues.Count -gt 0) {
    $cpuLoad = [math]::Round(
        ($cpuLoadValues | Measure-Object -Average).Average,
        1
    )
}

$heavyCategories = @(Get-HeavyProcessCategories)

$profile = [ordered]@{
    schema_version = '0.1.0'
    profile_id = [guid]::NewGuid().ToString()
    created_at = $nowText
    probe = [ordered]@{
        name = 'llmplus-probe'
        version = $script:ProbeVersion
        mode = 'inventory_only'
        sources = @($script:Sources)
        warnings = @($script:Warnings)
    }
    os = [ordered]@{
        family = 'windows'
        edition = if ($windowsEdition) { "$windowsEdition" } else { $null }
        version = if ($windowsVersion) { "$windowsVersion" } else { $null }
        build = $windowsBuild
        architecture = $architecture
        wsl2_available = $wslAvailable
        power_plan = $powerPlan
        on_ac_power = $onAcPower
    }
    cpu = [ordered]@{
        vendor = $cpuVendor
        model = $cpuModel
        family = $cpuFamily
        model_id = $cpuModelId
        stepping = $cpuStepping
        physical_cores = [int]$physicalCores
        logical_processors = [int]$logicalProcessors
        base_clock_mhz = $cpuBaseClock
        max_clock_mhz = $cpuMaxClock
        instruction_sets = $instructionSets
        cache_l2_bytes = $cacheL2Bytes
        cache_l3_bytes = $cacheL3Bytes
    }
    memory = [ordered]@{
        total_bytes = [int64]$installedRamBytes
        usable_bytes = $usableRamBytes
        modules = @($memoryModules)
        channels_estimated = $channelsEstimated
        pagefile_total_bytes = if ($pageFileTotalBytes -gt 0) { $pageFileTotalBytes } else { $null }
    }
    gpus = @($gpus)
    storage = @($storage)
    installed_runtimes = @($installedRuntimes)
    runtime_snapshot = [ordered]@{
        captured_at = $nowText
        ram_available_bytes = [int64]$availableRamBytes
        commit_available_bytes = $commitAvailableBytes
        pagefile_used_bytes = if ($pageFileItems.Count -gt 0) { $pageFileUsedBytes } else { $null }
        cpu_load_percent = $cpuLoad
        gpus = @($gpuSnapshots)
        heavy_processes_present = @($heavyCategories)
    }
    measurements = @()
    privacy = [ordered]@{
        contains_serial_numbers = $false
        contains_username = $false
        contains_mac_addresses = $false
        contains_process_command_lines = $false
        telemetry_opt_in = $false
    }
}

$json = $profile | ConvertTo-Json -Depth 12
Write-Utf8File -Path $OutputPath -Content ($json + [Environment]::NewLine)

$bestVramBytes = $null
foreach ($gpu in $gpus) {
    # Integrated GPUs can report reserved or shared memory in the
    # driver registry. That memory is not discrete VRAM and must not
    # move a CPU-only machine into a GPU profile.
    if ($gpu.kind -eq 'discrete' -and $null -ne $gpu.dedicated_vram_bytes) {
        if ($null -eq $bestVramBytes -or $gpu.dedicated_vram_bytes -gt $bestVramBytes) {
            $bestVramBytes = [int64]$gpu.dedicated_vram_bytes
        }
    }
}

$recommendation = Get-PreliminaryRecommendation `
    -RamBytes ([int64]$installedRamBytes) `
    -BestVramBytes $bestVramBytes `
    -Avx2 $instructionSets.avx2 `
    -PhysicalCores ([int]$physicalCores)

if (-not $NoReport) {
    $gpuLines = New-Object System.Collections.ArrayList
    if ($gpus.Count -eq 0) {
        [void]$gpuLines.Add('- GPU не обнаружена Windows.')
    }
    else {
        foreach ($gpu in $gpus) {
            $ccText = if ($gpu.cuda_compute_capability) {
                ", CUDA compute capability $($gpu.cuda_compute_capability)"
            }
            else {
                ''
            }
            $runtimeText = if ($gpu.cuda_runtime_recommended) {
                ", рекомендуемый runtime $($gpu.cuda_runtime_recommended)"
            }
            else {
                ''
            }
            [void]$gpuLines.Add(
                "- $($gpu.model), тип $($gpu.kind), VRAM $(Format-GiB $gpu.dedicated_vram_bytes)$ccText$runtimeText, источник VRAM $($gpu.vram_source)."
            )
        }
    }

    $storageLines = New-Object System.Collections.ArrayList
    foreach ($volume in $storage) {
        [void]$storageLines.Add(
            "- $($volume.volume_label): свободно $(Format-GiB $volume.free_bytes) из $(Format-GiB $volume.total_bytes), тип $($volume.media_type), файловая система $($volume.filesystem)."
        )
    }
    if ($storageLines.Count -eq 0) {
        [void]$storageLines.Add('- Накопители не определены.')
    }

    $runtimeLines = New-Object System.Collections.ArrayList
    foreach ($runtime in $installedRuntimes) {
        $state = if ($runtime.present) {
            if ($runtime.version) { "установлен, версия $($runtime.version)" } else { 'установлен' }
        }
        else {
            'не найден'
        }
        [void]$runtimeLines.Add("- $($runtime.name): $state.")
    }

    $warningLines = New-Object System.Collections.ArrayList
    if ($script:Warnings.Count -eq 0) {
        [void]$warningLines.Add('- Предупреждений нет.')
    }
    else {
        foreach ($warning in $script:Warnings) {
            [void]$warningLines.Add("- $warning")
        }
    }

    $heavyText = if ($heavyCategories.Count -gt 0) {
        $heavyCategories -join ', '
    }
    else {
        'не обнаружены'
    }

    $acText = if ($null -eq $onAcPower) {
        'неизвестно'
    }
    elseif ($onAcPower) {
        'да'
    }
    else {
        'нет или не подтверждено'
    }

    $report = @"
# LLM+ AutoProfiler. Отчёт о железе

Дата профиля UTC: $nowText
Версия probe: $script:ProbeVersion
Режим: только инвентаризация, без загрузки моделей и без benchmark.

## Компьютер

- Windows: $windowsEdition, версия $windowsVersion, сборка $windowsBuild, архитектура $architecture.
- CPU: $cpuModel.
- Физических ядер: $physicalCores. Логических процессоров: $logicalProcessors.
- AVX: $($instructionSets.avx). AVX2: $($instructionSets.avx2). AVX512: $($instructionSets.avx512).
- RAM установлено: $(Format-GiB $installedRamBytes). Доступно Windows: $(Format-GiB $usableRamBytes).
- Свободно RAM в момент проверки: $(Format-GiB $availableRamBytes).
- Питание от сети: $acText. План электропитания: $powerPlan.
- Тяжёлые категории процессов: $heavyText.

## GPU

$($gpuLines -join [Environment]::NewLine)

## Накопители

$($storageLines -join [Environment]::NewLine)

## Установленные runtime

$($runtimeLines -join [Environment]::NewLine)

## Предварительная рекомендация

Профиль: $($recommendation.profile).

$($recommendation.summary)

Предварительные слои: $($recommendation.layers -join ', ').

Это ещё не доказательство автономности. Следующий шаг должен измерить prompt processing, generation speed, peak RAM, peak VRAM и качество на атомарных задачах.

## Предупреждения

$($warningLines -join [Environment]::NewLine)

## Приватность

Профиль не содержит серийных номеров, имени пользователя, имени компьютера, MAC адресов, путей документов и командных строк процессов. Телеметрия не отправлялась.
"@

    Write-Utf8File -Path $ReportPath -Content ($report + [Environment]::NewLine)
}

if (-not $Quiet) {
    Write-Host ''
    Write-Host 'LLM+ AutoProfiler probe completed.'
    Write-Host "CPU: $cpuModel"
    Write-Host "RAM: $(Format-GiB $installedRamBytes), available now: $(Format-GiB $availableRamBytes)"
    if ($gpus.Count -gt 0) {
        foreach ($gpu in $gpus) {
            Write-Host "GPU: $($gpu.model), VRAM: $(Format-GiB $gpu.dedicated_vram_bytes)"
        }
    }
    else {
        Write-Host 'GPU: not reported'
    }
    Write-Host "Preliminary profile: $($recommendation.profile)"
    Write-Host "Profile JSON: $OutputPath"
    if (-not $NoReport) {
        Write-Host "Report: $ReportPath"
    }
    if ($script:Warnings.Count -gt 0) {
        Write-Host "Warnings: $($script:Warnings.Count). See the report."
    }
}

[pscustomobject]@{
    ProfilePath = $OutputPath
    ReportPath = if ($NoReport) { $null } else { $ReportPath }
    PreliminaryProfile = $recommendation.profile
    WarningCount = $script:Warnings.Count
}
