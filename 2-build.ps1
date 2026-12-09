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
    - 編譯讀圖（--vision）用的圖片解碼程式庫，放到 zig-out\native\lib：
        turbojpeg.dll       libjpeg-turbo 3.1.4.1（JPEG；TensorFold 只認這一版）
        libwebpdecoder.dll  libwebp 1.6.0（WebP；TensorFold 只認這一版）
      原始碼放在 TensorFold\deps，用 CMake + MSVC 編成 ARM64、靜態連結 C runtime
      （不依賴 Visual Studio 的 DLL，5-remove-build 之後照常能用）。已經編好的會跳過。
      編不起來只會警告：伺服器照常能用，只是那種格式的圖片會被拒絕。
    - 讀影片用的 tfvideo.dll：下載 BtbN 編好的 FFmpeg（Windows ARM64、LGPL、共用 DLL 版）到 TensorFold\deps\ffmpeg，
      版本照 TensorFold 要求的（zig\build\video.zig），可以比要求的新，不能比它舊，
      用 zig build video 編出 tfvideo.dll，再把它用到的 FFmpeg DLL 複製到伺服器旁邊。每次都清掉舊的、重新下載最新版。
      失敗只會警告：伺服器照常能用，只是不能送影片。
    - Qwen4 的 tokenizer：放到 zig-out\native\share\tensorfold\tokenizers\qwen4-ultra
      （官方只有 macOS/Linux 發布壓縮檔附，自己編譯沒有；沒有的話 Qwen4 模型會拒絕啟動）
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
# 讀圖用的圖片解碼程式庫：版本要跟 TensorFold 要求的完全一樣（其他版本會被拒絕）
$DepsDir    = Join-Path $TfRoot 'deps'
$JpegRepo   = 'https://github.com/libjpeg-turbo/libjpeg-turbo.git'
$JpegTag    = '3.1.4.1'
$WebpRepo   = 'https://github.com/webmproject/libwebp.git'
$WebpTag    = 'v1.6.0'
# 讀影片用的 FFmpeg：BtbN 編好的 Windows ARM64 共用 DLL 版（LGPL）
# 版本照 TensorFold 的要求（zig\build\video.zig 的 pinned），從 BtbN 現有的分支挑「不比要求舊、而且最接近」的那個
$FFmpegApi  = 'https://api.github.com/repos/BtbN/FFmpeg-Builds/releases/tags/latest'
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
# cl.exe 的版本資訊印在 stderr；在 Windows PowerShell 5.1 直接用 2>&1 接會變成紅色的 NativeCommandError，
# 所以交給 cmd.exe 自己把 stderr 併進 stdout
$clBanner = (& cmd.exe /d /c 'cl.exe 2>&1' | Select-Object -First 1 | Out-String).Trim()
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

# 4. 原始碼版本：步驟 1 已經確認過，這裡不再檢查，只讀出 tag 來選修正檔
Push-Location $TfRoot
$TfTag = (& git describe --tags --exact-match HEAD 2>$null)
$TfVer = "$TfTag".TrimStart('v')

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

# 8. 讀圖（--vision）用的圖片解碼程式庫
# 從原始碼編 ARM64 DLL：官方沒有 Windows ARM64 的 libwebp，libjpeg-turbo 的官方 ARM64 版是安裝程式，
# 自己編可以放在 TensorFold 資料夾裡、不動系統，版本也固定
$LibDir = Join-Path $TfRoot 'zig-out\native\lib'
$cmake = (Get-Command cmake -ErrorAction SilentlyContinue).Source
function Build-DecoderDll([string]$Name, [string]$Repo, [string]$Tag, [string[]]$CMakeArgs, [string]$Pattern, [string]$OutName) {
    Step "編譯 $OutName（$Name $Tag，讀圖用）"
    $out = Join-Path $LibDir $OutName
    $tagFile = "$out.version"
    if ((Test-Path $out) -and (Test-Path $tagFile) -and ((Get-Content $tagFile -Raw).Trim() -eq $Tag)) { Ok "已經編好了：$out"; return }
    if (-not $cmake) { Warn "找不到 CMake，跳過 $OutName：先重跑 1-setup.cmd 補裝 Visual Studio 的 CMake 元件"; return }
    $src = Join-Path $DepsDir $Name
    New-Item -ItemType Directory -Force -Path $DepsDir | Out-Null
    if (-not (Test-Path (Join-Path $src '.git'))) {
        Remove-Item -Recurse -Force $src -ErrorAction SilentlyContinue
        & git clone --quiet --depth 1 --branch $Tag $Repo $src
        if ($LASTEXITCODE -ne 0) { Warn "下載 $Name $Tag 原始碼失敗（網路？），跳過 $OutName"; return }
    }
    $cur = (& git -C $src describe --tags --exact-match HEAD 2>$null)
    if ($cur -ne $Tag) {
        & git -C $src fetch --quiet --depth 1 origin tag $Tag
        & git -C $src checkout --quiet $Tag
        $cur = (& git -C $src describe --tags --exact-match HEAD 2>$null)
        if ($cur -ne $Tag) { Warn "$src 切不到 $Tag（目前 '$cur'），跳過 $OutName"; return }
    }
    $bld = Join-Path $DepsDir "build-$Name"
    Remove-Item -Recurse -Force $bld -ErrorAction SilentlyContinue
    $log = Join-Path $LogDir "$Name-$stamp.log"
    # 明確指定 ARM64（CMake 本身可能是 x64 版、在模擬下執行，會誤判成 x64）；靜態連結 C runtime
    $cfg = @('-S', $src, '-B', $bld, '-G', 'NMake Makefiles', '-DCMAKE_BUILD_TYPE=Release',
             '-DCMAKE_SYSTEM_NAME=Windows', '-DCMAKE_SYSTEM_PROCESSOR=ARM64',
             '-DCMAKE_POLICY_DEFAULT_CMP0091=NEW', '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded',
             '-DCMAKE_POLICY_VERSION_MINIMUM=3.5') + $CMakeArgs
    $c = Invoke-Logged $cmake $cfg $log
    if ($c -eq 0) { $c = Invoke-Logged $cmake @('--build', $bld) $log }
    if ($c -ne 0) { Warn "$OutName 編譯失敗（紀錄：$log）。伺服器照常能用，只是這種格式的圖片會被拒絕"; return }
    $dll = Get-ChildItem $bld -Recurse -Filter '*.dll' -ErrorAction SilentlyContinue | Where-Object { $_.Name -like $Pattern } | Select-Object -First 1
    if (-not $dll) { Warn "編譯回報成功，但在 $bld 找不到 $Pattern（紀錄：$log）"; return }
    $arch = Get-PeArch $dll.FullName
    if ($arch -ne 'ARM64') { Warn "$($dll.Name) 編成了 $arch，不是 ARM64，不使用（紀錄：$log）"; return }
    New-Item -ItemType Directory -Force -Path $LibDir | Out-Null
    Copy-Item $dll.FullName $out -Force
    [IO.File]::WriteAllText($tagFile, $Tag, (New-Object Text.UTF8Encoding($false)))
    # 確認不依賴 Visual Studio 的 C runtime DLL（5-remove-build 會刪掉 Visual Studio）
    $deps = @(& dumpbin /nologo /dependents $out 2>$null | Where-Object { $_ -match '^\s+\S+\.dll\s*$' } | ForEach-Object { $_.Trim() })
    $crt = @($deps | Where-Object { $_ -match '^(vcruntime|msvcp|ucrtbase)' -or $_ -match '^api-ms-win-crt' })
    if ($crt.Count -gt 0) { Warn "$OutName 依賴 $($crt -join '、')：現在能用，但移除 Visual Studio 後可能載入失敗" }
    Ok "$out（ARM64$(if ($deps.Count) { '，依賴：' + ($deps -join '、') })）"
}
Build-DecoderDll 'libjpeg-turbo' $JpegRepo $JpegTag @('-DENABLE_STATIC=OFF', '-DENABLE_SHARED=ON', '-DWITH_TURBOJPEG=ON', '-DWITH_JAVA=OFF', '-DWITH_TOOLS=OFF', '-DWITH_TESTS=OFF', '-DWITH_CRT_DLL=OFF') 'turbojpeg.dll' 'turbojpeg.dll'
Build-DecoderDll 'libwebp' $WebpRepo $WebpTag @('-DBUILD_SHARED_LIBS=ON', '-DWEBP_BUILD_ANIM_UTILS=OFF', '-DWEBP_BUILD_CWEBP=OFF', '-DWEBP_BUILD_DWEBP=OFF', '-DWEBP_BUILD_GIF2WEBP=OFF', '-DWEBP_BUILD_IMG2WEBP=OFF', '-DWEBP_BUILD_VWEBP=OFF', '-DWEBP_BUILD_WEBPINFO=OFF', '-DWEBP_BUILD_WEBPMUX=OFF', '-DWEBP_BUILD_EXTRAS=OFF', '-DWEBP_BUILD_LIBWEBPMUX=OFF') '*webpdecoder*.dll' 'libwebpdecoder.dll'

# 9. 讀影片（--vision）用的 tfvideo.dll
# FFmpeg 用 BtbN 編好的 Windows ARM64 共用 DLL 版；TensorFold 原本只支援靜態連結，修正檔讓 Windows 改連 import library
function Build-TfVideo {
    Step 'tfvideo.dll（讀影片用，FFmpeg 用 BtbN 編好的 Windows ARM64 版）'
    # TensorFold 要求的 FFmpeg 版本
    $m = Select-String -Path (Join-Path $TfRoot 'zig\build\video.zig') -Pattern 'pub const pinned = "([0-9]+\.[0-9]+(\.[0-9]+)?)"' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $m) { $m = Select-String -Path (Join-Path $TfRoot 'tools\zig\build_ffmpeg.sh') -Pattern '^version=([0-9]+\.[0-9]+(\.[0-9]+)?)' -ErrorAction SilentlyContinue | Select-Object -First 1 }
    if (-not $m) { Warn '讀不到 TensorFold 要求的 FFmpeg 版本（zig\build\video.zig、tools\zig\build_ffmpeg.sh）。跳過 tfvideo.dll'; return }
    $ffNeed = [version]$m.Matches[0].Groups[1].Value
    $ffNeedBranch = [version]('{0}.{1}' -f $ffNeed.Major, $ffNeed.Minor)
    Ok "TensorFold $TfTag 要求 FFmpeg $ffNeed（可以更新，不能更舊）"
    # BtbN 現有的 Windows ARM64 LGPL 共用 DLL 版：挑分支版本 >= 要求、而且最接近的（不用 master）
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    try { $rel = Invoke-RestMethod -Uri $FFmpegApi -Headers @{ 'User-Agent' = 'TensorFold-RTX-Spark-Scripts' } }
    catch { Warn "查不到 BtbN 的 FFmpeg 清單（網路？）：$($_.Exception.Message)。跳過 tfvideo.dll"; return }
    $cands = @($rel.assets | ForEach-Object {
        if ($_.name -match '^ffmpeg-n(\d+)\.(\d+)-latest-winarm64-lgpl-shared-[0-9.]+\.zip$') {
            [pscustomobject]@{ Ver = [version]('{0}.{1}' -f $Matches[1], $Matches[2]); Url = $_.browser_download_url }
        }
    })
    $pick = $cands | Where-Object { $_.Ver -ge $ffNeedBranch } | Sort-Object Ver | Select-Object -First 1
    if (-not $pick) {
        Warn "BtbN 沒有 FFmpeg $ffNeedBranch 以上的 Windows ARM64 版（現有：$((@($cands | ForEach-Object { $_.Ver.ToString() }) -join '、'))）。跳過 tfvideo.dll"; return
    }
    $FFmpegUrl = $pick.Url
    Ok "選用 BtbN 的 FFmpeg $($pick.Ver) 分支"
    $ff = Join-Path $DepsDir 'ffmpeg'
    $out = Join-Path $LibDir 'tfvideo.dll'
    $binDir = Join-Path $TfRoot 'zig-out\native\bin'
    # 每次編譯都清掉舊的 FFmpeg，重新下載 BtbN 這個分支最新的版本
    $zip = Join-Path $DepsDir 'ffmpeg-winarm64.zip'
    $tmp = Join-Path $DepsDir 'ffmpeg-extract'
    Remove-Item -Recurse -Force $ff, $tmp, $zip -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $DepsDir | Out-Null
    Write-Host "  下載 $FFmpegUrl"
    try { Invoke-WebRequest -Uri $FFmpegUrl -OutFile $zip -UseBasicParsing }
    catch { Warn "下載 FFmpeg 失敗（網路？）：$($_.Exception.Message)。跳過 tfvideo.dll"; return }
    try { Expand-Archive -Path $zip -DestinationPath $tmp -Force }
    catch { Remove-Item -Recurse -Force $tmp, $zip -ErrorAction SilentlyContinue; Warn "解壓縮 FFmpeg 失敗：$($_.Exception.Message)。跳過 tfvideo.dll"; return }
    $inner = Get-ChildItem $tmp -Directory | Select-Object -First 1
    if (-not $inner -or -not (Test-Path (Join-Path $inner.FullName 'lib\libavcodec.dll.a'))) {
        Remove-Item -Recurse -Force $tmp, $zip -ErrorAction SilentlyContinue
        Warn '下載的 FFmpeg 裡找不到 lib\libavcodec.dll.a（BtbN 改了打包方式？）。跳過 tfvideo.dll'; return
    }
    Move-Item $inner.FullName $ff
    Remove-Item -Recurse -Force $tmp, $zip -ErrorAction SilentlyContinue
    $ffVer = '?'
    $m = Select-String -Path (Join-Path $ff 'include\libavutil\ffversion.h') -Pattern 'FFMPEG_VERSION\s+"([^"]+)"' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($m) { $ffVer = $m.Matches[0].Groups[1].Value }
    Ok "FFmpeg $ffVer：$ff"
    if ($ffVer -match '^n?(\d+)\.(\d+)(?:\.(\d+))?') {
        $patchNo = if ($Matches[3]) { $Matches[3] } else { '0' }
        $ffGot = [version]('{0}.{1}.{2}' -f $Matches[1], $Matches[2], $patchNo)
        $need3 = [version]('{0}.{1}.{2}' -f $ffNeed.Major, $ffNeed.Minor, [Math]::Max(0, $ffNeed.Build))
        if ($ffGot -lt $need3) { Warn "下載的 FFmpeg 是 $ffVer，比 TensorFold 要求的 $ffNeed 舊，可能編不過或讀錯影片" }
        elseif ($ffGot.Major -ne $ffNeed.Major) { Warn "下載的 FFmpeg 是 $ffVer，主版本比 TensorFold 要求的 $ffNeed 新，API 可能有變，編不過的話要做修正" }
    } else { Warn "看不出下載的 FFmpeg 版本（$ffVer）" }
    $log = Join-Path $LogDir "tfvideo-$stamp.log"
    Push-Location $TfRoot
    $c = Invoke-Logged $zig @('build', 'video', "-Dffmpeg=$ff") $log
    Pop-Location
    if ($c -ne 0 -or -not (Test-Path $out)) { Warn "tfvideo.dll 編譯失敗（紀錄：$log）。伺服器照常能用，只是不能送影片"; return }
    $arch = Get-PeArch $out
    if ($arch -ne 'ARM64') { Warn "tfvideo.dll 編成了 $arch，不是 ARM64"; return }
    # tfvideo.dll 用到的 FFmpeg DLL（含它們再用到的）放到伺服器執行檔旁邊：Windows 只會在執行檔的資料夾找相依的 DLL
    $ffBin = Join-Path $ff 'bin'
    $copied = @{}
    $queue = New-Object System.Collections.Generic.Queue[string]
    $queue.Enqueue($out)
    while ($queue.Count -gt 0) {
        $f = $queue.Dequeue()
        foreach ($d in @(& dumpbin /nologo /dependents $f 2>$null | Where-Object { $_ -match '^\s+\S+\.dll\s*$' } | ForEach-Object { $_.Trim() })) {
            $src = Join-Path $ffBin $d
            if ((Test-Path $src) -and -not $copied.ContainsKey($d)) {
                try { Copy-Item $src (Join-Path $binDir $d) -Force -ErrorAction Stop }
                catch { Warn "沒辦法覆蓋 $d（伺服器還開著？先關掉伺服器視窗再重跑）：$($_.Exception.Message)" }
                $copied[$d] = $true
                $queue.Enqueue($src)
            }
        }
    }
    if ($copied.Count -eq 0) {
        # dumpbin 讀不到相依清單：直接複製 FFmpeg 全部的 DLL
        Get-ChildItem $ffBin -Filter '*.dll' | ForEach-Object { Copy-Item $_.FullName (Join-Path $binDir $_.Name) -Force; $copied[$_.Name] = $true }
    }
    [IO.File]::WriteAllText("$out.version", $ffVer, (New-Object Text.UTF8Encoding($false)))
    Ok "$out（ARM64）"
    Ok "FFmpeg DLL 已放到 $binDir：$(@($copied.Keys | Sort-Object) -join '、')"
}
Build-TfVideo

# Qwen4 的 tokenizer：官方發布壓縮檔才有的 share\tensorfold\tokenizers\qwen4-ultra，自己編譯要另外補
# （Qwen4 模型只附 tiktoken.model；沒有這個資料夾，伺服器載入 Qwen4 會拒絕啟動）
Step 'Qwen4 tokenizer（zig-out\native\share\tensorfold\tokenizers\qwen4-ultra）'
$modelsFile = Join-Path $PSScriptRoot 'models.ps1'
if (-not (Test-Path $modelsFile)) { Warn "找不到 $modelsFile，沒有補 Qwen4 tokenizer：Qwen4 模型會起不來" } else {
    . $modelsFile
    $problem = Install-Qwen4BundledTokenizer (Join-Path $TfRoot 'zig-out\native')
    if ($problem) { Warn "補 Qwen4 tokenizer 失敗：$problem（其他模型照常能用；Qwen4 啟動時 4-run 會再補到模型資料夾）" }
    else { Ok 'tokenizer.json、chat_template.jinja（Qwen 官方 Qwen/Qwen4-35B-A3B 的 tokenizer-compat，SHA-256 跟 TensorFold 釘死的一樣）' }
}

# 讓伺服器自己確認認不認得這些 DLL（版本不對會寫 usable=false）
$env:TENSORFOLD_LIBTURBOJPEG = Join-Path $LibDir 'turbojpeg.dll'
$env:TENSORFOLD_LIBWEBP = Join-Path $LibDir 'libwebpdecoder.dll'
try {
    $caps = (& $server capabilities --json 2>$null | Out-String) | ConvertFrom-Json
    foreach ($lib in @($caps.optional_libraries | Where-Object { $_.name -in @('libjpeg-turbo', 'libwebp', 'TensorFold video') })) {
        if ($lib.found -and $lib.usable -ne $false) { Ok "伺服器認得 $($lib.name)（$($lib.feature)）" }
        elseif ($lib.found) { Warn "伺服器找到 $($lib.name) 但不能用：$($lib.problem)" }
        else { Warn "伺服器找不到 $($lib.name)：$($lib.feature -replace '\s*\(--vision\)', '') 不能用" }
    }
} catch { Warn "沒辦法用 capabilities --json 確認解碼程式庫：$($_.Exception.Message)" }

# 10. GPU 測試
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
