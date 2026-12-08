<#
  TensorFold on NVIDIA RTX Spark (Windows on Arm) - 步驟 4/4：啟動 TensorFold

  模型：步驟 3 下載的模型（清單在 models.ps1），啟動時會列出來選：
        第一次一直等你輸入編號；選過之後編號存在 TensorFold\lan\4-run-model.txt，
        之後 30 秒內沒輸入（或直接按 Enter）就用上次的。也可以用 -Model 指定
  伺服器會在「另一個視窗」執行，關掉那個視窗或按 Ctrl+C 就會停止。
  這個 script 會等伺服器載入完成；預設不送測試問題（會佔 KV cache），要測試加 -Test。

  預設讓同一個區域網路的其他機器也能連（--host 0.0.0.0）：
    - 第一次會產生 API key（存在 TensorFold\lan\api-key.txt，只有你的帳號能讀），
      其他機器要帶這個 key 才能用
    - 第一次會加一條 Windows 防火牆規則（只開這個埠號、只限同一個子網路、只在私人/網域網路），
      會跳一次系統管理員確認
    - 目前網路是「公用」的話，Windows 會擋掉外面連進來的連線，畫面會提示怎麼改

  參數（都可以不給，用預設值）：
    -Model 2           要跑哪個模型：models.ps1 清單的編號，或 Hugging Face repo 名稱
    -Context 131072   每個 stream 的 token 上限；沒給就用 models.ps1 裡這個模型的預設值
                       （Flash Next 預設 131072、最多 262144；Qwen4 預設 1048576 = 1M、最多 1M）
    -Parallel 2        同時處理幾個請求，每多一個都要多佔記憶體；沒給就用模型的預設值（Flash Next 2、Qwen4 1）
                       Flash Next：131072 x 2 約 8 GiB；要 4 個的話改用 -Context 65536 -Parallel 4（約 10 GiB）
                       Qwen4：1M 約 20 GiB／個；要 2 個可以用 -Context 524288 -Parallel 2
    -NoThinking        關掉思考，直接回答（比較快）
    -NoVision          關掉讀圖（預設會開 --vision，client 可以在訊息裡送圖片）
    -Port 8080         API 埠號
    -Test              載入完成後送一個中文問題測試（預設不送）
    -LocalOnly         只給這台電腦自己用（127.0.0.1，不用 key，不動防火牆）
    -NewKey            重新產生隨機的 API key（舊的 key 會失效）
    -ApiKey 你的key    指定 API key（至少 16 個字元，只能用英文字母、數字和 . _ ~ -），
                       會存起來，之後不用再給；舊的 key 會失效
  例：.\4-run.ps1 -Model 2
      .\4-run.ps1 -Context 65536 -NoThinking
      .\4-run.ps1 -NoVision
      .\4-run.ps1 -ApiKey my-tensorfold-key-2026
#>
param(
    [string]$Model,
    [int]$Context = 0,     # 0 = 用 models.ps1 裡這個模型的預設值
    [int]$Parallel = 0,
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
# 模型清單在 models.ps1（跟 3-pull 共用）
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

$modelsFile = Join-Path $PSScriptRoot 'models.ps1'
if (-not (Test-Path $modelsFile)) { Fail "找不到 $modelsFile（模型清單），要跟這個 script 放在同一個資料夾" }
. $modelsFile
# 步驟 3 抓的最新版（refs\main 指到的 snapshot）；沒下載回傳 $null
function Get-ModelSnapshot([string]$Repo) {
    $dir = Join-Path (Get-HubCache) ('models--' + $Repo.Replace('/', '--'))
    $ref = Join-Path $dir 'refs\main'
    if (-not (Test-Path $ref)) { return $null }
    $snap = Join-Path (Join-Path $dir 'snapshots') (Get-Content $ref -Raw).Trim()
    if (Test-Path (Join-Path $snap 'config.json')) { return $snap }
    return $null
}

# 等使用者輸入編號，最多 $Seconds 秒：時間到回傳 $null；開始打字後就不再倒數，等按 Enter
function Read-ChoiceTimed([string]$Prompt, [int]$Seconds) {
    try { $null = [Console]::KeyAvailable } catch { return (Read-Host $Prompt) }   # 不是互動式主控台：沒辦法倒數，直接問
    while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }        # 丟掉之前誤按的鍵
    $buf = ''; $typing = $false; $last = -1
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ($true) {
        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            if ($k.Key -eq 'Enter') { Write-Host ''; return $buf }
            if ($k.Key -eq 'Backspace') { if ($buf.Length -gt 0) { $buf = $buf.Substring(0, $buf.Length - 1); Write-Host -NoNewline "`b `b" }; continue }
            if ($k.KeyChar -match '^\d$') {
                if (-not $typing) { $typing = $true; Write-Host -NoNewline ("`r{0}{1}`r{2}：" -f $Prompt, (' ' * 24), $Prompt) }
                $buf += $k.KeyChar; Write-Host -NoNewline $k.KeyChar
            }
            continue
        }
        if (-not $typing) {
            $left = [int][Math]::Ceiling(($deadline - (Get-Date)).TotalSeconds)
            if ($left -le 0) { Write-Host ''; return $null }
            if ($left -ne $last) { Write-Host -NoNewline ("`r{0}（{1} 秒後自動用上次的）：  " -f $Prompt, $left); $last = $left }
        }
        Start-Sleep -Milliseconds 100
    }
}

# 選模型：編號照 models.ps1 的順序；選過的編號存在 $ModelFile
#   第一次（沒有存檔）：一直等你輸入
#   之後：30 秒內沒輸入（或直接按 Enter）就用上次存的
$ModelFile = Join-Path $LanDir '4-run-model.txt'
$ChoiceTimeoutSec = 30
Step '選擇模型'
$entry = $null
if ($Model) {
    $entry = Resolve-ModelArg $Model
    if (-not $entry) { Fail "看不懂 '$Model'：請給編號（1 到 $($Models.Count)），或 Hugging Face repo 名稱（擁有者/名稱）" }
} else {
    $downloaded = @{}
    for ($i = 0; $i -lt $Models.Count; $i++) { if (Get-ModelSnapshot $Models[$i].Repo) { $downloaded[$i + 1] = $true } }
    if ($downloaded.Count -eq 0) { Fail '還沒有下載任何模型，請先跑步驟 3' }
    # 上次選的：編號要還在清單裡、模型也還在，才算數
    $savedNo = $null
    if (Test-Path $ModelFile) {
        $s = (Get-Content $ModelFile -Raw).Trim()
        if ($s -match '^\d+$' -and $downloaded.ContainsKey([int]$s)) { $savedNo = [int]$s }
        else { Warn "$ModelFile 記錄的模型（'$s'）不在清單裡或還沒下載，請重新選" }
    }
    for ($i = 0; $i -lt $Models.Count; $i++) {
        $no = $i + 1
        $mark = if (-not $downloaded.ContainsKey($no)) { '（還沒下載）' } elseif ($no -eq $savedNo) { '  ← 上次用的' } else { '' }
        $color = if ($downloaded.ContainsKey($no)) { 'White' } else { 'DarkGray' }
        Write-Host ('  {0}. {1}{2}' -f $no, $Models[$i].Desc, $mark) -ForegroundColor $color
        Write-Host ('     {0}' -f $Models[$i].Repo) -ForegroundColor DarkGray
    }
    while (-not $entry) {
        if ($savedNo) {
            $ans = Read-ChoiceTimed "輸入編號換模型，直接按 Enter 用上次的 $savedNo" $ChoiceTimeoutSec
            if (-not $ans) { $entry = $Models[$savedNo - 1]; break }
        } else {
            $ans = (Read-Host '輸入要跑的模型編號').Trim()
            if (-not $ans) { continue }
        }
        if ($ans -notmatch '^\d+$' -or [int]$ans -lt 1 -or [int]$ans -gt $Models.Count) { Warn "沒有編號 $ans，請輸入 1 到 $($Models.Count)"; continue }
        if (-not $downloaded.ContainsKey([int]$ans)) { Warn "$($Models[[int]$ans - 1].Repo) 還沒下載（先跑步驟 3），請選別的"; continue }
        $entry = $Models[[int]$ans - 1]
    }
}
$ModelRepo = $entry.Repo
$ServeName = $entry.Name
$IsFlashNext = $ModelRepo -match 'Flash-Next'
if ($Context -le 0)  { $Context = $entry.Context }
if ($Parallel -le 0) { $Parallel = $entry.Parallel }
Ok "$ModelRepo（model 名稱：$ServeName）"

Step '啟動前檢查'
$server = Join-Path $TfRoot 'zig-out\native\bin\tensorfold-native.exe'
if (-not (Test-Path $server)) { Fail "找不到 $server，請先跑步驟 2" }
$snapshot = Get-ModelSnapshot $ModelRepo
if (-not $snapshot) { Fail "找不到模型 $ModelRepo，請先跑步驟 3 下載它" }
Ok "模型：$snapshot"
# context 不能超過模型訓練的長度（config.json 的 max_position_embeddings；多模態模型在 text_config 裡）
try {
    $cfgJson = Get-Content (Join-Path $snapshot 'config.json') -Raw | ConvertFrom-Json
    $maxCtx = if ($cfgJson.text_config -and $cfgJson.text_config.max_position_embeddings) { [int]$cfgJson.text_config.max_position_embeddings } else { [int]$cfgJson.max_position_embeddings }
    if ($maxCtx -gt 0 -and $Context -gt $maxCtx) { Warn "-Context $Context 超過這個模型的上限 $maxCtx，改用 $maxCtx"; $Context = $maxCtx }
} catch { }
if ($entry.Tokenizer) {
    $problem = Install-TokenizerFiles $entry $snapshot
    if ($problem) { Fail "這個模型缺 tokenizer.json，補的時候出問題：$problem" }
    Ok 'tokenizer.json、chat_template.jinja（Qwen4 repo 沒附，已從 Qwen 官方 tokenizer-compat 補上）'
}
# 記下這次的模型編號，下次 30 秒沒選就用它（清單以外的 repo 沒有編號，不記）
$idx = [array]::IndexOf(@($Models | ForEach-Object Repo), $ModelRepo)
if ($idx -ge 0) {
    New-Item -ItemType Directory -Force -Path $LanDir | Out-Null
    [IO.File]::WriteAllText($ModelFile, "$($idx + 1)`r`n", (New-Object Text.UTF8Encoding($false)))
}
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
# 模型專用的參數（models.ps1 的 ExtraArgs）。目前只有 Qwen4 用到：--spill-gib 0
#   TensorFold v1.4.0 起 serve 預設會把對話狀態存到 SSD（#3619），沒給 --learn / --spill-gib 時自動替模型開 --learn。
#   但 Qwen4 的 CUDA 伺服器不支援 --learn，結果一啟動就失敗：
#     tensorfold: Qwen4: --learn and --learn-conversations are unsupported
#   明確給 --spill-gib 0（0 = 不存到 SSD）就不會套用這個預設，Qwen4 才能正常啟動。
#   代價只是對話狀態不寫進 SSD，伺服器重開後舊對話要重新算 prompt；記憶體裡的 prompt cache 照常有效。
if ($entry.ExtraArgs) { $argList += @($entry.ExtraArgs) }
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
if ($Vision -and $entry.Vision -eq $false) { Warn "$ModelRepo 在這一版 TensorFold 的原生伺服器不支援讀圖：這次只收文字"; $Vision = $false }
if ($Vision) {
    $caps = $null
    try { $caps = (& $server capabilities --json 2>$null | Out-String) | ConvertFrom-Json } catch { }
    $flagNames = @()
    if ($caps -and $caps.serve -and $caps.serve.flags) { $flagNames = @($caps.serve.flags.PSObject.Properties.Name) }
    if (-not $caps) { Warn '讀不到 capabilities --json，沒辦法確認能不能讀圖：這次只收文字'; $Vision = $false }
    elseif ($flagNames -notcontains '--vision') { Warn '這一版的 tensorfold-native 沒有 --vision 參數：這次只收文字'; $Vision = $false }
    elseif ($IsFlashNext -and $Parallel -lt 2) { Warn 'Flash Next 在 CUDA 上讀圖要 -Parallel 2 以上：這次只收文字'; $Vision = $false }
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
