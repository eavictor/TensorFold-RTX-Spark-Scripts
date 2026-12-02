<#
  TensorFold on NVIDIA RTX Spark (Windows on Arm) - 移除

  預設（5-remove-build.cmd）：刪除編譯環境，保留執行環境
    刪除：TensorFold 原始碼（含 .git、.zig-cache、xgrammar、patches、deps 裡的圖片解碼程式庫原始碼）、Zig（含全域快取）、
          CUDA Toolkit（含 Nsight 等開發工具）
    詢問：Visual Studio 2026、Git（其他專案可能也在用，預設保留）
    保留：zig-out（tensorfold-native.exe、tfgrammar.dll、turbojpeg.dll、libwebpdecoder.dll、tf-cuda-test.exe）、logs、模型、NVIDIA 驅動
    刪除前會檢查執行檔需要的 DLL：如果有 DLL 只存在 CUDA Toolkit 或 Visual Studio 裡，
    先複製到執行檔旁邊，刪完再確認執行檔還能啟動。

  -All（6-remove-all.cmd）：全部刪除
    上面全部，加上 zig-out、logs、整個 TensorFold 資料夾、這個模型的 Hugging Face 快取（約 113 GB）

  兩種模式都「不會」動 NVIDIA 驅動：這套只能在 RTX Spark 上跑，驅動是顯示卡本身要用的。
  也不會動：系統長路徑設定（LongPathsEnabled）、git 全域設定、這個懶人包資料夾。

  刪除前會列出清單、要你輸入 y 才開始。CUDA / VS / Git 的移除需要系統管理員，會跳一次 UAC。
#>
param(
    [switch]$All,
    # 下面是內部用：在系統管理員視窗裡跑的部分
    [switch]$MachinePhase,
    [switch]$RemoveVS,
    [switch]$RemoveGit,
    [string]$ResultFile
)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

# ---------------- 設定（跟 1-setup / 2-build 一樣） ----------------
$ReposDir      = Join-Path $env:USERPROFILE 'source\repos'
$TfRoot        = Join-Path $ReposDir 'TensorFold'
$OldXgDir      = Join-Path $ReposDir 'xgrammar'          # 舊版 script 用過的位置
$OldTfRoot     = 'C:\dev\TensorFold'
$OldZigDir     = 'C:\tools\zig'
$ZigDirectRoot = Join-Path $env:LOCALAPPDATA 'Programs\zig'
$ZigCache      = Join-Path $env:LOCALAPPDATA 'zig'         # Zig 全域編譯快取
$WinGetPkgs    = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
$WinGetLinks   = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'
$CudaRoot      = Join-Path $env:ProgramFiles 'NVIDIA GPU Computing Toolkit\CUDA'
$ModelRepo     = 'TensorFold/Qwen3.8-Flash-Next-MLX-4bit-MTP'
$ModelRev      = '2b170fa6309d5d1ee380b35636075fac7945f286'
$KeepInTfRoot  = @('zig-out', 'logs', 'lan')              # 只刪編譯環境時，TensorFold 資料夾裡保留的東西
$vswhere       = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
# -------------------------------------------------------------------

$script:Problems = New-Object System.Collections.Generic.List[string]
$script:NeedReboot = $false
function Out-Line([string]$Tag, [string]$m, [string]$Color) {
    Write-Host "  $Tag $m" -ForegroundColor $Color
    if ($ResultFile) { Add-Content -LiteralPath $ResultFile -Value "$Tag $m" -Encoding UTF8 }
}
function Step([string]$m) {
    Write-Host ''; Write-Host "==> $m" -ForegroundColor Cyan
    if ($ResultFile) { Add-Content -LiteralPath $ResultFile -Value "==> $m" -Encoding UTF8 }
}
function Ok([string]$m)   { Out-Line '[OK]' $m 'Green' }
function Warn([string]$m) { Out-Line '[!!]' $m 'Yellow' }
function Bad([string]$m)  { Out-Line '[X] ' $m 'Red'; $script:Problems.Add($m) }
function Fail([string]$m) { Write-Host "  [X]  $m" -ForegroundColor Red; Write-Host ''; Write-Host '沒有刪除任何東西。' -ForegroundColor Red; exit 1 }

function Remove-Dir([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    # 路徑太長時 Remove-Item 會失敗，改用 \\?\ 前綴再刪一次
    if (Test-Path -LiteralPath $Path) { & cmd.exe /d /c "rd /s /q `"\\?\$Path`"" 2>$null | Out-Null }
    if (Test-Path -LiteralPath $Path) { Bad "刪不掉 $Path（有視窗或程式開著裡面的檔案？關掉後重跑）" } else { Ok "已刪除 $Path" }
}
function Get-Size([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $i = Get-Item -LiteralPath $Path -Force
    if (-not $i.PSIsContainer) { return $i.Length }
    $s = (Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    if ($s) { return $s } else { return 0 }
}
function Fmt([double]$Bytes) { if ($Bytes -ge 1e9) { '{0:N1} GB' -f ($Bytes / 1e9) } else { '{0:N0} MB' -f ($Bytes / 1e6) } }
function Get-UninstallEntries([scriptblock]$Filter) {
    $keys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
              'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
    @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and $_.UninstallString } |
        Where-Object $Filter | Sort-Object DisplayName -Unique)
}
# CUDA Toolkit 和它帶的開發工具；驅動、音效、PhysX 等全部排除
$CudaFilter = { $_.DisplayName -match '^NVIDIA (CUDA|Nsight|Tools Extension)' -and
                $_.DisplayName -notmatch 'Driver|Graphics|HD Audio|PhysX|FrameView|Control Panel|USB|\bApp\b' }
$GitFilter  = { $_.DisplayName -match '^Git( version [0-9.]+.*)?$' -and $_.Publisher -match 'Git Development Community|The Git' }
function Get-VsInstances {
    if (-not (Test-Path $vswhere)) { return @() }
    @(& $vswhere -products * -prerelease -requires Microsoft.VisualStudio.Component.VC.Tools.ARM64 -property installationPath)
}
function Get-HubCache {
    if ($env:HF_HUB_CACHE) { return $env:HF_HUB_CACHE }
    if ($env:HF_HOME) { return (Join-Path $env:HF_HOME 'hub') }
    $home_ = if ($env:HOME) { $env:HOME } else { $env:USERPROFILE }
    return (Join-Path $home_ '.cache\huggingface\hub')
}

# ===================================================================
# 系統管理員視窗：CUDA Toolkit、Visual Studio、Git
# ===================================================================
function Invoke-Uninstall($Entry, [string]$SilentArgs) {
    $u = $Entry.UninstallString
    $name = $Entry.DisplayName
    $code = $null
    if ($u -match '(?i)msiexec' -and $u -match '(\{[0-9A-Fa-f-]+\})') {
        $code = (Start-Process msiexec.exe -ArgumentList "/x $($Matches[1]) /qn /norestart" -Wait -PassThru).ExitCode
    } elseif ($Entry.QuietUninstallString) {
        $code = (Start-Process cmd.exe -ArgumentList "/d /s /c `"$($Entry.QuietUninstallString)`"" -Wait -PassThru -WindowStyle Hidden).ExitCode
    } else {
        $code = (Start-Process cmd.exe -ArgumentList "/d /s /c `"$u $SilentArgs`"" -Wait -PassThru -WindowStyle Hidden).ExitCode
    }
    if ($code -eq 3010) { $script:NeedReboot = $true; Ok "已移除 $name（需要重開機）" }
    elseif ($code -eq 0) { Ok "已移除 $name" }
    else { Bad "移除 $name 失敗（結束代碼 $code），請到「設定 > 應用程式」手動解除安裝" }
}

if ($MachinePhase) {
    if ($ResultFile) { Set-Content -LiteralPath $ResultFile -Value '' -Encoding UTF8 }

    Step 'CUDA Toolkit（NVIDIA 驅動不動）'
    $cudaEntries = Get-UninstallEntries $CudaFilter
    if ($cudaEntries.Count -eq 0) { Ok '沒有找到 CUDA Toolkit 的安裝項目' }
    foreach ($e in $cudaEntries) {
        # NVIDIA 的 NVI2 解除安裝程式加 -silent 就不會跳視窗
        $silent = if ($e.UninstallString -match '(?i)NVI2\.DLL') { '-silent' } else { '' }
        Invoke-Uninstall $e $silent
    }
    if (Test-Path $CudaRoot) {
        Get-ChildItem $CudaRoot -Directory -Filter 'v*' -ErrorAction SilentlyContinue | ForEach-Object { Remove-Dir $_.FullName }
        foreach ($d in @($CudaRoot, (Split-Path $CudaRoot -Parent))) {
            if ((Test-Path $d) -and -not (Get-ChildItem $d -Force -ErrorAction SilentlyContinue)) { Remove-Item $d -Force -ErrorAction SilentlyContinue }
        }
    }
    # 系統環境變數：指到已經不存在的 CUDA 資料夾就拿掉
    $machineEnv = [Environment]::GetEnvironmentVariables('Machine')
    foreach ($k in @($machineEnv.Keys)) {
        if ($k -match '^(CUDA_PATH(_V\d+_\d+)?|NVTOOLSEXT_PATH)$' -and -not (Test-Path ($machineEnv[$k]))) {
            [Environment]::SetEnvironmentVariable($k, $null, 'Machine'); Ok "已移除環境變數 $k"
        }
    }
    $mp = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if ($mp) {
        $kept = ($mp -split ';') | Where-Object { $_ -and -not ($_ -match 'NVIDIA GPU Computing Toolkit|Nsight' -and -not (Test-Path $_)) }
        $newMp = $kept -join ';'
        if ($newMp -ne $mp) { [Environment]::SetEnvironmentVariable('Path', $newMp, 'Machine'); Ok '已從系統 PATH 拿掉 CUDA 的路徑' }
    }

    if ($All) {
        Step '防火牆規則（4-run 開放區域網路時加的）'
        $rules = @(Get-NetFirewallRule -DisplayName 'TensorFold (TCP *)' -ErrorAction SilentlyContinue)
        if ($rules.Count -eq 0) { Ok '沒有' }
        foreach ($r in $rules) { $n = $r.DisplayName; $r | Remove-NetFirewallRule; Ok "已刪除 $n" }
    }

    if ($RemoveVS) {
        Step 'Visual Studio（有 ARM64 C++ 編譯器的那一份）'
        $setup = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
        $insts = Get-VsInstances
        if ($insts.Count -eq 0) { Ok '沒有找到' }
        foreach ($i in $insts) {
            Write-Host "  解除安裝 $i（大約要幾分鐘）"
            $p = Start-Process -FilePath $setup -Wait -PassThru -ArgumentList @('uninstall', '--installPath', "`"$i`"", '--passive', '--norestart')
            if ($p.ExitCode -eq 3010) { $script:NeedReboot = $true }
            if (Test-Path (Join-Path $i 'VC\Auxiliary\Build\vcvarsall.bat')) { Bad "Visual Studio（$i）沒有移除成功（結束代碼 $($p.ExitCode)）" }
            else { Ok "已移除 Visual Studio（$i）" }
        }
        # 沒有任何 Visual Studio 了，連 Visual Studio Installer 一起清掉
        $left = @(); if (Test-Path $vswhere) { $left = @(& $vswhere -all -prerelease -products * -property installationPath) }
        $cleanup = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\InstallCleanup.exe'
        if ($left.Count -eq 0 -and (Test-Path $cleanup)) {
            Start-Process -FilePath $cleanup -ArgumentList '-f' -Wait | Out-Null
            Ok '已移除 Visual Studio Installer'
        } elseif ($left.Count -gt 0) { Ok "還有其他 Visual Studio（$($left -join ', ')），Visual Studio Installer 保留" }
    }

    if ($RemoveGit) {
        Step 'Git'
        $gitEntries = Get-UninstallEntries $GitFilter
        if ($gitEntries.Count -eq 0) { Warn '沒有找到 Git 的安裝項目，請到「設定 > 應用程式」手動解除安裝' }
        foreach ($e in $gitEntries) { Invoke-Uninstall $e '/VERYSILENT /NORESTART /SUPPRESSMSGBOXES' }
    }

    if ($script:NeedReboot -and $ResultFile) { Add-Content -LiteralPath $ResultFile -Value 'REBOOT' -Encoding UTF8 }
    exit 0
}

# ===================================================================
# 一般視窗：清單、確認、刪檔案
# ===================================================================
$mode = if ($All) { '全部刪除' } else { '刪除編譯環境，保留執行環境' }
Write-Host "TensorFold 移除：$mode" -ForegroundColor Cyan

$server   = Join-Path $TfRoot 'zig-out\native\bin\tensorfold-native.exe'
$grammar  = Join-Path $TfRoot 'zig-out\native\lib\tfgrammar.dll'
$cudaTest = Join-Path $TfRoot 'zig-out\bin\tf-cuda-test.exe'
$hub      = Get-HubCache
$modelDir = Join-Path $hub ('models--' + $ModelRepo.Replace('/', '--'))
$modelLocks = Join-Path $hub ('.locks\models--' + $ModelRepo.Replace('/', '--'))
$snapshot = Join-Path $modelDir "snapshots\$ModelRev"

Step '檢查'
if (Get-Process -Name 'tensorfold-native', 'tf-cuda-test', 'zig' -ErrorAction SilentlyContinue) {
    Fail 'TensorFold 伺服器或編譯還在執行，先關掉那些視窗再跑'
}
if (-not $All -and -not (Test-Path $server)) {
    Fail "找不到 $server：還沒編譯好，刪掉編譯環境之後就沒有東西可以執行。要整個清掉請用 6-remove-all.cmd"
}
Ok '沒有 TensorFold 程式在執行'

# ---- 列出要刪的東西 ----
Step '盤點'
$delDirs = New-Object System.Collections.Generic.List[string]
if ($All) { if (Test-Path $TfRoot) { $delDirs.Add($TfRoot) } }
elseif (Test-Path $TfRoot) {
    Get-ChildItem -LiteralPath $TfRoot -Force | Where-Object { $KeepInTfRoot -notcontains $_.Name } | ForEach-Object { $delDirs.Add($_.FullName) }
}
foreach ($d in @($OldTfRoot, $OldXgDir, $OldZigDir, $ZigDirectRoot, $ZigCache)) { if (Test-Path $d) { $delDirs.Add($d) } }
$zigPkgs = @(); if (Test-Path $WinGetPkgs) { $zigPkgs = @(Get-ChildItem $WinGetPkgs -Directory -Filter 'zig.zig_*' -ErrorAction SilentlyContinue) }
if ($All) { foreach ($d in @($modelDir, $modelLocks)) { if (Test-Path $d) { $delDirs.Add($d) } } }

$cudaEntries = Get-UninstallEntries $CudaFilter
$vsInsts     = Get-VsInstances
$gitEntries  = Get-UninstallEntries $GitFilter

Write-Host ''
Write-Host '會刪除：' -ForegroundColor Yellow
$total = 0
if ($All) { $s = Get-Size $TfRoot; $total += $s; if ($s) { Write-Host ("  - TensorFold 整個資料夾 {0}（{1}）" -f $TfRoot, (Fmt $s)) } }
else {
    $srcItems = @($delDirs | Where-Object { (Split-Path $_ -Parent) -eq $TfRoot })
    $s = 0; foreach ($i in $srcItems) { $s += Get-Size $i }; $total += $s
    if ($srcItems.Count) { Write-Host ("  - TensorFold 原始碼、.git、.zig-cache、xgrammar 等 {0} 項（{1}）" -f $srcItems.Count, (Fmt $s)) }
}
foreach ($d in @($OldTfRoot, $OldXgDir, $OldZigDir)) { if (Test-Path $d) { $s = Get-Size $d; $total += $s; Write-Host ("  - 舊位置 {0}（{1}）" -f $d, (Fmt $s)) } }
$zs = 0; foreach ($d in @($ZigDirectRoot, $ZigCache) + @($zigPkgs | ForEach-Object FullName)) { $zs += Get-Size $d }; $total += $zs
if ($zs) { Write-Host ("  - Zig 和它的編譯快取（{0}）" -f (Fmt $zs)) }
if ($cudaEntries.Count -or (Test-Path $CudaRoot)) {
    $s = Get-Size $CudaRoot; $total += $s
    Write-Host ("  - CUDA Toolkit（{0}），包含：" -f (Fmt $s))
    $cudaEntries | ForEach-Object { Write-Host "      $($_.DisplayName)" }
}
if ($All -and (Get-NetFirewallRule -DisplayName 'TensorFold (TCP *)' -ErrorAction SilentlyContinue)) { Write-Host '  - 4-run 加的防火牆規則' }
if ($All -and (Test-Path $modelDir)) { $s = Get-Size $modelDir; $total += $s; Write-Host ("  - 模型 {0}（{1}）" -f $ModelRepo, (Fmt $s)) }
Write-Host ("  合計約 {0}（不含 Visual Studio、Git）" -f (Fmt $total))

Write-Host ''
Write-Host '不會動：' -ForegroundColor Green
Write-Host '  - NVIDIA 驅動（RTX Spark 顯示卡本身要用）'
if (-not $All) {
    Write-Host "  - $TfRoot\zig-out（tensorfold-native.exe、tfgrammar.dll、turbojpeg.dll、libwebpdecoder.dll、tf-cuda-test.exe）"
    Write-Host "  - $TfRoot\logs、$TfRoot\lan（API key）、4-run 加的防火牆規則"
    Write-Host "  - 模型 $modelDir"
}
Write-Host '  - 系統長路徑設定、git 全域設定、這個懶人包資料夾'

# ---- Visual Studio、Git 要個別確認 ----
$doVS = $false; $doGit = $false
Write-Host ''
if ($vsInsts.Count) {
    $a = Read-Host "Visual Studio（$($vsInsts -join ', ')）要整個解除安裝嗎？其他專案也用它的話選 N (y/N)"
    $doVS = $a -match '^[Yy]'
}
if ($gitEntries.Count) {
    $a = Read-Host "Git（$($gitEntries[0].DisplayName)）要解除安裝嗎？其他專案也用它的話選 N (y/N)"
    $doGit = $a -match '^[Yy]'
}
Write-Host ''
$a = Read-Host '確定開始刪除？輸入 y 開始，其他任何鍵取消'
if ($a -notmatch '^[Yy]$') { Write-Host '已取消，沒有刪除任何東西。' -ForegroundColor Yellow; exit 0 }

# ---- 只刪編譯環境：先讓執行檔不依賴 CUDA Toolkit / Visual Studio ----
function Get-PeImports([string]$Path) {
    $b = [IO.File]::ReadAllBytes($Path)
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    $nsec = [BitConverter]::ToUInt16($b, $pe + 6)
    $optSize = [BitConverter]::ToUInt16($b, $pe + 20)
    $opt = $pe + 24
    $ddOff = if ([BitConverter]::ToUInt16($b, $opt) -eq 0x20B) { $opt + 112 } else { $opt + 96 }
    $secOff = $opt + $optSize
    $toOff = {
        param([uint32]$rva)
        for ($i = 0; $i -lt $nsec; $i++) {
            $s = $secOff + 40 * $i
            $vsz = [BitConverter]::ToUInt32($b, $s + 8); $va = [BitConverter]::ToUInt32($b, $s + 12)
            $rsz = [BitConverter]::ToUInt32($b, $s + 16); $raw = [BitConverter]::ToUInt32($b, $s + 20)
            if ($rva -ge $va -and $rva -lt ($va + [Math]::Max($vsz, $rsz))) { return [int]($rva - $va + $raw) }
        }
        return -1
    }
    $names = New-Object System.Collections.Generic.List[string]
    # 一般 import（第 1 項，每筆 20 bytes，名稱在 +12）、延遲載入 import（第 13 項，每筆 32 bytes，名稱在 +4）
    foreach ($d in @(@(1, 20, 12), @(13, 32, 4))) {
        $rva = [BitConverter]::ToUInt32($b, $ddOff + 8 * $d[0])
        if (-not $rva) { continue }
        $off = & $toOff $rva
        while ($off -ge 0 -and ($off + $d[1]) -le $b.Length) {
            $nr = [BitConverter]::ToUInt32($b, $off + $d[2]); if ($nr -eq 0) { break }
            $no = & $toOff $nr
            if ($no -ge 0) { $e = $no; while ($e -lt $b.Length -and $b[$e] -ne 0) { $e++ }; $names.Add([Text.Encoding]::ASCII.GetString($b, $no, $e - $no)) }
            $off += $d[1]
        }
    }
    $names | Sort-Object -Unique
}
if (-not $All) {
    Step '確認執行檔需要的 DLL（不能依賴等一下要刪的 CUDA Toolkit / Visual Studio）'
    $sys32 = Join-Path $env:windir 'System32'
    $search = @()
    if (Test-Path $CudaRoot) { Get-ChildItem $CudaRoot -Directory -Filter 'v*' | ForEach-Object { $search += @((Join-Path $_.FullName 'bin'), (Join-Path $_.FullName 'bin\arm64'), (Join-Path $_.FullName 'bin\x64')) } }
    foreach ($i in $vsInsts) { $search += @(Get-ChildItem (Join-Path $i 'VC\Redist\MSVC') -Recurse -Directory -ErrorAction SilentlyContinue | Where-Object { $_.FullName -match '\\arm64\\' } | ForEach-Object FullName) }
    $queue = New-Object System.Collections.Generic.Queue[string]
    foreach ($f in @($server, $grammar, $cudaTest)) { if (Test-Path $f) { $queue.Enqueue($f) } }
    $seen = @{}; $copied = 0; $depOk = $true
    while ($queue.Count) {
        $f = $queue.Dequeue(); if ($seen[$f]) { continue }; $seen[$f] = $true
        $dir = Split-Path $f -Parent
        foreach ($dll in (Get-PeImports $f)) {
            $n = $dll.ToLower()
            if ($n -match '^(api|ext)-ms-' -or $n -eq 'nvcuda.dll') { continue }   # 系統 API set；nvcuda.dll 是驅動提供的
            $local = Join-Path $dir $dll
            if (Test-Path $local) { $queue.Enqueue($local); continue }
            $sysDll = Join-Path $sys32 $dll
            $isVcRt = $n -match '^(vcruntime|msvcp|concrt|vccorlib)140'
            if ((Test-Path $sysDll) -and -not $isVcRt) { continue }
            $src = if (Test-Path $sysDll) { $sysDll } else { $search | ForEach-Object { Join-Path $_ $dll } | Where-Object { Test-Path $_ } | Select-Object -First 1 }
            if ($src) { Copy-Item $src $local -Force; $copied++; Ok "$dll → 複製到 $dir"; $queue.Enqueue($local) }
            else { $depOk = $false; Bad "$(Split-Path $f -Leaf) 需要 $dll，但找不到" }
        }
    }
    if (-not $depOk) { Fail '執行檔缺 DLL，先不要刪編譯環境；重跑 2-build.cmd 確認編譯正常' }
    if ($copied -eq 0) { Ok '只依賴系統內建的 DLL 和 NVIDIA 驅動的 nvcuda.dll，不需要 CUDA Toolkit' }
}

# ---- 刪檔案 ----
Step '刪除 TensorFold 原始碼和舊位置的資料夾'
foreach ($d in $delDirs) { if ($d -notin @($ZigDirectRoot, $ZigCache, $modelDir, $modelLocks)) { Remove-Dir $d } }
if (-not $All -and (Test-Path $TfRoot)) { Ok "保留 $TfRoot 裡的：$((Get-ChildItem -LiteralPath $TfRoot -Force | ForEach-Object Name) -join '、')" }
if ((Test-Path $ReposDir) -and -not (Get-ChildItem $ReposDir -Force -ErrorAction SilentlyContinue)) { Remove-Item $ReposDir -Force -ErrorAction SilentlyContinue; Ok "已刪除空的 $ReposDir" }

Step 'Zig'
if ($zigPkgs.Count -and (Get-Command winget -ErrorAction SilentlyContinue)) {
    winget uninstall --id zig.zig -e --all-versions --silent --accept-source-agreements | Out-Null
}
foreach ($d in @($zigPkgs | ForEach-Object FullName) + @($ZigDirectRoot, $ZigCache)) { Remove-Dir $d }
$zigLink = Join-Path $WinGetLinks 'zig.exe'
if (Test-Path $zigLink) { Remove-Item $zigLink -Force -ErrorAction SilentlyContinue }
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if ($userPath) {
    $kept = ($userPath -split ';') | Where-Object { $_ -and $_ -notmatch '\\zig\.zig_|\\Programs\\zig|^C:\\tools\\zig' }
    $newPath = $kept -join ';'
    if ($newPath -ne $userPath) { [Environment]::SetEnvironmentVariable('Path', $newPath, 'User'); Ok '已從使用者 PATH 拿掉 Zig' }
}
if (Get-Command zig -ErrorAction SilentlyContinue) { $z = (Get-Command zig).Source; if (Test-Path $z) { Warn "還有別的 Zig：$z（不是這套 script 裝的，沒有動）" } }
else { Ok 'Zig 已移除' }

if ($All) {
    Step "模型 $ModelRepo"
    Remove-Dir $modelDir
    Remove-Dir $modelLocks
}

# ---- 系統管理員部分 ----
$needMachine = $cudaEntries.Count -gt 0 -or (Test-Path $CudaRoot) -or $doVS -or $doGit -or
               [Environment]::GetEnvironmentVariable('CUDA_PATH', 'Machine') -or
               ($All -and (Get-NetFirewallRule -DisplayName 'TensorFold (TCP *)' -ErrorAction SilentlyContinue))
if ($needMachine) {
    Step ('移除 CUDA Toolkit' + $(if ($doVS) { '、Visual Studio' }) + $(if ($doGit) { '、Git' }))
    Warn '會跳出系統管理員確認視窗，請按「是」。CUDA 和 Visual Studio 的解除安裝要幾分鐘，請等它跑完'
    $res = Join-Path $env:TEMP ('tensorfold-remove-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-MachinePhase', '-ResultFile', "`"$res`"")
    if ($doVS) { $argList += '-RemoveVS' }
    if ($doGit) { $argList += '-RemoveGit' }
    if ($All) { $argList += '-All' }
    try { Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList $argList }
    catch { Bad 'UAC 被拒絕：CUDA Toolkit / Visual Studio / Git 沒有移除，重跑這個 script 會補做' }
    if (Test-Path $res) {
        foreach ($line in (Get-Content -LiteralPath $res -Encoding UTF8)) {
            if ($line -eq 'REBOOT') { $script:NeedReboot = $true }
            elseif ($line.StartsWith('==> ')) { Write-Host ''; Write-Host $line -ForegroundColor Cyan }
            elseif ($line.StartsWith('[OK]')) { Write-Host "  $line" -ForegroundColor Green }
            elseif ($line.StartsWith('[!!]')) { Write-Host "  $line" -ForegroundColor Yellow }
            elseif ($line.StartsWith('[X]')) { Write-Host "  $line" -ForegroundColor Red; $script:Problems.Add($line.Substring(4).Trim()) }
        }
        Remove-Item $res -Force -ErrorAction SilentlyContinue
    }
}

# ---- 只刪編譯環境：確認還能跑 ----
if (-not $All) {
    Step '確認執行環境還在'
    $nvidia = & nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>$null | Select-Object -First 1
    if ($nvidia) { Ok "NVIDIA 驅動：$nvidia" } else { Bad 'nvidia-smi 沒有回應：驅動有問題，這不是這個 script 動的，請確認驅動' }
    $out = Join-Path $env:TEMP 'tensorfold-check-out.txt'; $err = Join-Path $env:TEMP 'tensorfold-check-err.txt'
    $p = Start-Process -FilePath $server -ArgumentList '--version' -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err
    if (-not $p.WaitForExit(20000)) { $p.Kill(); Ok 'tensorfold-native.exe 可以啟動' }
    elseif ($p.ExitCode -in @(-1073741515, -1073741701)) { Bad ('tensorfold-native.exe 啟動失敗：缺 DLL（結束代碼 0x{0:X8}）' -f $p.ExitCode) }
    else { Ok 'tensorfold-native.exe 可以啟動' }
    Remove-Item $out, $err -Force -ErrorAction SilentlyContinue
    if ((Test-Path $grammar) -and $env:PROCESSOR_ARCHITECTURE -eq 'ARM64') {
        Add-Type -Namespace TfRemove -Name K -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] public static extern IntPtr LoadLibraryExW(string f, IntPtr h, uint flags);
[DllImport("kernel32.dll")] public static extern bool FreeLibrary(IntPtr h);
'@
        # LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS：只找 dll 自己的資料夾和系統資料夾
        $h = [TfRemove.K]::LoadLibraryExW($grammar, [IntPtr]::Zero, 0x1100)
        if ($h -ne [IntPtr]::Zero) { [void][TfRemove.K]::FreeLibrary($h); Ok 'tfgrammar.dll 可以載入（tool calling 可用）' }
        else { Bad "tfgrammar.dll 載入失敗（Win32 錯誤 $([Runtime.InteropServices.Marshal]::GetLastWin32Error())），tool calling 會回 HTTP 400" }
    }
    if (Test-Path (Join-Path $snapshot 'config.json')) { Ok "模型還在：$snapshot" } else { Warn '模型還沒下載（步驟 3）' }
}

# ---- 結果 ----
Write-Host ''
Write-Host '================ 結果 ================' -ForegroundColor Cyan
if ($script:Problems.Count -eq 0) {
    if ($All) { Write-Host '已全部刪除。NVIDIA 驅動保留。要重新來過就從 1-setup.cmd 開始。' -ForegroundColor Green }
    else { Write-Host '編譯環境已刪除，4-run.cmd 照常可以用。要更新版本或重編，從 1-setup.cmd 開始會全部裝回來。' -ForegroundColor Green }
} else {
    Write-Host "有 $($script:Problems.Count) 個問題，處理完可以重跑這個 script（已經刪掉的會跳過）：" -ForegroundColor Red
    $script:Problems | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
}
if ($script:NeedReboot) { Write-Host '有解除安裝需要重開機才會完成，請重開機。' -ForegroundColor Yellow }
if ($script:Problems.Count -eq 0) { exit 0 } else { exit 1 }
