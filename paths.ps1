# 所有腳本共用的路徑：全部放在這個 repo 資料夾裡（.gitignore 已經排除）
#   tensorfold\  TensorFold 原始碼、xgrammar、deps、編譯結果（zig-out）、logs、lan（API key、上次選的模型）
#   models\      模型（Hugging Face 快取格式；3-pull、4-run 會把 HF_HUB_CACHE 指到這裡）
#   cache\       伺服器的 HOME：SSD spill 在 cache\.cache\tensorfold\spilled；Zig 全域編譯快取在 cache\zig
#   zig\         Zig（從 ziglang.org 下載並核對檢查碼）
$RepoRoot   = $PSScriptRoot
$TfRoot     = Join-Path $RepoRoot 'tensorfold'
$ModelsDir  = Join-Path $RepoRoot 'models'
$CacheHome  = Join-Path $RepoRoot 'cache'
$ZigCache   = Join-Path $CacheHome 'zig'
$ZigRoot    = Join-Path $RepoRoot 'zig'
# 舊版 script 放東西的位置：1-setup 會搬過來，5-remove-build 會清掉
$OldTfRoots = @((Join-Path $env:USERPROFILE 'source\repos\TensorFold'), 'C:\dev\TensorFold')
$OldHubDir  = Join-Path $env:USERPROFILE '.cache\huggingface\hub'
$OldSpill   = Join-Path $env:USERPROFILE '.cache\tensorfold'
$OldZigDirs = @((Join-Path $env:LOCALAPPDATA 'Programs\zig'), 'C:\tools\zig')
$OldZigCache = Join-Path $env:LOCALAPPDATA 'zig'

# 這個資料夾裡的 Zig（版本要完全一樣）
function Find-Zig([string]$Version) {
    $z = Join-Path $ZigRoot "zig-aarch64-windows-$Version\zig.exe"
    if (Test-Path $z) { return $z }
    return $null
}
