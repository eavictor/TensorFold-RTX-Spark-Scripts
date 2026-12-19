<#
  TensorFold on NVIDIA RTX Spark (Windows on Arm) - 步驟 3/4：下載模型

  雙擊 3-pull.cmd 會列出可以選的模型：輸入編號只下載那一個，直接按 Enter 就全部下載。
  也可以直接指定：.\3-pull.ps1 2　或　.\3-pull.ps1 all　或　.\3-pull.ps1 TensorFold/Qwen4-35B-A3B-TFQ-4.60

  每次都抓 Hugging Face 上最新的版本（main），不固定版本。
  位置：這個資料夾的 models\（Hugging Face 快取格式）

  中斷後重跑會接著下載，已經下載完的檔案會重新核對。
#>
param([string]$Model)
$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

# ---------------- 設定 ----------------
. (Join-Path $PSScriptRoot 'paths.ps1')   # $TfRoot、$ModelsDir、$CacheHome
# 可以選的模型在 models.ps1（跟 4-run 共用）
# --------------------------------------

function Step([string]$m) { Write-Host ''; Write-Host "==> $m" -ForegroundColor Cyan }
function Ok([string]$m)   { Write-Host "  [OK] $m" -ForegroundColor Green }
function Bad([string]$m)  { Write-Host "  [X]  $m" -ForegroundColor Red }
function Fail([string]$m) { Bad $m; Write-Host ''; Write-Host '下載沒有完成。' -ForegroundColor Red; exit 1 }
function Get-HubCache { return $ModelsDir }

$modelsFile = Join-Path $PSScriptRoot 'models.ps1'
if (-not (Test-Path $modelsFile)) { Fail "找不到 $modelsFile（模型清單），要跟這個 script 放在同一個資料夾" }
. $modelsFile

$server = Join-Path $TfRoot 'zig-out\native\bin\tensorfold-native.exe'
if (-not (Test-Path $server)) { Fail "找不到 $server，請先跑步驟 2" }

# 模型放在這個資料夾的 models\、伺服器的快取（SSD spill 等）放在 cache\：只對這個視窗和它開的伺服器有效
# HOME 改掉之後，Hugging Face 的登入 token 檔（%USERPROFILE%\.cache\huggingface\token）會找不到，所以先讀進 HF_TOKEN
if (-not $env:HF_TOKEN) {
    $tokFile = Join-Path $env:USERPROFILE '.cache\huggingface\token'
    if ($env:HF_HOME -and (Test-Path (Join-Path $env:HF_HOME 'token'))) { $tokFile = Join-Path $env:HF_HOME 'token' }
    if (Test-Path $tokFile) { $env:HF_TOKEN = (Get-Content $tokFile -Raw).Trim() }
}
$env:HF_HUB_CACHE = $ModelsDir
$env:HOME = $CacheHome
New-Item -ItemType Directory -Force -Path $ModelsDir, $CacheHome | Out-Null

# 選模型：參數可以是編號、repo 名稱或 all；沒給就列出來讓你選，直接按 Enter 是全部
if (-not $Model) {
    Step '選擇要下載的模型'
    for ($i = 0; $i -lt $Models.Count; $i++) { Write-Host ('  {0}. {1}' -f ($i + 1), $Models[$i].Desc); Write-Host ('     {0}' -f $Models[$i].Repo) -ForegroundColor DarkGray }
    $Model = (Read-Host '輸入編號只下載那一個（直接按 Enter 就全部下載）').Trim()
    if (-not $Model) { $Model = 'all' }
}
if ($Model -eq 'all') {
    $targets = @($Models)
} else {
    $entry = Resolve-ModelArg $Model
    if (-not $entry) { Fail "看不懂 '$Model'：請給編號（1 到 $($Models.Count)）、all，或 Hugging Face repo 名稱（擁有者/名稱）" }
    $targets = @($entry)
}
foreach ($t in $targets) { Ok $t.Repo }

$cache = Get-HubCache
New-Item -ItemType Directory -Force -Path $cache | Out-Null
$logDir = Join-Path $TfRoot 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

# 一個一個下載；某個失敗就記下來，繼續下一個
$failed = @()
foreach ($t in $targets) {
    $ModelRepo = $t.Repo
    Step "下載 $ModelRepo（最新版，可以讓它在背景跑）"
    $repoDir = Join-Path $cache ('models--' + $ModelRepo.Replace('/', '--'))
    $have = 0
    $blobs = Join-Path $repoDir 'blobs'
    if (Test-Path $blobs) { $have = (Get-ChildItem $blobs -File -Recurse -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum; if (-not $have) { $have = 0 } }
    $drive = New-Object IO.DriveInfo([IO.Path]::GetPathRoot($cache))
    '  快取位置：{0}' -f $cache | Write-Host
    '  這個模型已下載：{0:N1} GB　{1} 槽可用：{2:N1} GB' -f ($have / 1e9), $drive.Name, ($drive.AvailableFreeSpace / 1e9) | Write-Host
    Write-Host '  模型大小請看 Hugging Face 頁面；空間不夠時 pull 會失敗，清出空間後重跑會接著下載。' -ForegroundColor DarkGray

    $log = Join-Path $logDir ('pull-{0}-{1}.log' -f $t.Name, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $sw = New-Object IO.StreamWriter($log, $true, (New-Object Text.UTF8Encoding($false)))
    try { & $server pull $ModelRepo 2>&1 | ForEach-Object { $s = "$_"; $sw.WriteLine($s); Write-Host $s } } finally { $sw.Close() }
    $code = $LASTEXITCODE
    if ($code -ne 0) { Bad "pull 失敗（結束代碼 $code），紀錄：$log"; $failed += $ModelRepo; continue }

    $ref = Join-Path $repoDir 'refs\main'
    if (-not (Test-Path $ref)) { Bad "下載回報成功，但找不到 $ref"; $failed += $ModelRepo; continue }
    $rev = (Get-Content $ref -Raw).Trim()
    $snapshot = Join-Path (Join-Path $repoDir 'snapshots') $rev
    if (-not (Test-Path (Join-Path $snapshot 'config.json'))) { Bad "下載回報成功，但 $snapshot 裡找不到 config.json"; $failed += $ModelRepo; continue }
    Ok "$snapshot（版本 $($rev.Substring(0, [Math]::Min(8, $rev.Length)))）"
    if ($t.Tokenizer) {
        $problem = Install-TokenizerFiles $t $snapshot
        if ($problem) { Bad "補 tokenizer 失敗：$problem"; $failed += $ModelRepo; continue }
        Ok 'tokenizer.json、chat_template.jinja（Qwen4 repo 沒附，從 Qwen 官方 tokenizer-compat 補上，SHA-256 已核對）'
    }
}

Write-Host ''
if ($failed.Count -gt 0) {
    Write-Host ('沒有下載完成：{0}' -f ($failed -join '、')) -ForegroundColor Red
    Write-Host '網路中斷或空間不夠的話，處理好之後直接重跑這個 script 會接著下載。' -ForegroundColor Red
    exit 1
}
Write-Host '下載完成，可以執行步驟 4（啟動 TensorFold）。' -ForegroundColor Green
exit 0
