<#
  TensorFold on NVIDIA RTX Spark (Windows on Arm) - 步驟 2/4：編譯

  做的事：
    - 載入 Visual Studio 的 ARM64 編譯環境（vcvarsall arm64）
    - 設定 CL=/utf-8（避免繁中 Windows 的 Big5 字碼頁讀錯原始碼）
    - 原始碼是哪一版，就套用那一版的修正檔 tensorfold-<版本>-windows-arm64.patch
      （已套用就跳過；新版沒有修正檔就用原版直接試編）
    - 編譯失敗時：整理 AI debug 資料包（錯誤、環境、提示詞），提示詞複製到剪貼簿；
      有裝 Claude Code 的話，可以直接開一個 Claude Code 視窗來修
    - zig build native install -Dsm=121（RTX Spark N1X = sm_121）
    - 編譯 tfgrammar.dll（tool calling / 結構化輸出需要）
    - 跑 GPU 測試：tf-cuda-test info / smoke / glue

  參數：
    -Clean      清掉 .zig-cache 和 zig-out 後全部重編
    -SkipTests  不跑 GPU 測試
  紀錄檔：%USERPROFILE%\source\repos\TensorFold\logs\
#>
param([switch]$Clean, [switch]$SkipTests)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

# ---------------- 設定 ----------------
$ReposDir   = Join-Path $env:USERPROFILE 'source\repos'
$TfRoot     = Join-Path $ReposDir 'TensorFold'
$XgDir      = Join-Path $TfRoot 'xgrammar'   # 跟官方 docs/WINDOWS.md 一樣，放在 TensorFold 資料夾裡
$XgRepo     = 'https://github.com/mlc-ai/xgrammar'
$XgFallbackTag = 'v0.2.8'
$Sm         = '121'
# --------------------------------------

function Step([string]$m) { Write-Host ''; Write-Host "==> $m" -ForegroundColor Cyan }
function Ok([string]$m)   { Write-Host "  [OK] $m" -ForegroundColor Green }
function Warn([string]$m) { Write-Host "  [!!] $m" -ForegroundColor Yellow }
function Fail([string]$m) { Write-Host "  [X]  $m" -ForegroundColor Red; Write-Host ''; Write-Host '編譯沒有完成。' -ForegroundColor Red; exit 1 }
function Find-Zig([string]$Version) {
    $roots = @((Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'), (Join-Path $env:ProgramFiles 'WinGet\Packages'))
    foreach ($r in $roots) {
        if (-not (Test-Path $r)) { continue }
        $hit = Get-ChildItem $r -Directory -Filter 'zig.zig_*' -ErrorAction SilentlyContinue |
            ForEach-Object { Get-ChildItem $_.FullName -Recurse -Filter 'zig.exe' -ErrorAction SilentlyContinue } |
            Where-Object { $_.FullName -like "*\zig-aarch64-windows-$Version\zig.exe" } |
            Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    $direct = Join-Path $env:LOCALAPPDATA "Programs\zig\zig-aarch64-windows-$Version\zig.exe"
    if (Test-Path $direct) { return $direct }
    $g = Get-Command zig -ErrorAction SilentlyContinue
    if ($g -and ((& $g.Source version 2>&1 | Out-String).Trim() -eq $Version)) { return $g.Source }
    return $null
}
# 執行外部程式：畫面顯示、同時寫進紀錄檔，回傳結束代碼
function Invoke-Logged([string]$Exe, [string[]]$ArgList, [string]$LogFile) {
    $sw = New-Object IO.StreamWriter($LogFile, $true, (New-Object Text.UTF8Encoding($false)))
    try { & $Exe @ArgList 2>&1 | ForEach-Object { $s = "$_"; $sw.WriteLine($s); Write-Host $s } }
    finally { $sw.Close() }
    return $LASTEXITCODE
}
# 編譯用：Zig 直接輸出到視窗，才會顯示進度列（輸出接到檔案時 Zig 會關掉進度列）
# 失敗時再跑一次、把輸出存進紀錄檔：已經編好的部分會跳過，只會重跑失敗的那一步
function Invoke-Build([string]$Exe, [string[]]$ArgList, [string]$LogFile) {
    Write-Host '  下面是 Zig 的進度列：[完成數/總數] 加上正在編譯的項目。' -ForegroundColor DarkGray
    Write-Host '  nvcc 編一個 CUDA kernel 檔可能要好幾分鐘，進度列停在同一項是正常的，不是當機。' -ForegroundColor DarkGray
    $started = Get-Date
    # 有空白的參數（例如 nvcc 在 C:\Program Files 底下）要加引號
    $argLine = ($ArgList | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    $p = Start-Process -FilePath $Exe -ArgumentList $argLine -WorkingDirectory (Get-Location).Path -NoNewWindow -PassThru
    $null = $p.Handle   # 先取 Handle，不然 -NoNewWindow 時拿不到結束代碼
    $p.WaitForExit()
    $code = $p.ExitCode
    $t = (Get-Date) - $started
    $msg = '{0}（結束代碼 {1}，花了 {2} 分 {3} 秒）' -f ($ArgList -join ' '), $code, [int][Math]::Floor($t.TotalMinutes), $t.Seconds
    Write-Host "  $msg" -ForegroundColor DarkGray
    [IO.File]::AppendAllText($LogFile, "$Exe $msg`r`n", (New-Object Text.UTF8Encoding($false)))
    if ($code -ne 0) {
        Write-Host ''
        Write-Host '  再跑一次把錯誤訊息存進紀錄檔（已經編好的部分會跳過，很快）' -ForegroundColor Yellow
        [void](Invoke-Logged $Exe $ArgList $LogFile)
    }
    return $code
}

# 編譯失敗時：整理給 AI 的 debug 資料包，必要時開 Claude Code 來修
function New-AiDebugBundle([string]$Stage, [string]$Log) {
    $dir = Join-Path $LogDir "ai-debug-$stamp"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    # 錯誤摘要：每個 error 前後各幾行，最多 60 處，再加上紀錄檔最後 150 行
    $hits = Select-String -Path $Log -Pattern 'error' -Context 3, 3 | Select-Object -Last 60
    $sb = New-Object Text.StringBuilder
    foreach ($h in $hits) {
        [void]$sb.AppendLine("---- line $($h.LineNumber) ----")
        $h.Context.PreContext | ForEach-Object { [void]$sb.AppendLine($_) }
        [void]$sb.AppendLine($h.Line)
        $h.Context.PostContext | ForEach-Object { [void]$sb.AppendLine($_) }
    }
    [void]$sb.AppendLine(''); [void]$sb.AppendLine('==== 紀錄檔最後 150 行 ====')
    Get-Content $Log -Tail 150 | ForEach-Object { [void]$sb.AppendLine($_) }
    [IO.File]::WriteAllText((Join-Path $dir 'errors.txt'), $sb.ToString(), (New-Object Text.UTF8Encoding($false)))
    Copy-Item $Log (Join-Path $dir 'full.log') -Force
    # 環境
    $os = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue)
    $drv = (& nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>$null | Select-Object -First 1)
    $envText = @(
        "TensorFold : $TfTag（$(& git -C $TfRoot rev-parse HEAD 2>$null)）",
        "失敗階段   : $Stage",
        "Windows    : $($os.ProductName) $($os.DisplayVersion) build $($os.CurrentBuild).$($os.UBR)",
        "GPU / 驅動 : $drv",
        "Zig        : $zig（$(& $zig version 2>&1)）",
        "nvcc       : $nvcc",
        "nvcc 版本  : $((& $nvcc --version 2>&1 | Select-String 'release') -join ' ')",
        "cl.exe     : $clBanner",
        "CL 環境變數: $env:CL",
        "編譯指令   : zig build native install -Dsm=$Sm -Dstrip=true `"-Dnvcc=$nvcc`"",
        "",
        "git status :"
    ) + @(& git -C $TfRoot status --porcelain 2>$null)
    [IO.File]::WriteAllText((Join-Path $dir 'environment.txt'), ($envText -join "`r`n"), (New-Object Text.UTF8Encoding($false)))
    # 舊版修正檔當參考
    $refs = @(Get-ChildItem $PSScriptRoot -Filter 'tensorfold-*-windows-arm64.patch' -ErrorAction SilentlyContinue)
    foreach ($r in $refs) { Copy-Item $r.FullName (Join-Path $dir ('reference-' + $r.Name)) -Force }
    $refNote = if ($refs.Count -gt 0) { "同資料夾的 reference-*.patch 是舊版本的 Windows 修正，常見問題可以參考：MSVC 規則下顯式實例化要寫出 __restrict__、Linux 才有的 API（clock_gettime、pthread、socket 等）要改用 zig/src/platform 的跨平台介面、只能在 Linux 跑的工具在 Windows 上不編譯。" } else { '' }
    $patchOut = Join-Path $PSScriptRoot "tensorfold-$TfVer-windows-arm64.patch"
    $prompt = @"
TensorFold $TfTag 在 Windows on Arm（NVIDIA RTX Spark N1X，sm_121）上編譯失敗，請幫我修好，並做出這個版本專用的修正檔。

- 原始碼：$TfRoot（git tag $TfTag）
- 失敗階段：$Stage
- debug 資料夾：$dir
  - errors.txt：錯誤行和前後文
  - full.log：完整紀錄
  - environment.txt：版本和環境
$refNote

要求：
1. 先讀 errors.txt 和 environment.txt，找出根本原因，說明是 TensorFold 的原始碼問題、還是我的環境問題。
2. 只修 Windows 上的編譯問題，不要改 CUDA kernel 的計算邏輯或數值。
3. 改完在原始碼資料夾執行：git diff --output="$patchOut"（用 --output，不要用 > 轉向，PowerShell 5.1 會存成 UTF-16，git apply 讀不了）
4. 跟我說改了哪些檔案、為什麼改，然後我會重跑 2-build.cmd 驗證；GPU 測試 glue 必須全部 byte-equal。
"@
    $promptFile = Join-Path $dir 'prompt.md'
    [IO.File]::WriteAllText($promptFile, $prompt, (New-Object Text.UTF8Encoding($false)))
    try { Set-Clipboard -Value $prompt; $clip = $true } catch { $clip = $false }

    Write-Host ''
    Write-Host '================ 用 AI 來 debug ================' -ForegroundColor Magenta
    Write-Host "debug 資料包：$dir"
    if ($clip) { Write-Host '提示詞已經複製到剪貼簿：直接貼到 Claude 對話裡，再把 errors.txt 和 environment.txt 一起附上。' }
    else { Write-Host "提示詞在：$promptFile" }
    Start-Process explorer.exe $dir
    if (Get-Command claude -ErrorAction SilentlyContinue) {
        $ans = Read-Host '偵測到 Claude Code，要開一個視窗讓它直接在原始碼資料夾裡修嗎？(y/N)'
        if ($ans -match '^[Yy]') {
            $ask = "請讀 $promptFile 並照裡面的要求修正編譯錯誤"
            Start-Process -FilePath 'cmd.exe' -WorkingDirectory $TfRoot -ArgumentList "/k title Claude Code - TensorFold $TfTag debug & claude `"$ask`""
            Write-Host '已開啟 Claude Code 視窗。修好後重跑 2-build.cmd。'
        }
    } else {
        Write-Host '沒有偵測到 Claude Code（claude 指令）。裝了之後，下次編譯失敗可以直接接進來修。'
    }
}

if (-not (Test-Path (Join-Path $TfRoot '.git'))) { Fail "找不到 $TfRoot，請先跑步驟 1" }
$LogDir = Join-Path $TfRoot 'logs'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

# 1. Zig：版本以 repo 的 .zig-version 為準
$zigVerFile = Join-Path $TfRoot '.zig-version'
if (-not (Test-Path $zigVerFile)) { Fail "找不到 $zigVerFile" }
$ZigVersion = (Get-Content $zigVerFile -Raw).Trim()
Step "Zig $ZigVersion（.zig-version 指定的版本）"
$zig = Find-Zig $ZigVersion
if (-not $zig) { Fail "找不到 Zig $ZigVersion，請先跑步驟 1" }
Ok $zig

# 2. Visual Studio ARM64 環境
Step '載入 Visual Studio ARM64 編譯環境（vcvarsall arm64）'
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path $vswhere)) { Fail '找不到 Visual Studio，請先跑步驟 1' }
$vcvars = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.ARM64 -find 'VC\Auxiliary\Build\vcvarsall.bat' | Select-Object -First 1
if (-not $vcvars) { Fail '找不到有 ARM64 編譯器的 Visual Studio，請先跑步驟 1' }
$tmpCmd = Join-Path $env:TEMP 'tensorfold-vcvars.cmd'
Set-Content -Path $tmpCmd -Encoding ASCII -Value @("@call `"$vcvars`" arm64 >nul 2>&1", '@set')
foreach ($line in (& cmd.exe /d /c $tmpCmd)) {
    if ($line -match '^([^=]+)=(.*)$') { [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process') }
}
Remove-Item $tmpCmd -ErrorAction SilentlyContinue
$clBanner = (& cl.exe 2>&1 | Select-Object -First 1 | Out-String).Trim()
if ($clBanner -notmatch 'ARM64') { Fail "cl.exe 不是 ARM64 版：$clBanner" }
Ok $clBanner
$env:CL = '/utf-8'
Ok 'CL=/utf-8'

# 3. nvcc
Step 'CUDA nvcc'
$cuda = $env:CUDA_PATH
if (-not $cuda) { $cuda = [Environment]::GetEnvironmentVariable('CUDA_PATH', 'Machine') }
$nvcc = $null
if ($cuda) { foreach ($c in @((Join-Path $cuda 'bin\nvcc.exe'), (Join-Path $cuda 'bin\arm64\nvcc.exe'))) { if (Test-Path $c) { $nvcc = $c; break } } }
if (-not $nvcc) { $g = Get-Command nvcc -ErrorAction SilentlyContinue; if ($g) { $nvcc = $g.Source } }
if (-not $nvcc) { Fail '找不到 nvcc，請先安裝 CUDA Toolkit（arm64）' }
$nv = (& $nvcc --version 2>&1 | Out-String)
if ($nv -match 'release (\d+\.\d+)') { Ok "CUDA $($Matches[1])：$nvcc" } else { Ok $nvcc }

# 4. 原始碼版本
Step '確認原始碼版本'
Push-Location $TfRoot
$TfTag = (& git describe --tags --exact-match HEAD 2>$null)
if (-not $TfTag) { Pop-Location; Fail "$TfRoot 不在任何發布版本（tag）上，請先跑步驟 1" }
$TfVer = $TfTag.TrimStart('v')
Ok "$TfRoot（$TfTag）"

# 5. Patch：只套用這個版本專用的修正檔
$PatchName = "tensorfold-$TfVer-windows-arm64.patch"
$patchHere = Join-Path $PSScriptRoot $PatchName
$patchDir = Join-Path $TfRoot 'patches'
$patchInRepo = Join-Path $patchDir $PatchName
if (Test-Path $patchHere) { New-Item -ItemType Directory -Force -Path $patchDir | Out-Null; Copy-Item $patchHere $patchInRepo -Force }
$HasPatch = Test-Path $patchInRepo
if ($HasPatch) {
    Step "套用 Windows ARM64 修正（$PatchName）"
    $rel = "patches/$PatchName"
    & git apply --reverse --check $rel 2>$null
    if ($LASTEXITCODE -eq 0) {
        Ok '已經套用過了'
    } else {
        & git apply --check $rel 2>$null
        if ($LASTEXITCODE -ne 0) {
            $files = @(Select-String -Path $patchInRepo -Pattern '^\+\+\+ b/(.+)$' | ForEach-Object { $_.Matches[0].Groups[1].Value })
            Warn "修正只套用了一部分，先把這幾個檔案還原成 $TfTag 原版再重新套用：$($files -join ', ')"
            & git checkout $TfTag -- @files
        }
        & git apply $rel
        if ($LASTEXITCODE -ne 0) { Pop-Location; Fail 'patch 套用失敗' }
        Ok '套用完成'
    }
} else {
    Step "Windows ARM64 修正"
    Warn "$TfTag 沒有修正檔（$PatchName），先用原版直接試編"
}

# 6. 編譯 server
if ($Clean) {
    Step '清除舊的編譯結果'
    Remove-Item -Recurse -Force (Join-Path $TfRoot '.zig-cache'), (Join-Path $TfRoot 'zig-out') -ErrorAction SilentlyContinue
    Ok '已清除'
}
Step "編譯 TensorFold（sm_$Sm，第一次會很久）"
$buildLog = Join-Path $LogDir "build-$stamp.log"
$code = Invoke-Build $zig @('build', 'native', 'install', "-Dsm=$Sm", '-Dstrip=true', "-Dnvcc=$nvcc") $buildLog
if ($code -ne 0) {
    Write-Host ''
    Write-Host '---- 紀錄檔裡的錯誤行 ----' -ForegroundColor Yellow
    Select-String -Path $buildLog -Pattern 'error' | Select-Object -Last 30 | ForEach-Object { Write-Host $_.Line }
    Pop-Location
    if (-not $HasPatch) { Write-Host ''; Write-Host "$TfTag 還沒有 Windows 修正檔，用原版編譯失敗是預期中可能發生的。" -ForegroundColor Yellow }
    New-AiDebugBundle 'zig build native install（server + CUDA kernel）' $buildLog
    Fail "編譯失敗（結束代碼 $code），完整紀錄：$buildLog"
}
$server = Join-Path $TfRoot 'zig-out\native\bin\tensorfold-native.exe'
$cudaTest = Join-Path $TfRoot 'zig-out\bin\tf-cuda-test.exe'
if (-not (Test-Path $server)) { Pop-Location; Fail "編譯回報成功，但找不到 $server" }
Ok $server

# 7. grammar
$XgTag = $XgFallbackTag
$winDoc = Join-Path $TfRoot 'docs\WINDOWS.md'
if (Test-Path $winDoc) {
    $m = Select-String -Path $winDoc -Pattern '--branch (v[0-9][0-9.]*) --recurse-submodules https://github.com/mlc-ai/xgrammar' | Select-Object -First 1
    if ($m) { $XgTag = $m.Matches[0].Groups[1].Value }
}
Step "編譯 tfgrammar.dll（xgrammar $XgTag）"
$xg = $null
foreach ($d in @($XgDir, (Join-Path $ReposDir 'xgrammar'))) { if (Test-Path (Join-Path $d '.git')) { $xg = $d; break } }
if (-not $xg) {
    & git clone --branch $XgTag --recurse-submodules $XgRepo $XgDir
    if ($LASTEXITCODE -ne 0) { Pop-Location; Fail 'clone xgrammar 失敗' }
    $xg = $XgDir
}
$grammarLog = Join-Path $LogDir "grammar-$stamp.log"
$code = Invoke-Build $zig @('build', 'grammar', "-Dxgrammar=$xg") $grammarLog
$dll = Join-Path $TfRoot 'zig-out\native\lib\tfgrammar.dll'
if ($code -ne 0 -or -not (Test-Path $dll)) { Warn "tfgrammar.dll 編譯失敗（紀錄：$grammarLog）。伺服器還是能跑，但 tool calling 會回 HTTP 400" } else { Ok $dll }
Pop-Location

# 8. GPU 測試
if (-not $SkipTests) {
    Step 'GPU 測試（smoke 裡有兩行 error 是故意測拒絕行為，最後是 PASS 就正常）'
    $testLog = Join-Path $LogDir "gpu-test-$stamp.log"
    $allOk = $true
    foreach ($t in @('info', 'smoke', 'glue')) {
        Write-Host "  -- tf-cuda-test $t" -ForegroundColor DarkCyan
        $c = Invoke-Logged $cudaTest @($t) $testLog
        if ($c -ne 0) { $allOk = $false; Write-Host "  [X]  $t 失敗（結束代碼 $c）" -ForegroundColor Red }
    }
    if ($allOk) { Ok '全部通過（對照官方 N1X 紀錄：sm_121、48 SMs、glue 全部 byte-equal）' } else {
        New-AiDebugBundle 'GPU 測試（tf-cuda-test info / smoke / glue）' $testLog
        Fail "GPU 測試沒有全部通過，紀錄：$testLog"
    }
}

Write-Host ''
Write-Host "$TfTag 編譯完成，可以執行步驟 3（下載模型）。" -ForegroundColor Green
exit 0
