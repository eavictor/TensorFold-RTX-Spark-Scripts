<#
  TensorFold on NVIDIA RTX Spark (Windows on Arm) - 步驟 1/4：環境建置

  做的事（系統元件裝在預設位置；TensorFold、Zig、模型都放在這個資料夾裡，見 paths.ps1。已經裝好的會跳過）：
    - 開啟系統長路徑（需要系統管理員，會跳出 UAC 確認）
    - 檢查 NVIDIA 驅動（617.21 以上）：沒有或太舊就停止，開下載頁請你手動裝
    - Visual Studio 2026 Community：沒裝就下載官方安裝程式（核對 Microsoft 數位簽章）全新安裝；
      已經有就只補裝 ARM64 C++ 編譯器和 CMake（步驟 2 編圖片解碼程式庫要用）
    - 檢查 CUDA Toolkit 13.x：沒有就停止，開下載頁請你手動裝（winget 沒有 arm64 版）
    - Git（winget 預設安裝）＋ 全域設定
    - TensorFold 固定用 v1.4.6 發布版本（改設定區的 $TfTag 可以換版本），clone 或切換到那一版
      原始碼放在這個資料夾的 tensorfold\（舊位置 %USERPROFILE%\source\repos\TensorFold、C:\dev\TensorFold 會搬過來）
    - 舊位置的模型（%USERPROFILE%\.cache\huggingface\hub 裡 models.ps1 列的模型）搬到這個資料夾的 models\
    - Zig：讀原始碼裡的 .zig-version，從 ziglang.org 下載完全相同的版本到這個資料夾的 zig\，並核對檢查碼
    - xgrammar（版本和位置都照 TensorFold docs/WINDOWS.md：放在 TensorFold\xgrammar）

  可以重複執行。
#>
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# ---------------- 設定 ----------------
. (Join-Path $PSScriptRoot 'paths.ps1')   # $TfRoot、$ModelsDir、$ZigRoot 等路徑
$TfRepo     = 'https://github.com/ashhart/TensorFold.git'
$TfTag      = 'v1.4.6'               # 固定版本（不抓 GitHub 最新版）；要換版本就改這裡
$XgDir      = Join-Path $TfRoot 'xgrammar'   # 跟官方 docs/WINDOWS.md 一樣，放在 TensorFold 資料夾裡
$XgRepo     = 'https://github.com/mlc-ai/xgrammar'
$XgFallbackTag = 'v0.2.8'            # 讀不到 TensorFold 文件指定的版本時才用
$ZigFallback = '0.17.0'                # 讀不到 repo 的 .zig-version 時才用
$MinDriver  = [version]'617.21'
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
    New-Item -ItemType Directory -Force -Path $ZigRoot | Out-Null
    Expand-Archive -Path $zipPath -DestinationPath $ZigRoot -Force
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

# 2. 資料夾：都在這個資料夾裡
Step "資料夾 $RepoRoot"
foreach ($d in @($ModelsDir, $CacheHome)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
Ok "TensorFold 原始碼 $TfRoot、模型 $ModelsDir、快取 $CacheHome、Zig $ZigRoot"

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
# Windows SDK（corecrt.h 等 C 執行階段標頭）：在工作負載裡只是「建議」元件，--add 工作負載不會帶到，要加 --includeRecommended
function Test-WinSdk { [bool](Get-ChildItem (Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Include\*\ucrt\corecrt.h') -ErrorAction SilentlyContinue) }
$vs = Get-VsArm64
if (-not $vs -or -not (Test-WinSdk)) {
    $inst = $null; if (Test-Path $vswhere) { $inst = & $vswhere -latest -products * -property installationPath }
    if ($inst) {
        # 已經有 Visual Studio，只補裝缺少的元件
        $prod = & $vswhere -latest -products * -property productId
        $workload = if ($prod -like '*BuildTools*') { 'Microsoft.VisualStudio.Workload.VCTools' } else { 'Microsoft.VisualStudio.Workload.NativeDesktop' }
        $vsArgs = @('modify', '--installPath', "`"$inst`"", '--add', $workload, '--includeRecommended')
        foreach ($c in $VsComponents) { $vsArgs += @('--add', $c) }
        $vsArgs += @('--passive', '--norestart')
        Warn '缺少 ARM64 編譯器、CMake 或 Windows SDK，會開啟 Visual Studio Installer 自動補裝（會跳出系統管理員確認）'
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
                $vsArgs = @('--add', 'Microsoft.VisualStudio.Workload.NativeDesktop', '--includeRecommended')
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
    if (Test-WinSdk) { Ok 'Windows SDK 已安裝' } else { Bad 'Windows SDK 沒有裝成功（找不到 corecrt.h）：打開 Visual Studio Installer，在「使用 C++ 的桌面開發」勾「Windows 11 SDK」' }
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

# 8. TensorFold 原始碼：固定版本（設定區的 $TfTag）
Step "TensorFold $TfTag 原始碼 → $TfRoot"
# 舊版 script 放的位置：搬過來（同一顆磁碟只是改名，很快）。搬過來之後要重編一次（2-build）
foreach ($old in $OldTfRoots) {
    if ((Test-Path (Join-Path $old '.git')) -and -not (Test-Path $TfRoot)) {
        try {
            Move-Item -Path $old -Destination $TfRoot -ErrorAction Stop
            Ok "已從 $old 搬到 $TfRoot"
            $oldParent = Split-Path $old -Parent
            if ((Test-Path $oldParent) -and -not (Get-ChildItem $oldParent -Force -ErrorAction SilentlyContinue)) { Remove-Item $oldParent -ErrorAction SilentlyContinue }
        } catch { Bad "搬移 $old 失敗：先關掉所有開在那個資料夾的視窗和 TensorFold 伺服器再重跑（$($_.Exception.Message)）" }
    } elseif ((Test-Path $old) -and (Test-Path $TfRoot)) {
        Warn "$old 和 $TfRoot 都存在，使用 $TfRoot；舊的用 5-remove-build 清掉，或確認不用後自己刪掉"
    }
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
        # 切版本前把原始碼還原成原版（舊版的 Windows 修正不帶到新版，步驟 2 會套新版的修正檔）
        # 只還原 git 追蹤的檔案；deps、lan、patches、xgrammar、zig-out 這些沒被追蹤的不會動
        $dirty = @(& git -C $TfRoot status --porcelain --untracked-files=no)
        if ($dirty.Count -gt 0) {
            & git -C $TfRoot checkout -- .
            Ok "已把原始碼還原成原版（$($dirty.Count) 個檔案）"
        }
        & git -C $TfRoot checkout $TfTag
        if ($LASTEXITCODE -ne 0) { Bad "切換到 $TfTag 失敗" }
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
if (-not $zig) {
    Write-Host "  從 ziglang.org 下載 Zig $ZigVersion 到 $ZigRoot"
    Install-ZigDirect $ZigVersion
    $zig = Find-Zig $ZigVersion
}
if ($zig) {
    $zv = (& $zig version 2>&1 | Out-String).Trim()
    if ($zv -eq $ZigVersion) { Ok "Zig $zv（$(Get-PeArch $zig)）：$zig" } else { Bad "Zig 版本是 $zv，TensorFold $TfTag 要求 $ZigVersion" }
} else { Bad "沒辦法安裝 Zig $ZigVersion" }
# 舊版 script 裝的 Zig（winget、%LOCALAPPDATA%\Programs\zig、C:\tools\zig）都用不到了：5-remove-build 會清掉
$oldZig = @($OldZigDirs | Where-Object { Test-Path $_ })
$wgPkgs = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
if (Test-Path $wgPkgs) { $oldZig += @(Get-ChildItem $wgPkgs -Directory -Filter 'zig.zig_*' -ErrorAction SilentlyContinue | ForEach-Object FullName) }
if ($oldZig.Count) { Warn "舊版 script 裝的 Zig 已經用不到（$($oldZig -join '、')），5-remove-build 會清掉" }

# 10. xgrammar：版本照 TensorFold 的 docs/WINDOWS.md
$XgTag = $XgFallbackTag
$winDoc = Join-Path $TfRoot 'docs\WINDOWS.md'
if (Test-Path $winDoc) {
    $m = Select-String -Path $winDoc -Pattern '--branch (v[0-9][0-9.]*) --recurse-submodules https://github.com/mlc-ai/xgrammar' | Select-Object -First 1
    if ($m) { $XgTag = $m.Matches[0].Groups[1].Value }
}
Step "xgrammar $XgTag → $XgDir"
$xg = $null
if (Test-Path (Join-Path $XgDir '.git')) { $xg = $XgDir }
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

# 11. 舊位置的模型：models.ps1 列的模型從 Hugging Face 預設快取搬到這個資料夾的 models\
Step "模型 → $ModelsDir"
. (Join-Path $PSScriptRoot 'models.ps1')
$moved = 0
foreach ($m in $Models) {
    $name = 'models--' + $m.Repo.Replace('/', '--')
    $src = Join-Path $OldHubDir $name
    $dst = Join-Path $ModelsDir $name
    if (-not (Test-Path $src)) { continue }
    if (Test-Path $dst) { Warn "$($m.Repo) 兩個地方都有，使用 $dst；舊的 $src 確認不用後可以自己刪掉"; continue }
    try { Move-Item -Path $src -Destination $dst -ErrorAction Stop; Ok "已從 $src 搬過來"; $moved++ }
    catch { Bad "搬移 $src 失敗（伺服器或下載還開著？關掉後重跑）：$($_.Exception.Message)" }
}
if ($moved -eq 0) { Ok '舊位置沒有要搬的模型' }

Finish
