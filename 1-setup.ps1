<#
  TensorFold on NVIDIA RTX Spark (Windows on Arm) - 步驟 1/4：環境建置

  做的事（全部裝在預設位置，已經裝好的會跳過）：
    - 開啟系統長路徑（需要系統管理員，會跳出 UAC 確認）
    - 檢查 NVIDIA 驅動（617.21 以上）：沒有或太舊就停止，開下載頁請你手動裝
    - Visual Studio 2026 Community：沒裝就下載官方安裝程式（核對 Microsoft 數位簽章）全新安裝；
      已經有就只補裝 ARM64 C++ 編譯器和 CMake（步驟 2 編圖片解碼程式庫要用）
    - 檢查 CUDA Toolkit 13.x：沒有就停止，開下載頁請你手動裝（winget 沒有 arm64 版）
    - Git（winget 預設安裝）＋ 全域設定
    - 查 GitHub 上 TensorFold 最新的發布版本（vX.Y.Z tag），clone 或切換到那一版
      原始碼放在 %USERPROFILE%\source\repos（舊的 C:\dev\TensorFold 會搬過去）
    - Zig：讀原始碼裡的 .zig-version，安裝完全相同的版本
      （先用 winget；winget 沒有那個版本就從 ziglang.org 下載並核對檢查碼）
    - xgrammar（版本和位置都照 TensorFold docs/WINDOWS.md：放在 TensorFold\xgrammar）

  可以重複執行。
#>
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# ---------------- 設定 ----------------
$ReposDir   = Join-Path $env:USERPROFILE 'source\repos'
$TfRoot     = Join-Path $ReposDir 'TensorFold'
$TfRepo     = 'https://github.com/ashhart/TensorFold.git'
$TfFallbackTag = 'v1.3.7'            # 查不到 GitHub 最新版本時才用
$XgDir      = Join-Path $TfRoot 'xgrammar'   # 跟官方 docs/WINDOWS.md 一樣，放在 TensorFold 資料夾裡
$XgRepo     = 'https://github.com/mlc-ai/xgrammar'
$XgFallbackTag = 'v0.2.8'            # 讀不到 TensorFold 文件指定的版本時才用
$ZigFallback = '0.17.0'                # 讀不到 repo 的 .zig-version 時才用
$ZigDirectRoot = Join-Path $env:LOCALAPPDATA 'Programs\zig'   # winget 沒有該版本時的安裝位置
$MinDriver  = [version]'617.21'
$OldTfRoot  = 'C:\dev\TensorFold'      # 之前手動 clone 的位置
$OldZigDir  = 'C:\tools\zig'           # 之前手動解壓縮的 Zig
# --------------------------------------

$script:Problems = New-Object System.Collections.Generic.List[string]
$script:NeedReboot = $false
function Step([string]$m) { Write-Host ''; Write-Host "==> $m" -ForegroundColor Cyan }
function Ok([string]$m)   { Write-Host "  [OK] $m" -ForegroundColor Green }
function Warn([string]$m) { Write-Host "  [!!] $m" -ForegroundColor Yellow }
function Bad([string]$m)  { Write-Host "  [X]  $m" -ForegroundColor Red; $script:Problems.Add($m) }
function Update-SessionPath {
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
}
function Get-PeArch([string]$Path) {
    try {
        $fs = [IO.File]::OpenRead($Path)
        try {
            $br = New-Object IO.BinaryReader($fs)
            [void]$fs.Seek(0x3C, 'Begin'); $pe = $br.ReadInt32()
            [void]$fs.Seek($pe + 4, 'Begin'); $m = [int]$br.ReadUInt16()
        } finally { $fs.Close() }
        switch ($m) { 0xAA64 { 'ARM64' } 0x8664 { 'x64' } 0x14C { 'x86' } default { 'unknown' } }
    } catch { 'unknown' }
}
function Find-Zig([string]$Version) {
    # winget 安裝的位置
    $roots = @((Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'), (Join-Path $env:ProgramFiles 'WinGet\Packages'))
    foreach ($r in $roots) {
        if (-not (Test-Path $r)) { continue }
        $hit = Get-ChildItem $r -Directory -Filter 'zig.zig_*' -ErrorAction SilentlyContinue |
            ForEach-Object { Get-ChildItem $_.FullName -Recurse -Filter 'zig.exe' -ErrorAction SilentlyContinue } |
            Where-Object { $_.FullName -like "*\zig-aarch64-windows-$Version\zig.exe" } |
            Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    # winget 沒有該版本時，直接下載的位置
    $direct = Join-Path $ZigDirectRoot "zig-aarch64-windows-$Version\zig.exe"
    if (Test-Path $direct) { return $direct }
    return $null
}
function Install-ZigDirect([string]$Version) {
    # 正式版：ziglang.org/download/<版本>/；開發版（含 -dev.）：ziglang.org/builds/
    $file = "zig-aarch64-windows-$Version.zip"
    $url = if ($Version -match '-dev\.') { "https://ziglang.org/builds/$file" } else { "https://ziglang.org/download/$Version/$file" }
    $expected = $null
    try {
        $index = Invoke-WebRequest -Uri 'https://ziglang.org/download/index.json' -UseBasicParsing | Select-Object -ExpandProperty Content | ConvertFrom-Json
        foreach ($k in @($Version, 'master')) {
            $entry = $index.$k
            if ($entry -and $entry.'aarch64-windows' -and ($entry.'aarch64-windows'.tarball -like "*/$file")) { $expected = $entry.'aarch64-windows'.shasum; break }
        }
    } catch { }
    $zipPath = Join-Path $env:TEMP $file
    Write-Host "  下載 $url"
    try { Invoke-WebRequest -Uri $url -OutFile $zipPath -UseBasicParsing } catch { Bad "下載 Zig $Version 失敗：$($_.Exception.Message)"; return }
    $actual = (Get-FileHash $zipPath -Algorithm SHA256).Hash
    if ($expected) {
        if ($actual -ne $expected.ToUpper()) { Remove-Item $zipPath -Force; Bad "Zig $Version 檢查碼不符，已刪除下載檔"; return }
        Ok '檢查碼與 ziglang.org 公布的一致'
    } else { Warn "ziglang.org 沒有公布 $Version 的檢查碼，無法核對（SHA256 $actual）" }
    New-Item -ItemType Directory -Force -Path $ZigDirectRoot | Out-Null
    Expand-Archive -Path $zipPath -DestinationPath $ZigDirectRoot -Force
    Remove-Item $zipPath -Force
}
# 驅動、CUDA 只能手動安裝：缺少就整個停下來，開下載頁，請使用者裝好再重跑
function Stop-Install([string]$What, [string[]]$HowTo, [string]$Url) {
    Write-Host ''
    Write-Host "================ 需要手動安裝：$What ================" -ForegroundColor Red
    $HowTo | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
    Write-Host ''
    Write-Host '  裝好之後，重新執行 1-setup.cmd。前面已經完成的部分會自動跳過。' -ForegroundColor Yellow
    if ($Url) { Start-Process $Url }
    exit 1
}
function Finish {
    Write-Host ''
    Write-Host '================ 結果 ================' -ForegroundColor Cyan
    if ($script:Problems.Count -eq 0) {
        Write-Host '環境建置完成，可以執行步驟 2（編譯）。' -ForegroundColor Green
    } else {
        Write-Host "還有 $($script:Problems.Count) 個問題要處理，處理完再跑一次這個 script：" -ForegroundColor Red
        $script:Problems | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    }
    if ($script:NeedReboot) { Write-Host '有設定需要重開機才會生效，請先重開機再編譯。' -ForegroundColor Yellow }
    if ($script:Problems.Count -eq 0) { exit 0 } else { exit 1 }
}

# 1. 架構
Step '檢查電腦架構'
$nativeArch = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -Name PROCESSOR_ARCHITECTURE -ErrorAction SilentlyContinue).PROCESSOR_ARCHITECTURE
if ($nativeArch -ne 'ARM64') { Bad "這台電腦是 $nativeArch，不是 ARM64。這套 script 只給 RTX Spark（Windows on Arm）用。"; Finish }
Ok 'ARM64'

# 2. 資料夾
Step "建立原始碼資料夾 $ReposDir"
New-Item -ItemType Directory -Force -Path $ReposDir | Out-Null
Ok $ReposDir

# 3. 長路徑
Step '系統長路徑（LongPathsEnabled）'
$fsKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'
$lp = (Get-ItemProperty $fsKey -Name LongPathsEnabled -ErrorAction SilentlyContinue).LongPathsEnabled
if ($lp -eq 1) { Ok '已開啟' } else {
    Warn '尚未開啟，會跳出系統管理員確認視窗，請按「是」'
    try {
        Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList @('-NoProfile', '-Command', "Set-ItemProperty -Path '$fsKey' -Name LongPathsEnabled -Value 1 -Type DWord")
    } catch { }
    $lp = (Get-ItemProperty $fsKey -Name LongPathsEnabled -ErrorAction SilentlyContinue).LongPathsEnabled
    if ($lp -eq 1) { Ok '已開啟'; $script:NeedReboot = $true } else { Bad '長路徑沒有開啟成功（UAC 被拒絕？）' }
}

# 4. NVIDIA 驅動（只能手動安裝，缺少就停止）
Step "NVIDIA 驅動（需要 $MinDriver 以上）"
$driverHelp = @(
    "到 NVIDIA 官網（或 ASUS ProArt P16 的支援頁）下載 RTX Spark 驅動，版本要 $MinDriver 以上。",
    '安裝時用系統管理員身分執行，有「乾淨安裝」選項就勾選，裝完重開機。'
)
$driverUrl = 'https://www.nvidia.com/drivers'
if (-not (Get-Command nvidia-smi -ErrorAction SilentlyContinue)) { Stop-Install '找不到 NVIDIA 驅動（nvidia-smi）' $driverHelp $driverUrl }
$line = & nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>$null | Select-Object -First 1
if (-not $line) { Stop-Install 'NVIDIA 驅動沒有回應（nvidia-smi 沒有輸出）' $driverHelp $driverUrl }
$parts = $line -split ','
$gpu = $parts[0].Trim(); $drv = $parts[-1].Trim()
try { $drvV = [version]$drv } catch { $drvV = [version]'0.0' }
if ($drvV -lt $MinDriver) { Stop-Install "NVIDIA 驅動太舊（目前 $drv）" $driverHelp $driverUrl }
Ok "$gpu，驅動 $drv"

# 5. Visual Studio 2026 Community + ARM64 C++ 編譯器
Step 'Visual Studio 2026 Community：ARM64 C++ 編譯器、CMake'
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
# CMake（VC.CMake.Project）：步驟 2 用它編讀圖要的 turbojpeg.dll、libwebpdecoder.dll
$VsComponents = @('Microsoft.VisualStudio.Component.VC.Tools.ARM64', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', 'Microsoft.VisualStudio.Component.VC.CMake.Project')
function Get-VsArm64 { if (Test-Path $vswhere) { & $vswhere -latest -products * -requires @($VsComponents) -property installationPath } }
$vs = Get-VsArm64
if (-not $vs) {
    $inst = $null; if (Test-Path $vswhere) { $inst = & $vswhere -latest -products * -property installationPath }
    if ($inst) {
        # 已經有 Visual Studio，只補裝缺少的元件
        $prod = & $vswhere -latest -products * -property productId
        $workload = if ($prod -like '*BuildTools*') { 'Microsoft.VisualStudio.Workload.VCTools' } else { 'Microsoft.VisualStudio.Workload.NativeDesktop' }
        $vsArgs = @('modify', '--installPath', "`"$inst`"", '--add', $workload)
        foreach ($c in $VsComponents) { $vsArgs += @('--add', $c) }
        $vsArgs += @('--passive', '--norestart')
        Warn '缺少 ARM64 編譯器或 CMake，會開啟 Visual Studio Installer 自動補裝（會跳出系統管理員確認）'
        $setup = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
        try { Start-Process -FilePath $setup -Verb RunAs -Wait -ArgumentList $vsArgs } catch { }
    } else {
        # 完全沒有 Visual Studio：下載官方 bootstrapper 全新安裝
        $vsUrl = 'https://aka.ms/vs/18/stable/vs_community.exe'
        $vsExe = Join-Path $env:TEMP 'vs_community.exe'
        Write-Host "  下載 Visual Studio 2026 Community 安裝程式：$vsUrl"
        try { Invoke-WebRequest -Uri $vsUrl -OutFile $vsExe -UseBasicParsing } catch { Bad "下載 Visual Studio 安裝程式失敗：$($_.Exception.Message)" }
        if (Test-Path $vsExe) {
            $sig = Get-AuthenticodeSignature $vsExe
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
                Remove-Item $vsExe -Force
                Bad "Visual Studio 安裝程式的數位簽章不是有效的 Microsoft 簽章（$($sig.Status)），已刪除，不安裝"
            } else {
                Ok '安裝程式的 Microsoft 數位簽章有效'
                $vsArgs = @('--add', 'Microsoft.VisualStudio.Workload.NativeDesktop')
                foreach ($c in $VsComponents) { $vsArgs += @('--add', $c) }
                $vsArgs += @('--passive', '--norestart', '--wait')
                Warn '開始安裝 Visual Studio 2026 Community（使用 C++ 的桌面開發 + ARM64 編譯器），會跳出系統管理員確認，下載加安裝大約要 10～30 分鐘'
                try {
                    $p = Start-Process -FilePath $vsExe -Verb RunAs -Wait -PassThru -ArgumentList $vsArgs
                    if ($p.ExitCode -eq 3010) { $script:NeedReboot = $true; Warn 'Visual Studio 裝好了，需要重開機' }
                    elseif ($p.ExitCode -ne 0) { Warn "Visual Studio 安裝程式結束代碼 $($p.ExitCode)" }
                } catch { Bad "Visual Studio 安裝沒有執行（UAC 被拒絕？）" }
                Remove-Item $vsExe -Force -ErrorAction SilentlyContinue
            }
        }
    }
    $vs = Get-VsArm64
}
if ($vs) {
    $vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvarsall.bat'
    if (Test-Path $vcvars) { Ok "ARM64 編譯器和 CMake 已安裝（$vs）" } else { Bad "找不到 $vcvars" }
} else { Bad 'ARM64 編譯器或 CMake 沒有裝成功：打開 Visual Studio Installer，在「使用 C++ 的桌面開發」勾「MSVC 建置工具，適用於 ARM64/ARM64EC（最新版本）」和「適用於 Windows 的 C++ CMake 工具」' }

# 6. CUDA Toolkit（只能手動安裝，缺少就停止；要在 Visual Studio 之後裝，VS 整合才會正確）
Step 'CUDA Toolkit（arm64）'
$cudaHelp = @(
    '下載頁依序選：Windows → arm64 → 11 → exe (local)，版本 13.x（建議 13.4，官方 RTX Spark 實機紀錄用的版本；13.5 也可以）。',
    '安裝時選「自訂」：確認有勾 Visual Studio Integration，「不要」勾 Driver（驅動另外裝）。',
    'winget 沒有 arm64 版的 CUDA，所以只能手動裝。裝完建議重開機。'
)
$cudaUrl = 'https://developer.nvidia.com/cuda-downloads'
$cuda = $env:CUDA_PATH
if (-not $cuda) { $cuda = [Environment]::GetEnvironmentVariable('CUDA_PATH', 'Machine') }
$nvcc = $null
if ($cuda) { foreach ($c in @((Join-Path $cuda 'bin\nvcc.exe'), (Join-Path $cuda 'bin\arm64\nvcc.exe'))) { if (Test-Path $c) { $nvcc = $c; break } } }
if (-not $nvcc) { $g = Get-Command nvcc -ErrorAction SilentlyContinue; if ($g) { $nvcc = $g.Source } }
if (-not $nvcc) { Stop-Install '找不到 CUDA Toolkit（nvcc）' $cudaHelp $cudaUrl }
$ver = (& $nvcc --version 2>&1 | Out-String)
if ($ver -notmatch 'release (\d+)\.(\d+)') { Stop-Install "無法判斷 CUDA 版本（$nvcc）" $cudaHelp $cudaUrl }
if ([int]$Matches[1] -ne 13) { Stop-Install "CUDA 版本是 $($Matches[1]).$($Matches[2])，需要 13.x" $cudaHelp $cudaUrl }
Ok "CUDA $($Matches[1]).$($Matches[2])（$nvcc）"

# 7. Git
Step 'Git（winget 預設安裝）'
$git = Get-Command git -ErrorAction SilentlyContinue
if (-not $git) {
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        winget install --id Git.Git -e --source winget --architecture arm64 --accept-package-agreements --accept-source-agreements
        Update-SessionPath
        $git = Get-Command git -ErrorAction SilentlyContinue
    } else { Bad '找不到 winget，請從 git-scm.com 安裝 Git for Windows ARM64 版' }
}
if ($git) {
    $arch = Get-PeArch $git.Source
    Ok "$(& git --version)（$arch）"
    if ($arch -eq 'x64') { Warn '你裝的是 x64 版 Git，可以用，但建議換成 ARM64 版' }
    & git config --global core.longpaths true
    & git config --global core.autocrlf false
    Ok 'git config：core.longpaths=true、core.autocrlf=false'
    if (-not (& git config --global user.name)) { Warn '還沒設定 git user.name（不影響編譯）' }
}

# 8. TensorFold 原始碼：GitHub 上最新的發布版本
Step '查詢 TensorFold 最新的發布版本'
$TfTag = $null
if ($git) {
    $tags = & git ls-remote --tags --refs $TfRepo 2>$null | ForEach-Object {
        if ($_ -match 'refs/tags/(v(\d+)\.(\d+)\.(\d+))$') { [pscustomobject]@{ Tag = $Matches[1]; Ver = [version]('{0}.{1}.{2}' -f $Matches[2], $Matches[3], $Matches[4]) } }
    }
    if ($tags) { $TfTag = ($tags | Sort-Object Ver -Descending | Select-Object -First 1).Tag }
}
if ($TfTag) { Ok "最新版：$TfTag" } else { $TfTag = $TfFallbackTag; Warn "查不到 GitHub 上的版本（網路？），改用 $TfTag" }

Step "TensorFold $TfTag 原始碼 → $TfRoot"
if ((Test-Path (Join-Path $OldTfRoot '.git')) -and -not (Test-Path $TfRoot)) {
    try {
        Move-Item -Path $OldTfRoot -Destination $TfRoot -ErrorAction Stop
        Ok "已從 $OldTfRoot 搬到 $TfRoot"
        $oldParent = Split-Path $OldTfRoot -Parent
        if ((Test-Path $oldParent) -and -not (Get-ChildItem $oldParent -Force -ErrorAction SilentlyContinue)) { Remove-Item $oldParent -ErrorAction SilentlyContinue }
    } catch { Bad "搬移 $OldTfRoot 失敗：先關掉所有開在那個資料夾的視窗和 TensorFold 伺服器再重跑（$($_.Exception.Message)）" }
} elseif ((Test-Path $OldTfRoot) -and (Test-Path $TfRoot)) {
    Warn "$OldTfRoot 和 $TfRoot 都存在，使用 $TfRoot；舊的確認不用後可以自己刪掉"
}
if (-not (Test-Path (Join-Path $TfRoot '.git'))) {
    if ($git -and (Test-Path $TfRoot)) {
        # 5-remove-build 刪掉原始碼後留下的資料夾（只剩 zig-out、logs）：git clone 不能放進非空資料夾，就地重建
        Write-Host "  $TfRoot 只剩執行檔，就地重新下載 $TfTag 原始碼"
        & git -C $TfRoot init -q
        & git -C $TfRoot remote remove origin 2>$null
        & git -C $TfRoot remote add origin $TfRepo
        & git -C $TfRoot fetch --tags origin
        if ($LASTEXITCODE -eq 0) { & git -C $TfRoot checkout -f $TfTag }
        if ($LASTEXITCODE -ne 0) { Bad '下載 TensorFold 原始碼失敗，請檢查網路' }
    } elseif ($git) {
        & git clone --branch $TfTag $TfRepo $TfRoot
        if ($LASTEXITCODE -ne 0) { Bad 'clone TensorFold 失敗，請檢查網路' }
    }
} elseif ($git) {
    $cur = (& git -C $TfRoot describe --tags --exact-match HEAD 2>$null)
    if ($cur -ne $TfTag) {
        Write-Host "  目前是 '$cur'，切換到 $TfTag"
        & git -C $TfRoot fetch --tags --force origin
        # 舊版 Windows 修正檔改過的檔案：還原成原版，新版不套用舊 patch
        $dirty = @(& git -C $TfRoot status --porcelain --untracked-files=no)
        $switchOk = $true
        if ($dirty.Count -gt 0) {
            $patchFiles = @(Get-ChildItem $PSScriptRoot -Filter 'tensorfold-*-windows-arm64.patch' -ErrorAction SilentlyContinue |
                ForEach-Object { Select-String -Path $_.FullName -Pattern '^\+\+\+ b/(.+)$' } | ForEach-Object { $_.Matches[0].Groups[1].Value })
            $changed = @($dirty | ForEach-Object { $_.Substring(3).Trim() })
            $other = @($changed | Where-Object { $patchFiles -notcontains $_ })
            if ($other.Count -gt 0) {
                Bad "原始碼有 Windows 修正以外的改動，不自動切換版本：$($other -join ', ')"
                $switchOk = $false
            } else {
                & git -C $TfRoot checkout -- @changed
                Ok "已還原舊版的 Windows 修正（$($changed.Count) 個檔案）"
            }
        }
        if ($switchOk) {
            & git -C $TfRoot checkout $TfTag
            if ($LASTEXITCODE -ne 0) { Bad "切換到 $TfTag 失敗" }
        }
    }
}
if (Test-Path (Join-Path $TfRoot '.git')) {
    $head = (& git -C $TfRoot describe --tags --exact-match HEAD 2>$null)
    if ($head -eq $TfTag) { Ok "$TfRoot（$TfTag）" } else { Bad "$TfRoot 目前不在 $TfTag（是 '$head'）" }
    $ver = $TfTag.TrimStart('v')
    if (Test-Path (Join-Path $PSScriptRoot "tensorfold-$ver-windows-arm64.patch")) { Ok "有 $TfTag 專用的 Windows 修正檔，步驟 2 會套用" }
    else { Warn "$TfTag 還沒有 Windows 修正檔，步驟 2 會先用原版試編；失敗的話會整理好資料讓 AI 幫忙做修正檔" }
}

# 9. Zig：版本以 repo 的 .zig-version 為準
$zigVerFile = Join-Path $TfRoot '.zig-version'
if (Test-Path $zigVerFile) { $ZigVersion = (Get-Content $zigVerFile -Raw).Trim() } else { $ZigVersion = $ZigFallback }
Step "Zig $ZigVersion（$TfTag 的 .zig-version 指定的版本）"
$zig = Find-Zig $ZigVersion
if (-not $zig -and (Get-Command winget -ErrorAction SilentlyContinue)) {
    Write-Host "  用 winget 安裝 zig.zig $ZigVersion"
    winget install --id zig.zig -e --version $ZigVersion --architecture arm64 --source winget --accept-package-agreements --accept-source-agreements
    Update-SessionPath
    $zig = Find-Zig $ZigVersion
}
if (-not $zig) {
    Warn "winget 沒有 Zig $ZigVersion，改從 ziglang.org 直接下載到 $ZigDirectRoot"
    Install-ZigDirect $ZigVersion
    $zig = Find-Zig $ZigVersion
}
if ($zig) {
    $zv = (& $zig version 2>&1 | Out-String).Trim()
    if ($zv -eq $ZigVersion) { Ok "Zig $zv（$(Get-PeArch $zig)）：$zig" } else { Bad "Zig 版本是 $zv，TensorFold $TfTag 要求 $ZigVersion" }
} else { Bad "沒辦法安裝 Zig $ZigVersion" }
# 舊的手動 Zig：從使用者 PATH 拿掉，避免跟 winget 版衝突
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if ($userPath) {
    $kept = ($userPath -split ';') | Where-Object { $_ -and ($_.TrimEnd('\') -ne $OldZigDir) }
    $newPath = $kept -join ';'
    if ($newPath -ne $userPath) {
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User'); Update-SessionPath
        Ok "已把舊的 $OldZigDir 從 PATH 移除"
    }
}
if (Test-Path $OldZigDir) { Warn "舊的 $OldZigDir 已經用不到，可以自己刪掉" }

# 10. xgrammar：版本照 TensorFold 的 docs/WINDOWS.md
$XgTag = $XgFallbackTag
$winDoc = Join-Path $TfRoot 'docs\WINDOWS.md'
if (Test-Path $winDoc) {
    $m = Select-String -Path $winDoc -Pattern '--branch (v[0-9][0-9.]*) --recurse-submodules https://github.com/mlc-ai/xgrammar' | Select-Object -First 1
    if ($m) { $XgTag = $m.Matches[0].Groups[1].Value }
}
Step "xgrammar $XgTag → $XgDir"
$oldXg = Join-Path $ReposDir 'xgrammar'   # 舊版 script 用過的位置
if ((Test-Path (Join-Path $oldXg '.git')) -and -not (Test-Path $XgDir)) {
    try { Move-Item -Path $oldXg -Destination $XgDir -ErrorAction Stop; Ok "已從 $oldXg 搬到 $XgDir" } catch { Warn "搬移 $oldXg 失敗，改用原位置" }
}
$xg = $null
foreach ($d in @($XgDir, $oldXg)) { if (Test-Path (Join-Path $d '.git')) { $xg = $d; break } }
if (-not $xg -and $git) {
    & git clone --branch $XgTag --recurse-submodules $XgRepo $XgDir
    if ($LASTEXITCODE -eq 0) { $xg = $XgDir } else { Bad 'clone xgrammar 失敗，請檢查網路' }
}
if ($xg) {
    $xcur = (& git -C $xg describe --tags --exact-match HEAD 2>$null)
    if ($xcur -ne $XgTag) {
        Write-Host "  目前是 '$xcur'，切換到 $XgTag"
        & git -C $xg fetch --tags --force origin
        & git -C $xg checkout $XgTag
        & git -C $xg submodule update --init --recursive
    }
    $xcur = (& git -C $xg describe --tags --exact-match HEAD 2>$null)
    if ($xcur -eq $XgTag) { Ok "$xg（$XgTag）" } else { Bad "xgrammar 不在 $XgTag（是 '$xcur'）" }
}

Finish
