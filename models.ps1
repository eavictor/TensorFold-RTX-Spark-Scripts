# 3-pull 和 4-run 共用的模型清單：要加新模型，照格式加一行
#   Repo：Hugging Face repo（擁有者/名稱），每次都抓最新版（main）
#   Name：伺服器的 model 名稱（client 送請求時填的 model）
#   Desc：選單上顯示的說明
#   Vision：$true = 4-run 預設開讀圖（--vision）；$false = 這個模型在目前的 TensorFold 不支援讀圖，只收文字
#   Tokenizer：$null，或 'qwen4' = repo 只附 tiktoken.model，要補 tokenizer.json，見下面 Install-TokenizerFiles
#   Context / Parallel：4-run 沒給 -Context / -Parallel 時用的預設值
#     （context 上限是模型 config.json 的 max_position_embeddings：Flash Next 262144、Qwen4 1048576）
#   ExtraArgs：4-run 啟動伺服器時多加的參數（例如 @('--spill-gib', '0')）
# 順序就是選單的編號，可以插在任何位置：4-run 記的是上次用的 repo 名稱，不是編號
# 第一個 Uncensored 版：個人轉檔（不是 TensorFold 官方），權重排列、形狀、dtype 和 config.json 跟官方 4-bit 版完全一樣，
#   所以走同一套程式；安全限制被移除了（abliterated），會回答原版拒絕的內容
# 第三個 Qwen4 Uncensored 版：catonooka 用 exllamav3 轉的 EXL3（專家 4.0 bpw、主幹 6 bit），也是個人轉檔。
#   Qwen4 在 CUDA 上只認 TFQ5/TFQ6/EXL3/EXLR8 的專家權重，GGUF、MLX、NVFP4 的 uncensored 版都載不起來；
#   這個 repo 用標準 model.safetensors.index.json 加 ngram_embedding.safetensors（TensorFold EXL3 讀取程式要找的檔名），
#   而且自己附 tokenizer.json，所以 Tokenizer = $null
# Qwen4 的 Vision = $false：TensorFold v1.4.2 的 Qwen4 原生伺服器在 CUDA 上一律拒絕 --vision（讀圖只做了 Metal）
#   （zig/src/families/qwen4/native_host.zig："Qwen4: --vision needs a published dense image schema"）
# Qwen4 預設 1M context、1 個 stream：40 層裡只有 10 層是 full attention，KV cache 約 20 KiB/token，1M 約 20 GiB
$Models = @(
    [pscustomobject]@{ Repo = 'yikoudazhong/Qwen3.8-Flash-Next-Uncensored-TF-4bit-MTP'; Name = 'flash-next-uncensored'; Desc = 'Qwen3.8 Flash Next Uncensored（移除安全限制；格式跟官方 MLX 4-bit + MTP 一樣）'; Vision = $true; Tokenizer = $null; Context = 131072; Parallel = 2; ExtraArgs = @() },
    [pscustomobject]@{ Repo = 'TensorFold/Qwen3.8-Flash-Next-MLX-4bit-MTP'; Name = 'flash-next';    Desc = 'Qwen3.8 Flash Next（MLX 4-bit + MTP，CUDA 主要驗證路線）'; Vision = $true;  Tokenizer = $null;   Context = 131072;  Parallel = 2; ExtraArgs = @() },
    [pscustomobject]@{ Repo = 'catonooka/Qwen4-35B-A3B-Heretic-Abliterated-EXL3-4.0bpw'; Name = 'qwen4-35b-a3b-uncensored'; Desc = 'Qwen4 35B-A3B Uncensored（移除安全限制；EXL3 4.0bpw，1M context，只收文字）'; Vision = $false; Tokenizer = $null; Context = 1048576; Parallel = 1; ExtraArgs = @() },
    [pscustomobject]@{ Repo = 'TensorFold/Qwen4-35B-A3B-TFQ-4.60';         Name = 'qwen4-35b-a3b'; Desc = 'Qwen4 35B-A3B（TFQ 4.60，1M context，只收文字）';             Vision = $false; Tokenizer = 'qwen4'; Context = 1048576; Parallel = 1; ExtraArgs = @() }
)

# 清單以外的 repo：用 repo 名稱的後半段當 model 名稱
function Get-ModelEntry([string]$Repo) {
    $m = $Models | Where-Object { $_.Repo -eq $Repo } | Select-Object -First 1
    if ($m) { return $m }
    return [pscustomobject]@{ Repo = $Repo; Name = ($Repo.Split('/')[1]).ToLower(); Desc = $Repo; Vision = $true; Tokenizer = $null; Context = 131072; Parallel = 2; ExtraArgs = @() }
}

# 參數可以是編號（清單裡的第幾個）或 repo 名稱；看不懂回傳 $null
function Resolve-ModelArg([string]$Arg) {
    if ($Arg -match '^\d+$') {
        $n = [int]$Arg
        if ($n -ge 1 -and $n -le $Models.Count) { return $Models[$n - 1] }
        return $null
    }
    if ($Arg -match '^[^/\s]+/[^/\s]+$') { return (Get-ModelEntry $Arg) }
    return $null
}

# ---------------- Qwen4 的 tokenizer ----------------
# Qwen4 的 repo 只附 tiktoken.model，沒有 tokenizer.json。TensorFold v1.3.10 只對「官方 Qwen4 Ultra 那一版」
# （config.json 完全一樣）改用它自己帶的 tokenizer，其他 Qwen4 checkpoint 會因為讀不到 tokenizer.json 起不來。
# v1.4.0 起也認得 V2b 版（包括 TFQ-4.60），但它找的 share\tensorfold\tokenizers\qwen4-ultra 在 Windows 編譯裡沒有裝，所以還是要補。
# 這裡補上的兩個檔案取自 Qwen 官方 Qwen/Qwen4-35B-A3B 的 tokenizer-compat/（固定版本），
# SHA-256 跟 TensorFold 原始碼 zig/src/server/qwen4_release_assets.zig 釘死的 Qwen4 tokenizer 完全一樣。
$Qwen4TokenizerSource = 'https://huggingface.co/Qwen/Qwen4-35B-A3B/resolve/e45bb9529f2e6c3f4c2c91984926a3e1619f296d/tokenizer-compat'
$Qwen4RanksSha = '0962a705e31bbe4a227efd28017240ad97378a5aeb16ea0fa0b818048dda7315'   # tiktoken.model（同一份詞表才補）
$Qwen4TokenizerFiles = @(
    @{ Name = 'tokenizer.json';      Sha = 'acfb8b5f1aefe5b6705cb33f4bd82e0525efcd6c26658f26a15397696983262e' },
    @{ Name = 'chat_template.jinja'; Sha = '33d8fe1cbc49b3320af4afe54b00b9cb14dbf26745e2284fa601bbf46eb958e0' }
)

# 把 Qwen4 tokenizer 檔案下載到 $Dir（先存成 .download，SHA-256 對了才改名）。回傳 $null = 好了；字串 = 問題
# $Files 是 $Qwen4TokenizerFiles 裡要下載的那幾個
function Save-Qwen4TokenizerFiles([string]$Dir, $Files) {
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    $oldProgress = $ProgressPreference; $ProgressPreference = 'SilentlyContinue'
    try {
        foreach ($f in $Files) {
            $dst = Join-Path $Dir $f.Name
            $tmp = "$dst.download"
            try { Invoke-WebRequest -Uri "$Qwen4TokenizerSource/$($f.Name)" -OutFile $tmp -UseBasicParsing -ErrorAction Stop }
            catch { Remove-Item $tmp -Force -ErrorAction SilentlyContinue; return "下載 $($f.Name) 失敗：$($_.Exception.Message)" }
            if ((Get-FileHash $tmp -Algorithm SHA256).Hash -ne $f.Sha) { Remove-Item $tmp -Force; return "下載的 $($f.Name) SHA-256 不對，沒有放進去" }
            Move-Item $tmp $dst -Force
        }
    } finally { $ProgressPreference = $oldProgress }
    return $null
}

# 需要的話把 tokenizer 檔案補進模型資料夾（snapshot）。回傳 $null = 好了（或不需要）；字串 = 問題
# 已經有的檔案不動（模型 repo 以後自己附的話不會被蓋掉）
function Install-TokenizerFiles($Entry, [string]$Snapshot) {
    if ($Entry.Tokenizer -ne 'qwen4') { return $null }
    $missing = @($Qwen4TokenizerFiles | Where-Object { -not (Test-Path (Join-Path $Snapshot $_.Name)) })
    if ($missing.Count -eq 0) { return $null }
    $ranks = Join-Path $Snapshot 'tiktoken.model'
    if (-not (Test-Path $ranks)) { return "$Snapshot 裡沒有 tiktoken.model，不知道要配哪一份 tokenizer" }
    if ((Get-FileHash $ranks -Algorithm SHA256).Hash -ne $Qwen4RanksSha) { return 'tiktoken.model 跟已知的 Qwen4 詞表不一樣（模型改版了？），沒有自動補 tokenizer.json' }
    return (Save-Qwen4TokenizerFiles $Snapshot $missing)
}

# TensorFold 自己找的 Qwen4 tokenizer：伺服器執行檔的 ..\share\tensorfold\tokenizers\qwen4-ultra
# 官方只有 macOS/Linux 的發布壓縮檔附這個資料夾，自己編譯（zig build）不會產生，所以 2-build 編完要補上。
# 模型資料夾沒有 tokenizer.json、config.json 又是 Ultra 或 V2b 版（v1.4.0 起）時，伺服器就用這裡的；找不到會拒絕啟動。
# $NativeDir = zig-out\native。回傳 $null = 好了；字串 = 問題。已經在而且 SHA-256 對的就不重新下載
function Install-Qwen4BundledTokenizer([string]$NativeDir) {
    $dir = Join-Path $NativeDir 'share\tensorfold\tokenizers\qwen4-ultra'
    $need = @($Qwen4TokenizerFiles | Where-Object { $p = Join-Path $dir $_.Name; -not ((Test-Path $p) -and (Get-FileHash $p -Algorithm SHA256).Hash -eq $_.Sha) })
    if ($need.Count -eq 0) { return $null }
    return (Save-Qwen4TokenizerFiles $dir $need)
}
