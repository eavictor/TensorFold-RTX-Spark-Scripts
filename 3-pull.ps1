<#
  TensorFold on NVIDIA RTX Spark (Windows on Arm) - 步驟 3/4：下載模型

  模型：TensorFold/Qwen3.8-Flash-Next-MLX-4bit-MTP（TensorFold 官方轉的 4-bit + MTP，CUDA 主要驗證路線）
  版本：固定在 2b170fa6…（2026-10-01 起沒有再變動）
  大小：約 113.2 GB（105.5 GiB）
  位置：Hugging Face 預設快取
        %HF_HUB_CACHE%，或 %HF_HOME%\hub，或 %USERPROFILE%\.cache\huggingface\hub

  中斷後重跑會接著下載，已經下載完的檔案會重新核對。
#>
$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

# ---------------- 設定 ----------------
$TfRoot     = Join-Path $env:USERPROFILE 'source\repos\TensorFold'
$ModelRepo  = 'TensorFold/Qwen3.8-Flash-Next-MLX-4bit-MTP'
$ModelRev   = '2b170fa6309d5d1ee380b35636075fac7945f286'
$ModelBytes = 113233048033
$MarginGB   = 5
# --------------------------------------

function Step([string]$m) { Write-Host ''; Write-Host "==> $m" -ForegroundColor Cyan }
function Ok([string]$m)   { Write-Host "  [OK] $m" -ForegroundColor Green }
function Fail([string]$m) { Write-Host "  [X]  $m" -ForegroundColor Red; Write-Host ''; Write-Host '下載沒有完成。' -ForegroundColor Red; exit 1 }
function Get-HubCache {
    if ($env:HF_HUB_CACHE) { return $env:HF_HUB_CACHE }
    if ($env:HF_HOME) { return (Join-Path $env:HF_HOME 'hub') }
    $home_ = if ($env:HOME) { $env:HOME } else { $env:USERPROFILE }
    return (Join-Path $home_ '.cache\huggingface\hub')
}

$server = Join-Path $TfRoot 'zig-out\native\bin\tensorfold-native.exe'
if (-not (Test-Path $server)) { Fail "找不到 $server，請先跑步驟 2" }

Step '檢查硬碟空間'
$cache = Get-HubCache
New-Item -ItemType Directory -Force -Path $cache | Out-Null
$repoDir = Join-Path $cache ('models--' + $ModelRepo.Replace('/', '--'))
$snapshot = Join-Path $repoDir "snapshots\$ModelRev"
$have = 0
$blobs = Join-Path $repoDir 'blobs'
if (Test-Path $blobs) { $have = (Get-ChildItem $blobs -File -Recurse -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum; if (-not $have) { $have = 0 } }
$need = [Math]::Max(0, $ModelBytes - $have) + $MarginGB * 1GB
$drive = New-Object IO.DriveInfo([IO.Path]::GetPathRoot($cache))
$free = $drive.AvailableFreeSpace
'  快取位置：{0}' -f $cache | Write-Host
'  已下載：{0:N1} GB　還需要：{1:N1} GB（含 {2} GB 餘裕）　可用：{3:N1} GB' -f ($have / 1e9), ($need / 1e9), $MarginGB, ($free / 1e9) | Write-Host
if ($free -lt $need) { Fail ('{0} 槽空間不夠，請先清出 {1:N1} GB 以上' -f $drive.Name, (($need - $free) / 1e9)) }
Ok '空間足夠'

Step "下載 $ModelRepo@$($ModelRev.Substring(0, 8))（約 113 GB，可以讓它在背景跑）"
$logDir = Join-Path $TfRoot 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir ('pull-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
$sw = New-Object IO.StreamWriter($log, $true, (New-Object Text.UTF8Encoding($false)))
try { & $server pull "$ModelRepo@$ModelRev" 2>&1 | ForEach-Object { $s = "$_"; $sw.WriteLine($s); Write-Host $s } } finally { $sw.Close() }
$code = $LASTEXITCODE
if ($code -ne 0) { Fail "pull 失敗（結束代碼 $code），紀錄：$log。網路中斷的話直接重跑這個 script 會接著下載" }

Step '確認檔案'
foreach ($f in @('config.json', 'model.safetensors.index.json')) {
    if (-not (Test-Path (Join-Path $snapshot $f))) { Fail "下載回報成功，但 $snapshot 裡找不到 $f" }
}
Ok $snapshot
Write-Host ''
Write-Host '下載完成，可以執行步驟 4（啟動 TensorFold）。' -ForegroundColor Green
exit 0
