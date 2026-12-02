<#
  TensorFold on NVIDIA RTX Spark (Windows on Arm) - 步驟 4/4：啟動 TensorFold

  模型：TensorFold/Qwen3.8-Flash-Next-MLX-4bit-MTP（步驟 3 下載的版本）
  伺服器會在「另一個視窗」執行，關掉那個視窗或按 Ctrl+C 就會停止。
  這個 script 會等伺服器載入完成；預設不送測試問題（會佔 KV cache），要測試加 -Test。

  預設讓同一個區域網路的其他機器也能連（--host 0.0.0.0）：
    - 第一次會產生 API key（存在 TensorFold\lan\api-key.txt，只有你的帳號能讀），
      其他機器要帶這個 key 才能用
    - 第一次會加一條 Windows 防火牆規則（只開這個埠號、只限同一個子網路、只在私人/網域網路），
      會跳一次系統管理員確認
    - 目前網路是「公用」的話，Windows 會擋掉外面連進來的連線，畫面會提示怎麼改

  參數（都可以不給，用預設值）：
    -Context 131072    每個 stream 的 token 上限（最多 262144）
    -Parallel 2        同時處理幾個請求，每多一個都要多佔記憶體
                       131072 x 2 約 8 GiB；要 4 個的話改用 -Context 65536 -Parallel 4（約 10 GiB）
    -NoThinking        關掉思考，直接回答（比較快）
    -NoVision          關掉讀圖（預設會開 --vision，client 可以在訊息裡送圖片）
    -Port 8080         API 埠號
    -Test              載入完成後送一個中文問題測試（預設不送）
    -LocalOnly         只給這台電腦自己用（127.0.0.1，不用 key，不動防火牆）
    -NewKey            重新產生隨機的 API key（舊的 key 會失效）
    -ApiKey 你的key    指定 API key（至少 16 個字元，只能用英文字母、數字和 . _ ~ -），
                       會存起來，之後不用再給；舊的 key 會失效
  例：.\4-run.ps1 -Context 65536 -NoThinking
      .\4-run.ps1 -NoVision
      .\4-run.ps1 -ApiKey my-tensorfold-key-2026
#>
param(
    [int]$Context = 131072,
    [int]$Parallel = 2,
    [switch]$NoThinking,
    [switch]$NoVision,
    [int]$Port = 8080,
    [switch]$Test,
    [switch]$LocalOnly,
    [switch]$NewKey,
    [string]$ApiKey
)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

# ---------------- 設定 ----------------
$TfRoot     = Join-Path $env:USERPROFILE 'source\repos\TensorFold'
$ModelRepo  = 'TensorFold/Qwen3.8-Flash-Next-MLX-4bit-MTP'
$ModelRev   = '2b170fa6309d5d1ee380b35636075fac7945f286'
$ServeName  = 'flash-next'
$LoadTimeoutMin = 15
$LanDir     = Join-Path $TfRoot 'lan'
$KeyFile    = Join-Path $LanDir 'api-key.txt'
$FwRuleName = "TensorFold (TCP $Port)"
# --------------------------------------

function Step([string]$m) { Write-Host ''; Write-Host "==> $m" -ForegroundColor Cyan }
function Ok([string]$m)   { Write-Host "  [OK] $m" -ForegroundColor Green }
function Warn([string]$m) { Write-Host "  [!!] $m" -ForegroundColor Yellow }
function Fail([string]$m) { Write-Host "  [X]  $m" -ForegroundColor Red; exit 1 }
function Get-HubCache {
    if ($env:HF_HUB_CACHE) { return $env:HF_HUB_CACHE }
    if ($env:HF_HOME) { return (Join-Path $env:HF_HOME 'hub') }
    $home_ = if ($env:HOME) { $env:HOME } else { $env:USERPROFILE }
    return (Join-Path $home_ '.cache\huggingface\hub')
}
# 這台電腦在區域網路上的 IPv4（排除 loopback、自動私人位址 169.254、Hyper-V/WSL 虛擬網卡）
function Get-LanAddresses {
    @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.IPAddress -notmatch '^(127\.|169\.254\.)' -and $_.InterfaceAlias -notmatch 'vEthernet|Loopback|WSL' -and $_.AddressState -eq 'Preferred'
    })
}

Step '啟動前檢查'
$server = Join-Path $TfRoot 'zig-out\native\bin\tensorfold-native.exe'
if (-not (Test-Path $server)) { Fail "找不到 $server，請先跑步驟 2" }
$snapshot = Join-Path (Get-HubCache) ('models--' + $ModelRepo.Replace('/', '--') + "\snapshots\$ModelRev")
if (-not (Test-Path (Join-Path $snapshot 'config.json'))) { Fail "找不到模型 $snapshot，請先跑步驟 3" }
Ok "模型：$snapshot"
if (Test-Path (Join-Path $TfRoot 'zig-out\native\lib\tfgrammar.dll')) { Ok 'tfgrammar.dll（tool calling 可用）' } else { Warn '沒有 tfgrammar.dll：tool calling 和結構化輸出會回 HTTP 400' }
try {
    $online = (Get-CimInstance -Namespace root\wmi -ClassName BatteryStatus -ErrorAction Stop | Select-Object -First 1).PowerOnline
    if ($online -eq $false) { Warn '目前用電池：GPU 會降頻，速度會明顯變慢，建議插電並切到效能模式' } else { Ok '已接上電源' }
} catch { }
if (Get-Process -Name 'tensorfold-native' -ErrorAction SilentlyContinue) { Fail '已經有 TensorFold 伺服器在執行，先關掉它的視窗（兩個模型同時載入記憶體會不夠）' }
if (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) { Fail "埠號 $Port 被別的程式占用，改用 -Port 指定其他埠號" }

$argList = @('serve', $ModelRepo, '--name', $ServeName, '--parallel', $Parallel, '--context', $Context,
             '--temperature', '0', '--port', $Port)
if ($NoThinking) { $argList += '--no-thinking' }
# 圖片解碼程式庫（步驟 2 編在 zig-out\native\lib）：用環境變數指給伺服器
# libwebpdecoder.dll 一定要這樣指定（TensorFold 在 Windows 上不會自己找這個檔名）；已經自己設定的就不動
$srvLib = Join-Path $TfRoot 'zig-out\native\lib'
foreach ($pair in @(@('TENSORFOLD_LIBTURBOJPEG', 'turbojpeg.dll'), @('TENSORFOLD_LIBWEBP', 'libwebpdecoder.dll'))) {
    $p = Join-Path $srvLib $pair[1]
    if (-not [Environment]::GetEnvironmentVariable($pair[0], 'Process') -and (Test-Path $p)) { [Environment]::SetEnvironmentVariable($pair[0], $p, 'Process') }
}
# 讀圖預設開啟；這一版不支援或 -Parallel 小於 2 時，提醒後改成只收文字，伺服器照常啟動
# 用 capabilities --json 判斷（serve --help 不一定會列出 --vision）
$Vision = -not $NoVision
if ($Vision) {
    $caps = $null
    try { $caps = (& $server capabilities --json 2>$null | Out-String) | ConvertFrom-Json } catch { }
    $flagNames = @()
    if ($caps -and $caps.serve -and $caps.serve.flags) { $flagNames = @($caps.serve.flags.PSObject.Properties.Name) }
    if (-not $caps) { Warn '讀不到 capabilities --json，沒辦法確認能不能讀圖：這次只收文字'; $Vision = $false }
    elseif ($flagNames -notcontains '--vision') { Warn '這一版的 tensorfold-native 沒有 --vision 參數：這次只收文字'; $Vision = $false }
    elseif ($Parallel -lt 2) { Warn 'Flash Next 在 CUDA 上讀圖要 -Parallel 2 以上：這次只收文字'; $Vision = $false }
    else {
        $argList += '--vision'
        # 圖片解碼程式庫：缺少或版本不對時，該格式的圖片會被拒絕
        foreach ($lib in @($caps.optional_libraries | Where-Object { $_.feature -match '--vision' -and $_.feature -notmatch 'PDF' })) {
            $what = $lib.feature -replace '\s*\(--vision\)', ''
            if (-not $lib.found) {
                $hint = if ($lib.name -in @('libjpeg-turbo', 'libwebp', 'TensorFold video')) { '，重跑 2-build.cmd 會編出來' } else { '' }
                Warn "缺少 $($lib.soname)（$($lib.name)）：$what 不能用$hint"
            } elseif ($lib.usable -eq $false) { Warn "$($lib.name) 不能用：$($lib.problem)" }
            else { Ok "$what 可以用（$($lib.name)）" }
        }
    }
}
$argListText = @($argList | Where-Object { $_ -ne '--vision' })
$headers = @{}
$lanIps = @()

if ($LocalOnly) {
    Ok '只給這台電腦用（127.0.0.1）'
} else {
    Step '區域網路設定'
    # 先確認這一版的伺服器有這些參數，沒有的話不要亂加（加了不認得的參數伺服器會起不來）
    $help = (& $server serve $ModelRepo --help 2>&1 | Out-String)
    foreach ($f in @('--host', '--api-key-file')) {
        if ($help -notmatch [regex]::Escape($f)) { Fail "這一版的 tensorfold-native serve 沒有 $f 參數，沒辦法開放給其他機器。先用 -LocalOnly 執行" }
    }
    $hasAllowedHost = $help -match '--allowed-host'

    # API key：只有目前使用者能讀（伺服器會拒絕其他人也讀得到的 key 檔）
    if ($ApiKey) {
        if ($NewKey) { Fail '-ApiKey 和 -NewKey 只能擇一' }
        if ($ApiKey.Length -lt 16 -or $ApiKey -notmatch '^[A-Za-z0-9._~-]+$') {
            Fail 'API key 至少要 16 個字元，而且只能用英文字母、數字和 . _ ~ -'
        }
        New-Item -ItemType Directory -Force -Path $LanDir | Out-Null
        [IO.File]::WriteAllText($KeyFile, "lan: $ApiKey`r`n", (New-Object Text.UTF8Encoding($false)))
        Ok "已改用你指定的 API key：$KeyFile"
    } elseif ($NewKey -or -not (Test-Path $KeyFile)) {
        New-Item -ItemType Directory -Force -Path $LanDir | Out-Null
        $bytes = New-Object byte[] 24
        [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
        $key = -join ($bytes | ForEach-Object { $_.ToString('x2') })
        [IO.File]::WriteAllText($KeyFile, "lan: $key`r`n", (New-Object Text.UTF8Encoding($false)))
        Ok "已產生新的 API key：$KeyFile"
    }
    & icacls.exe $KeyFile /inheritance:r /grant:r "$($env:USERDOMAIN)\$($env:USERNAME):F" | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail "沒辦法把 $KeyFile 設成只有你能讀" }
    $key = ((Get-Content $KeyFile | Where-Object { $_ -and $_ -notmatch '^\s*#' } | Select-Object -First 1) -replace '^[^:]+:\s*', '').Trim()
    if (-not $key) { Fail "$KeyFile 裡沒有 key，加 -NewKey 重新產生" }
    $headers = @{ Authorization = "Bearer $key" }
    Ok 'API key 檔案權限：只有你的帳號'

    $lanIps = @(Get-LanAddresses)
    if ($lanIps.Count -eq 0) { Warn '找不到區域網路的 IP（沒連網路？），伺服器還是會開，但其他機器連不到' }
    $argList += @('--host', '0.0.0.0', '--api-key-file', "`"$KeyFile`"")
    # 伺服器會檢查 Host 標頭：用 IP 或電腦名稱連進來的都要列進去
    if ($hasAllowedHost) {
        $allowed = @($lanIps | ForEach-Object IPAddress) + @($env:COMPUTERNAME.ToLower(), "$($env:COMPUTERNAME.ToLower()).local")
        foreach ($h in $allowed) { $argList += @('--allowed-host', $h) }
    }
    Ok ("監聽 0.0.0.0:{0}，這台電腦的 IP：{1}" -f $Port, (($lanIps | ForEach-Object IPAddress) -join '、'))

    # 防火牆：只開這個埠號、只限這支程式、只限同一個子網路、只在私人/網域網路
    if (Get-NetFirewallRule -DisplayName $FwRuleName -ErrorAction SilentlyContinue) {
        Ok "防火牆規則已存在（$FwRuleName）"
    } else {
        Warn '要新增防火牆規則，會跳出系統管理員確認視窗，請按「是」'
        $cmd = "New-NetFirewallRule -DisplayName '$FwRuleName' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port " +
               "-Program '$server' -Profile Private,Domain -RemoteAddress LocalSubnet | Out-Null"
        try { Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList @('-NoProfile', '-Command', $cmd) } catch { }
        if (Get-NetFirewallRule -DisplayName $FwRuleName -ErrorAction SilentlyContinue) { Ok "已新增防火牆規則（$FwRuleName）" }
        else { Warn '防火牆規則沒有加成功（UAC 被拒絕？）：其他機器會連不進來，下次執行會再問' }
    }
    # 公用網路：Windows 會擋掉外面連進來的連線
    foreach ($ip in $lanIps) {
        $prof = Get-NetConnectionProfile -InterfaceIndex $ip.InterfaceIndex -ErrorAction SilentlyContinue
        if ($prof -and $prof.NetworkCategory -eq 'Public') {
            Warn "$($ip.InterfaceAlias)（$($prof.Name)）是「公用網路」，其他機器連不進來。要開放的話：設定 > 網路和網際網路 > 這個網路的內容 > 改成「私人網路」"
        }
    }
}
Ok "設定：context=$Context、parallel=$Parallel、thinking=$(if ($NoThinking) { '關' } else { '開' })、讀圖=$(if ($Vision) { '開' } else { '關' })、port=$Port"

function Start-Server($list) {
    $cmdLine = "`"$server`" " + ($list -join ' ')
    Start-Process -FilePath 'cmd.exe' -WorkingDirectory $TfRoot -ArgumentList "/k title TensorFold $ServeName (port $Port) & $cmdLine" | Out-Null
}
Step '在新視窗啟動伺服器'
Start-Server $argList
Ok '已開啟伺服器視窗（停止：在那個視窗按 Ctrl+C 或直接關掉）'

Step "等待模型載入（最多 $LoadTimeoutMin 分鐘）"
$base = "http://127.0.0.1:$Port"
$deadline = (Get-Date).AddMinutes($LoadTimeoutMin)
$started = Get-Date
$ready = $false
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 5
    try {
        $r = Invoke-WebRequest -Uri "$base/health" -UseBasicParsing -TimeoutSec 3
        if ($r.StatusCode -eq 200) { $ready = $true; break }
    } catch { }
    $elapsed = [int]((Get-Date) - $started).TotalSeconds
    if ($elapsed -gt 30 -and -not (Get-Process -Name 'tensorfold-native' -ErrorAction SilentlyContinue)) {
        if ($Vision) {
            # 加 --vision 起不來：改成只收文字重開，原本的視窗留著讓你看錯誤訊息
            Warn '加 --vision 時伺服器起不來（錯誤訊息留在第一個伺服器視窗）：改成只收文字重新啟動'
            $Vision = $false
            Start-Server $argListText
            $started = Get-Date
            $deadline = (Get-Date).AddMinutes($LoadTimeoutMin)
            continue
        }
        Fail '伺服器已經結束了，請看伺服器視窗裡的錯誤訊息（如果是 API key 檔案權限的問題，改用 -LocalOnly 先確認伺服器本身沒問題）'
    }
    Write-Host ("  載入中… {0} 秒" -f $elapsed)
}
if (-not $ready) { Fail "等了 $LoadTimeoutMin 分鐘還沒好，請看伺服器視窗" }
Ok ('載入完成，花了 {0} 秒' -f [int]((Get-Date) - $started).TotalSeconds)
if ($Vision) {
    try {
        $mr = Invoke-WebRequest -Uri "$base/v1/models" -Headers $headers -UseBasicParsing -TimeoutSec 5
        $mj = [Text.Encoding]::UTF8.GetString($mr.RawContentStream.ToArray()) | ConvertFrom-Json
        $cap = $mj.data[0].capabilities
        if ($cap -and $cap.vision -eq $true) { Ok '讀圖已開啟（/v1/models 回報 vision=true）' }
        elseif ($cap) { Warn '有加 --vision，但伺服器回報 vision=false：送圖片會回 HTTP 400，請看伺服器視窗的訊息' }
    } catch { Warn "沒辦法確認讀圖狀態：$($_.Exception.Message)" }
}

if (-not $LocalOnly) {
    Step '確認區域網路連得到'
    # 用這台電腦的區域網路 IP 連自己：會經過 Host 檢查和 API key（防火牆不會擋自己連自己，所以這裡只驗證伺服器設定）
    foreach ($ip in $lanIps) {
        $u = "http://$($ip.IPAddress):$Port"
        try {
            $r = Invoke-WebRequest -Uri "$u/v1/models" -Headers $headers -UseBasicParsing -TimeoutSec 5
            Ok "$u/v1 可以用（HTTP $($r.StatusCode)）"
        } catch {
            $code = $null; try { $code = [int]$_.Exception.Response.StatusCode } catch { }
            if ($code) { Warn "$u/v1 回 HTTP $code：伺服器拒絕用 IP 連進來（Host 檢查），請看伺服器視窗的訊息" }
            else { Warn "$u/v1 連不到：$($_.Exception.Message)" }
        }
    }
    try {
        $r = Invoke-WebRequest -Uri "$base/v1/models" -UseBasicParsing -TimeoutSec 5
        Warn "沒帶 key 也能用 /v1/models（HTTP $($r.StatusCode)）：API key 沒有生效，請看伺服器視窗"
    } catch { Ok '沒帶 key 會被拒絕（API key 有生效）' }
}

if ($Test) {
    Step '送一個測試問題'
    $body = @{ model = $ServeName; messages = @(@{ role = 'user'; content = '用一句話介紹你自己' }); max_tokens = 2000 } | ConvertTo-Json -Depth 5
    try {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $resp = Invoke-WebRequest -Uri "$base/v1/chat/completions" -Method Post -UseBasicParsing -TimeoutSec 600 -Headers $headers `
            -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body))
        $sw.Stop()
        $json = [Text.Encoding]::UTF8.GetString($resp.RawContentStream.ToArray()) | ConvertFrom-Json
        $choice = $json.choices[0]
        $answer = $choice.message.content
        $reason = $choice.message.reasoning_content
        if (-not $reason) { $reason = $choice.message.reasoning }
        if ($answer) { Write-Host ''; Write-Host "  回答：$answer" -ForegroundColor White }
        elseif ($reason) { Warn "只有思考內容、沒有正式回答（finish_reason=$($choice.finish_reason)）。思考開頭：$($reason.Substring(0, [Math]::Min(200, $reason.Length)))" }
        else { Warn '回應是空的，完整內容：'; Write-Host ($json | ConvertTo-Json -Depth 6) }
        if ($json.usage -and $json.usage.completion_tokens) {
            Ok ('{0} 個 token，{1:N1} 秒（含思考；只是粗略參考）' -f $json.usage.completion_tokens, $sw.Elapsed.TotalSeconds)
        }
    } catch { Warn "測試請求失敗：$($_.Exception.Message)" }
}

Write-Host ''
Write-Host '================ 伺服器已啟動 ================' -ForegroundColor Green
Write-Host "  這台電腦 : $base/v1"
if (-not $LocalOnly) {
    foreach ($ip in $lanIps) { Write-Host "  其他機器 : http://$($ip.IPAddress):$Port/v1" }
    Write-Host "  API key  : $key"
    Write-Host "             （存在 $KeyFile；要換 key 就加 -ApiKey 你的key 或 -NewKey 重跑）"
} else {
    Write-Host '  API key  : 沒有設定（client 需要的話隨便填一個字串）'
}
Write-Host "  Model    : $ServeName"
Write-Host '  停止     : 在伺服器視窗按 Ctrl+C，或直接關掉那個視窗'
exit 0
