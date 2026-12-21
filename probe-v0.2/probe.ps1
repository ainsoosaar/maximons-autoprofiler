# probe.ps1 v0.2 (improved)
# LLM+ AutoProfiler - hardware probe
# Fixes vs v0.1:
#   1. VRAM: 64-bit registry qwMemorySize -> nvidia-smi -> dxdiag -> AdapterRAM fallback
#   2. AVX2: coreinfo -> .NET intrinsic -> improved model-table heuristic
#   3. Host: SHA-256 host_hash instead of raw COMPUTERNAME (PII-safe)
#   4. GPU: picks discrete GPU with max VRAM (not just first)
#   5. CPU boost: registry ~MHz + source tag
#   6. Platform: windows / macos / linux / android / ios
#   7. Integrity: profile_sha256
# Zero telemetry. Writes hardware_profile.json and hardware_report.md locally.

$ErrorActionPreference = "Stop"
$Version = "0.2"
$OutDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$IncludeHostname = $false
if ($args -contains "-IncludeHostname") { $IncludeHostname = $true }

Write-Host "probe.ps1 v$Version - measuring hardware..."
Write-Host "Output folder: $OutDir"
Write-Host ""

# --- Platform detection ---
$platform = "unknown"
try {
    if ($IsWindows -or $env:OS -eq "Windows_NT") { $platform = "windows" }
    elseif ($IsMacOS) { $platform = "macos" }
    elseif ($IsLinux) {
        if (Test-Path "/system/build.prop") { $platform = "android" }
        elseif (Test-Path "/etc/os-release") {
            $osr = Get-Content /etc/os-release -Raw
            if ($osr -match "Ubuntu") { $platform = "ubuntu" }
            elseif ($osr -match "Fedora") { $platform = "fedora" }
            elseif ($osr -match "Arch") { $platform = "arch" }
            else { $platform = "linux" }
        } else { $platform = "linux" }
    }
    else { $platform = "unknown" }
} catch { }
Write-Host ("Platform: {0}" -f $platform)

# --- CPU (Windows) ---
$cpuName = "unknown"; $cpuCores = 0; $cpuThreads = 0
if ($platform -eq "windows") {
    try {
        $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
        $cpuName = $cpu.Name.Trim()
        $cpuCores = [int]$cpu.NumberOfCores
        $cpuThreads = [int]$cpu.NumberOfLogicalProcessors
        Write-Host ("CPU: {0} ({1} cores / {2} threads)" -f $cpuName, $cpuCores, $cpuThreads)
    } catch {
        Write-Host "CPU: failed to read"
    }
} elseif ($platform -eq "macos") {
    try {
        $cpuName = (sysctl -n machdep.cpu.brand_string)
        $cpuCores = [int](sysctl -n hw.physicalcpu)
        $cpuThreads = [int](sysctl -n hw.logicalcpu)
        Write-Host ("CPU: {0} ({1} cores / {2} threads)" -f $cpuName, $cpuCores, $cpuThreads)
    } catch {
        Write-Host "CPU: failed to read"
    }
} else {
    try {
        if (Get-Command lscpu -ErrorAction SilentlyContinue) {
            $lscpu = lscpu
            $modelLine = ($lscpu | Select-String "Model name").ToString()
            if ($modelLine) { $cpuName = ($modelLine -split ":",2)[1].Trim() }
            $coresLine = ($lscpu | Select-String "^CPU\(s\)").ToString()
            if ($coresLine) { $cpuThreads = [int](($coresLine -split ":",2)[1].Trim()) }
            $cpuCores = $cpuThreads
            Write-Host ("CPU: {0} ({1} threads)" -f $cpuName, $cpuThreads)
        }
    } catch {
        Write-Host "CPU: failed to read"
    }
}

# --- CPU boost (Windows registry) ---
$cpuBoostMhz = $null
$cpuBoostSrc = "none"
if ($platform -eq "windows") {
    try {
        $boostKey = "HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0"
        $boostVal = (Get-ItemProperty -Path $boostKey -Name "~MHz" -ErrorAction SilentlyContinue)."~MHz"
        if ($boostVal) {
            $cpuBoostMhz = [int]$boostVal
            $cpuBoostSrc = "registry"
        }
    } catch { }
}
Write-Host ("CPU boost: {0} MHz ({1})" -f $cpuBoostMhz, $cpuBoostSrc)

# --- RAM ---
$ramGb = 0
try {
    if ($platform -eq "windows") {
        $cs = Get-CimInstance Win32_ComputerSystem
        $ramGb = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
    } elseif ($platform -eq "macos") {
        $memBytes = [int64](sysctl -n hw.memsize)
        $ramGb = [math]::Round($memBytes / 1GB, 1)
    } else {
        $free = free -b
        $line = ($free | Select-String "^Mem:").ToString()
        if ($line) {
            $parts = $line -split "\s+"
            $ramGb = [math]::Round([int64]$parts[1] / 1GB, 1)
        }
    }
    Write-Host ("RAM: {0} GB" -f $ramGb)
} catch {
    Write-Host "RAM: failed to read"
}

# --- GPU + VRAM ---
$gpuName = "unknown"
$vramGb = 0
$vramSrc = "none"
$vramSuspect = $false
$allGpus = @()

if ($platform -eq "windows") {
    try {
        $allGpus = Get-CimInstance Win32_VideoController | Where-Object { $_.Name -notmatch "Microsoft Basic|Remote Display" }
        Write-Host ("GPUs found: {0}" -f $allGpus.Count)
        foreach ($g in $allGpus) {
            Write-Host ("  - {0} (AdapterRAM: {1} bytes)" -f $g.Name, $g.AdapterRAM)
        }
    } catch {
        Write-Host "GPU: failed to enumerate"
    }

    $bestGpu = $null
    $bestVram = 0
    foreach ($g in $allGpus) {
        $isDiscrete = $g.Name -match "NVIDIA|AMD|Radeon|GeForce|RTX|GTX"
        $vram = 0
        try { $vram = [int64]$g.AdapterRAM } catch { }
        if ($isDiscrete -and $vram -gt $bestVram) {
            $bestGpu = $g
            $bestVram = $vram
        }
    }
    if (-not $bestGpu -and $allGpus.Count -gt 0) {
        $bestGpu = $allGpus | Sort-Object { [int64]$_.AdapterRAM } -Descending | Select-Object -First 1
    }
    if ($bestGpu) {
        $gpuName = $bestGpu.Name
        Write-Host ("Selected GPU: {0}" -f $gpuName)
    }

    try {
        $vramBytes = $null
        $classKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        $keys = Get-ChildItem $classKey -ErrorAction SilentlyContinue
        foreach ($k in $keys) {
            $props = Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue
            if ($props.qwMemorySize -and $props.DriverDesc -and ($props.DriverDesc -eq $gpuName -or $props.DriverDesc -match "NVIDIA|AMD|Radeon")) {
                $vramBytes = [int64]$props.qwMemorySize
                break
            }
        }
        if (-not $vramBytes) {
            foreach ($k in $keys) {
                $props = Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue
                if ($props.qwMemorySize) {
                    $vramBytes = [int64]$props.qwMemorySize
                    break
                }
            }
        }
        if ($vramBytes -and $vramBytes -gt 0) {
            $vramGb = [math]::Round($vramBytes / 1GB, 1)
            $vramSrc = "registry:qwMemorySize"
        }
    } catch { }

    if ($vramGb -eq 0) {
        try {
            $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
            if ($smi) {
                $out = & nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>$null
                if ($out) {
                    $mb = [int64]($out | Select-Object -First 1).Trim()
                    if ($mb -gt 0) {
                        $vramGb = [math]::Round($mb / 1024, 1)
                        $vramSrc = "nvidia-smi"
                    }
                }
            }
        } catch { }
    }

    if ($vramGb -eq 0) {
        try {
            $dxPath = Join-Path $env:TEMP "dxdiag_$PID.txt"
            Start-Process dxdiag -ArgumentList "/t", $dxPath -Wait -WindowStyle Hidden
            if (Test-Path $dxPath) {
                $dxText = Get-Content $dxPath -Raw
                $m = [regex]::Match($dxText, "Display Memory:\s+(\d+)\s*MB")
                if ($m.Success) {
                    $vramGb = [math]::Round([int64]$m.Groups[1].Value / 1024, 1)
                    $vramSrc = "dxdiag"
                }
                Remove-Item $dxPath -ErrorAction SilentlyContinue
            }
        } catch { }
    }

    if ($vramGb -eq 0 -and $bestGpu) {
        try {
            $vramGb = [math]::Round([int64]$bestGpu.AdapterRAM / 1GB, 1)
            $vramSrc = "AdapterRAM(32-bit)"
            $vramSuspect = $true
        } catch { }
    }
} elseif ($platform -eq "macos") {
    try {
        $sp = system_profiler SPDisplaysDataType
        $gpuLine = ($sp | Select-String "Chipset Model").ToString()
        if ($gpuLine) { $gpuName = ($gpuLine -split ":",2)[1].Trim() }
        $vramLine = ($sp | Select-String "VRAM").ToString()
        if ($vramLine) {
            $vramStr = ($vramLine -split ":",2)[1].Trim()
            if ($vramStr -match "(\d+)\s*GB") { $vramGb = [int]$Matches[1] }
            elseif ($vramStr -match "(\d+)\s*MB") { $vramGb = [math]::Round([int]$Matches[1] / 1024, 1) }
            $vramSrc = "system_profiler"
        }
    } catch { }
    Write-Host ("GPU: {0} ({1} GB VRAM, source: {2})" -f $gpuName, $vramGb, $vramSrc)
} else {
    try {
        if (Get-Command lspci -ErrorAction SilentlyContinue) {
            $vgaLine = (lspci | Select-String "VGA").ToString()
            if ($vgaLine) { $gpuName = $vgaLine.Trim() }
        }
    } catch { }
    Write-Host ("GPU: {0} ({1} GB VRAM, source: {2})" -f $gpuName, $vramGb, $vramSrc)
}

# --- AVX2 ---
$avx2 = $false
$avx2Src = "none"
$avx2Conf = "low"

if ($platform -eq "windows") {
    try {
        $ci = Get-Command coreinfo.exe -ErrorAction SilentlyContinue
        if (-not $ci) {
            $ciPath = Join-Path $OutDir "coreinfo.exe"
            if (Test-Path $ciPath) { $ci = $ciPath }
        }
        if ($ci) {
            $ciOut = & $ci -accepteula 2>$null
            if ($ciOut -match "AVX2\s+\*\s+-\s+Supports") {
                $avx2 = $true; $avx2Src = "coreinfo"; $avx2Conf = "high"
            } elseif ($ciOut -match "AVX2") {
                $avx2 = $false; $avx2Src = "coreinfo"; $avx2Conf = "high"
            }
        }
    } catch { }

    if ($avx2Src -eq "none") {
        try {
            if ([System.Runtime.Intrinsics.X86.Avx2]::IsSupported) {
                $avx2 = $true; $avx2Src = "dotnet-intrinsic"; $avx2Conf = "high"
            } else {
                $avx2 = $false; $avx2Src = "dotnet-intrinsic"; $avx2Conf = "high"
            }
        } catch { }
    }
}

if ($avx2Src -eq "none") {
    $hasAvx2 = $false
    $reason = "unknown CPU model"

    if ($cpuName -match "Intel.*Core.*i[3579]-(\d{4,5})") {
        $modelNum = [int]$Matches[1]
        if ($modelNum -ge 4000) {
            $hasAvx2 = $true
            $reason = "Intel Core i*-4xxx+ (Haswell or newer)"
        } else {
            $reason = "Intel Core i*-3xxx or older"
        }
    }
    elseif ($cpuName -match "Intel.*Xeon.*v([3-9])") {
        $hasAvx2 = $true
        $reason = "Intel Xeon v3+"
    }
    elseif ($cpuName -match "AMD.*(Ryzen|EPYC|Threadripper)") {
        $hasAvx2 = $true
        $reason = "AMD Zen family"
    }
    elseif ($cpuName -match "AMD.*(FX|A\d)") {
        $hasAvx2 = $false
        $reason = "AMD pre-Zen (usually no AVX2)"
    }
    elseif ($cpuName -match "Apple M[1-9]") {
        $hasAvx2 = $false
        $reason = "Apple Silicon (no x86 AVX2, uses ARM NEON)"
    }
    else {
        $hasAvx2 = $false
        $reason = "unknown CPU model"
    }

    $avx2 = $hasAvx2
    $avx2Src = "model-heuristic"
    $avx2Conf = if ($hasAvx2) { "medium" } else { "low" }
    Write-Host ("  AVX2 heuristic: {0} ({1})" -f $avx2, $reason)
}
Write-Host ("AVX2: {0} (source: {1}, confidence: {2})" -f $avx2, $avx2Src, $avx2Conf)

# --- Host hash ---
$salt = "llm-plus-autoprofiler-v0.2"
$rawHost = $env:COMPUTERNAME
if (-not $rawHost) { try { $rawHost = hostname } catch { $rawHost = "unknown" } }
$sha = [System.Security.Cryptography.SHA256]::Create()
$hashBytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($rawHost + $salt))
$hostHash = ([System.BitConverter]::ToString($hashBytes) -replace "-", "").Substring(0, 16).ToLower()
Write-Host ("Host hash: {0}" -f $hostHash)

# --- Build profile ---
$profile = [ordered]@{
    schema            = "hardware_profile/v$Version"
    generated_at      = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    probe_version     = $Version
    platform          = $platform
    host_hash         = $hostHash
    cpu               = [ordered]@{
        name         = $cpuName
        cores        = $cpuCores
        threads      = $cpuThreads
        boost_mhz    = $cpuBoostMhz
        boost_src    = $cpuBoostSrc
    }
    ram_gb            = $ramGb
    gpu               = [ordered]@{
        name = $gpuName
    }
    vram_gb           = $vramGb
    vram_src          = $vramSrc
    vram_suspect      = $vramSuspect
    avx2              = $avx2
    avx2_source       = $avx2Src
    avx2_confidence   = $avx2Conf
}

if ($IncludeHostname) {
    $profile["host"] = $rawHost
}

$json = $profile | ConvertTo-Json -Depth 6
$sha2 = [System.Security.Cryptography.SHA256]::Create()
$profHash = ([System.BitConverter]::ToString($sha2.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($json))) -replace "-", "").ToLower()
$profile["profile_sha256"] = $profHash
$json = $profile | ConvertTo-Json -Depth 6

$profilePath = Join-Path $OutDir "hardware_profile.json"
$reportPath  = Join-Path $OutDir "hardware_report.md"

Set-Content -Path $profilePath -Value $json -Encoding UTF8

$report = @"
# LLM+ AutoProfiler - hardware report (probe v$Version)

Generated: $((Get-Date).ToUniversalTime().ToString("yyyy-MM-dd HH:mm:ss")) UTC

## Hardware

| Field | Value |
|---|---|
| Platform | $platform |
| CPU | $cpuName |
| Cores / Threads | $cpuCores / $cpuThreads |
| CPU boost | $cpuBoostMhz MHz ($cpuBoostSrc) |
| RAM | $ramGb GB |
| GPU | $gpuName |
| VRAM | $vramGb GB (source: $vramSrc, suspect: $vramSuspect) |
| AVX2 | $avx2 (source: $avx2Src, confidence: $avx2Conf) |
| Host hash | $hostHash |

## Integrity

- profile_sha256: $profHash

## Next step

Upload hardware_profile.json to the LLM+ AutoProfiler website to build your node graph.
"@

Set-Content -Path $reportPath -Value $report -Encoding UTF8

Write-Host ""
Write-Host "Done. Files created:"
Write-Host "  $profilePath"
Write-Host "  $reportPath"
Write-Host ""
Write-Host "Next: upload hardware_profile.json on the site."
