# TensorFold × RTX Spark（Windows on Arm）自動化 script

這個資料夾可以放在任何地方，script 都能執行。**雙擊 `.cmd` 就會跑對應的 script**，跑完會停住讓你看結果。

TensorFold 原始碼、編譯結果、Zig、模型、快取**全部放在這個資料夾裡**（`tensorfold\`、`zig\`、`models\`、`cache\`，路徑都在 `paths.ps1`，`.gitignore` 已經排除）。模型很大，這個資料夾要放在空間夠的磁碟上（每個模型約 60～110 GB）。

> ⚠️ **Windows on Arm 不支援多台機器一起跑一個模型。** TensorFold 的多機分散執行（`tf-muse`，靠 socket、pthread、RDMA 在機器之間傳資料）只能在 Linux 上用，修正檔會讓它在 Windows 上**跳過不編譯**。單台 RTX Spark 跑模型不受影響。

| 順序 | 雙擊 | 做什麼 | 大約時間 |
|---|---|---|---|
| 1 | `1-setup.cmd` | 檢查與安裝編譯環境；抓 TensorFold **固定的 v1.4.6 發布版本** | 幾分鐘（要補裝 VS 元件會更久） |
| 2 | `2-build.cmd` | 套用該版本的修正（有的話）、編譯 TensorFold、grammar、讀圖用的圖片解碼程式庫和讀影片用的 `tfvideo.dll`（畫面會顯示 Zig 的進度列）、補上 Qwen4 的 tokenizer、跑 GPU 測試；失敗時準備 AI debug<br>⚠️ **可能會被防毒軟體擋**（下載 FFmpeg DLL 那一段），見下面「防毒軟體可能會擋 `2-build`」 | 第一次十幾分鐘以上 |
| 3 | `3-pull.cmd` | 下載模型：直接按 Enter 全部下載（Qwen3.8 Flash Next Uncensored、Qwen3.8 Flash Next MLX 4-bit + MTP、Qwen4 35B-A3B Uncensored EXL3、Qwen4 35B-A3B TFQ 4.60），或輸入編號只下載一個；每次都抓 Hugging Face 上的最新版，見下面「3-pull 選模型」 | 看網速 |
| 4 | `4-run.cmd` | 選模型（第一次一直等你選，之後 30 秒沒選就用上次的），在新視窗啟動伺服器（預設開放給區域網路的其他機器、開啟讀圖），等模型載入完成（預設不送測試問題，要測試加 `-Test`） | 載入約 1 分鐘 |

每一步都可以重複執行，已經完成的部分會跳過。前一步出現紅色 `[X]` 就先處理，不要直接跳下一步。

### 移除

| 雙擊 | 刪除 | 保留 |
|---|---|---|
| `5-remove-build.cmd` | 編譯環境：`tensorfold\` 裡的原始碼（含 `.git`、`.zig-cache`、xgrammar、`deps`）、`zig\`、`cache\zig`（Zig 的編譯快取）、CUDA Toolkit（含 Nsight）；還有舊版 script 放在別處的東西（`%USERPROFILE%\source\repos\TensorFold`、winget 或 `%LOCALAPPDATA%` 裡的 Zig 和快取、`%USERPROFILE%\.cache\tensorfold`） | `tensorfold\zig-out`（伺服器、`tfgrammar.dll`、`turbojpeg.dll`、`libwebpdecoder.dll`、`tfvideo.dll` 和它用的 FFmpeg DLL）、`tensorfold\logs`、`tensorfold\lan`、`models\`、`cache\` 裡的 SSD spill、NVIDIA 驅動。`4-run.cmd` 照常能用 |
| `6-remove-all.cmd` | 上面全部，加上整個 `tensorfold\`、`models\`（全部模型）、`cache\`、4-run 加的防火牆規則 | NVIDIA 驅動、這個資料夾裡的 script |

- **NVIDIA 驅動兩支都不會動**：這套只能在 RTX Spark 上跑，驅動是顯示卡本身要用的。
- Visual Studio 和 Git 會個別問要不要移除，直接按 Enter 就是保留（其他專案可能也在用）。
- 刪之前會列出清單和大小，輸入 `y` 才開始。CUDA、Visual Studio、Git 的解除安裝會跳一次系統管理員確認。
- `5-remove-build` 刪之前會檢查伺服器需要的 DLL：有 DLL 只在 CUDA Toolkit 或 Visual Studio 裡的話，先複製到執行檔旁邊；刪完會再確認伺服器能啟動、`tfgrammar.dll` 能載入。
- 不會改回來的設定：系統長路徑（開著無害）、git 全域設定 `core.longpaths`、`core.autocrlf`。
- 刪完要重編或更新版本，從 `1-setup.cmd` 重新開始即可，會全部裝回來。

## 東西會裝在哪

| 項目 | 位置 | 怎麼裝 |
|---|---|---|
| Visual Studio 2026 Community（ARM64 C++ 編譯器、CMake） | VS 預設位置 | 沒裝的話，下載官方安裝程式（核對 Microsoft 數位簽章）自動安裝；已經有的話只補裝 ARM64 元件和 CMake |
| NVIDIA 驅動（617.21 以上） | NVIDIA 預設位置 | **要手動裝**：沒有或太舊時 `1-setup` 會停止、開下載頁，裝好再重跑 |
| CUDA Toolkit 13.x（arm64） | NVIDIA 預設位置 | **要手動裝**：winget 沒有 arm64 版。缺少時 `1-setup` 會停止、開下載頁，裝好再重跑 |
| Git | Git 預設位置 | winget |
| Zig（版本照原始碼的 `.zig-version`，v1.4.6 是 0.17.0） | 這個資料夾的 `zig\` | 從 ziglang.org 下載並核對檢查碼 |
| Zig 的全域編譯快取 | 這個資料夾的 `cache\zig` | `2-build` 用 `ZIG_GLOBAL_CACHE_DIR` 指過去 |
| TensorFold 原始碼 | 這個資料夾的 `tensorfold\` | git clone 固定的 v1.4.6 發布版本（tag）；舊版 script 放的 `%USERPROFILE%\source\repos\TensorFold`、`C:\dev\TensorFold` 會自動搬過來（搬過來要重跑一次 `2-build`） |
| xgrammar 原始碼 | `tensorfold\xgrammar`（跟官方 `docs/WINDOWS.md` 一樣放在 TensorFold 資料夾裡） | 版本照 `docs/WINDOWS.md` 指定的（v1.4.6 是 v0.2.8） |
| 圖片解碼程式庫原始碼：libjpeg-turbo 3.1.4.1、libwebp 1.6.0 | `tensorfold\deps` | `2-build` 用 git 抓固定的版本（tag） |
| Qwen4 tokenizer（`tokenizer.json`、`chat_template.jinja`） | `tensorfold\zig-out\native\share\tensorfold\tokenizers\qwen4-ultra` | `2-build` 從 Qwen 官方 `Qwen/Qwen4-35B-A3B` 的 `tokenizer-compat/`（固定版本）下載，SHA-256 跟 TensorFold 釘死的一樣才放。官方只有 macOS/Linux 發布壓縮檔附這個資料夾，自己編譯不會產生；沒有的話 Qwen4 會拒絕啟動 |
| `turbojpeg.dll`、`libwebpdecoder.dll`（讀 JPEG、WebP 圖片用） | `tensorfold\zig-out\native\lib`（跟 `tfgrammar.dll` 放一起） | `2-build` 用 CMake（Ninja，會用上全部核心）+ MSVC 編成 ARM64、靜態連結 C runtime；`4-run` 啟動時用 `TENSORFOLD_LIBTURBOJPEG`、`TENSORFOLD_LIBWEBP` 指給伺服器 |
| 模型 | 這個資料夾的 `models\`（Hugging Face 快取格式） | `tensorfold-native pull`（最新版，不固定版本）。`3-pull`、`4-run` 會把 `HF_HUB_CACHE` 指到這裡，不管系統有沒有設。舊版 script 下載到 `%USERPROFILE%\.cache\huggingface\hub` 的模型（`models.ps1` 列的），`1-setup` 會搬過來 |
| SSD spill（關模型時存到硬碟的狀態） | 這個資料夾的 `cache\.cache\tensorfold\spilled` | TensorFold 固定放在 `HOME\.cache\tensorfold`；`3-pull`、`4-run` 把伺服器的 `HOME` 指到 `cache\`。要清掉就刪 `cache\.cache`（先關伺服器） |
| 紀錄檔 | `tensorfold\logs` | 每次執行都會產生新的檔案 |

舊版 script 裝的 Zig（winget、`%LOCALAPPDATA%\Programs\zig`、`C:\tools\zig`）和 Zig 快取（`%LOCALAPPDATA%\zig`）用不到了，`5-remove-build` 會清掉。

`HOME` 改到 `cache\` 之後，Hugging Face 的登入 token 檔（`%USERPROFILE%\.cache\huggingface\token`）伺服器會找不到；`3-pull`、`4-run` 會先把它讀進 `HF_TOKEN`。已經設了 `HF_TOKEN` 環境變數的話就用那個。

## 版本更新與修正檔

`1-setup` 固定用 TensorFold `v1.4.6`，不會自動抓 GitHub 上的最新版。要換版本，改 `1-setup.ps1` 開頭設定區的 `$TfTag`（例如 `'v1.4.7'`）再重跑，會切換過去：切換前先把 TensorFold 原始碼裡被改過的檔案全部還原成原版（包括舊版的修正，自己手改的也會被蓋掉；`deps`、`lan`、`xgrammar`、`zig-out` 這些不是原始碼的資料夾不會動）。Zig 和 xgrammar 的版本也會跟著那一版的要求走。

修正檔用版本命名：`tensorfold-<版本>-windows-arm64.patch`，要放在這些 script 旁邊。`2-build` 只會套用**跟目前原始碼版本完全一樣**的修正檔：

| 狀況 | 2-build 怎麼做 |
|---|---|
| 有這個版本的修正檔 | 套用後編譯（已套用就跳過） |
| 新版，還沒有修正檔 | 用原版直接試編。成功就不需要修正檔 |
| 試編失敗（或 GPU 測試沒通過） | 在 `logs\ai-debug-<時間>\` 整理好 `errors.txt`、`environment.txt`、`full.log`、舊版修正檔和 `prompt.md`，提示詞自動複製到剪貼簿，並打開資料夾 |
| 有裝 Claude Code（`claude` 指令） | 會問要不要開一個 Claude Code 視窗，直接在原始碼資料夾裡照 `prompt.md` 修，最後產生新版的修正檔放到這個資料夾 |

修正檔做好之後，重跑 `2-build.cmd` 驗證：編譯成功，而且 GPU 測試 `glue` 全部 byte-equal 才算數。

### 目前的修正檔：`tensorfold-1.4.6-windows-arm64.patch`

| 檔案 | 問題 | 修正 |
|---|---|---|
| `zig/tests/qwen3_asr_cuda.zig` | 計時函式直接呼叫 Linux 的 `clock_gettime` | 改用 TensorFold 自己的跨平台介面 |
| `zig/build/muse.zig` | `tf-muse`（多機分散執行的輔助程式）用到 Linux 才有的功能 | 在 Windows 上不編譯 |
| `zig/build/video.zig` | `tfvideo.dll` 只能靜態連結 FFmpeg，還會連結 Unix 的 `m` 程式庫；v1.4.0 新增的影片編碼器還會用 `pkg-config` 找外部 codec | Windows 上改連 FFmpeg 共用 DLL 版的 import library（`lib\*.dll.a`），不連 `m`、不跑 `pkg-config`（codec 已經包在 FFmpeg DLL 裡） |
| `zig/src/core/tfvideo.zig` | Windows 上只用檔名載入 `tfvideo.dll`，但它裝在 `zig-out\native\lib`，不在執行檔旁邊也不在 PATH，所以伺服器啟動時載入失敗、把影片關掉（`/v1/models` 沒有 `video`，送影片回 HTTP 400）；`capabilities --json` 會去 `lib` 找，所以顯示找得到 | Windows 上先找執行檔的 `..\lib\tfvideo.dll`，再找執行檔旁邊，最後才只用檔名（和 capabilities 的找法一樣） |

這個修正檔是直接對 v1.4.6 原版原始碼做的，一個檔案就包含全部修正，不需要也不要再套舊版（v1.4.2）的修正檔。v1.4.2 修正檔裡 `zig/kernels/cuda/fitq_rot.cuh` 的 `__builtin_ctz` 問題（MSVC 沒有這個函式，nvcc 報 `identifier "__builtin_ctz" is undefined`），v1.4.6 起上游已經改用自己的 `rot_ctz`，不用再改。v1.4.0、v1.4.1 修正檔裡 `zig/src/families/qwen3_5/cuda_draft_quant_cache.zig` 的 `munmap` 問題（Windows 連結時 `lld-link: undefined symbol: munmap`），v1.4.2 起上游已經改成只在 Linux 呼叫，不用再改。`tf-muse` 在 v1.4.0 上游已經改成 Windows 不安裝，修正檔裡的那段保留下來，讓單獨叫 `tf-muse` 也不會去編它。v1.3.7 修正檔裡 `zig/kernels/cuda/fn_int4.cu` 的 `__restrict__` 問題，v1.3.8 起上游已經修好，不用再改。

## 3-pull 選模型

雙擊 `3-pull.cmd` 會列出可以下載的模型：**直接按 Enter 就全部下載**，輸入編號只下載那一個。

| 編號 | 模型 |
|---|---|
| 1 | `yikoudazhong/Qwen3.8-Flash-Next-Uncensored-TF-4bit-MTP`：Qwen3.8 Flash Next **Uncensored**（約 105 GiB）。從 `orcarouter/Qwen3.8-Flash-Next-Uncensored` 轉成跟 TensorFold 官方 MLX 4-bit + MTP 一模一樣的格式（3747 個權重的名稱、分檔、dtype、形狀和 `config.json` 都相同），所以走同一套程式，讀圖、MTP 都一樣。⚠️ 模型的安全限制被移除了（abliterated），會回答原版拒絕的內容，用途和後果自己負責；這是個人轉檔，不是 TensorFold 或 Qwen 官方出的 |
| 2 | `TensorFold/Qwen3.8-Flash-Next-MLX-4bit-MTP`：Qwen3.8 Flash Next（MLX 4-bit + MTP，CUDA 主要驗證路線） |
| 3 | `catonooka/Qwen4-35B-A3B-Heretic-Abliterated-EXL3-4.0bpw`：Qwen4 35B-A3B **Uncensored**（約 29 GiB；EXL3，專家 4.0 bpw、主幹 6 bit，含 MTP）。用 exllamav3 轉的，TensorFold 在 CUDA 上讀 Qwen4 的專家權重只認 TFQ5／TFQ6／EXL3／EXLR8，所以 GGUF、MLX、NVFP4 的 uncensored 版都不能用，這是目前唯一格式對得上的。repo 自己附 `tokenizer.json`，不用補。context、只收文字都跟 4 號一樣。⚠️ 模型的安全限制被移除了（abliterated），會回答原版拒絕的內容，用途和後果自己負責；這是個人轉檔，不是 TensorFold 或 Qwen 官方出的 |
| 4 | `TensorFold/Qwen4-35B-A3B-TFQ-4.60`：Qwen4 35B-A3B（TFQ 4.60），context 最長 1M（1048576），`4-run` 預設就開 1M、1 個 stream。**只收文字**：模型本身有視覺塔，但 TensorFold v1.4.6 的 Qwen4 原生伺服器只在 Mac（Metal）上做了讀圖，CUDA 上加 `--vision` 會拒絕啟動，所以 `4-run` 對它不開讀圖。（v1.4.0 時還要替它加 `--spill-gib 0`，因為預設的 SSD spill 會自動開 Qwen4 不支援的 `--learn`；v1.4.1 上游已經修好，不用再加） |

也可以在 PowerShell 直接指定編號、`all`，或 Hugging Face repo 名稱（清單以外的模型也行）：

```powershell
.\3-pull.ps1 4
.\3-pull.ps1 all
.\3-pull.ps1 TensorFold/Qwen4-35B-A3B-TFQ-4.60
```

- 全部下載時一個一個下，某個失敗會繼續下一個，最後列出沒下載完成的；重跑會接著下載。
- **Qwen4 會自動補 tokenizer**：`TensorFold/Qwen4-35B-A3B-TFQ-4.60` 只附 `tiktoken.model`，沒有 `tokenizer.json`；TensorFold v1.3.10 只對官方 Qwen4 Ultra 那一版會自己補，其他 Qwen4 會啟動失敗（`cannot read …/tokenizer.json (UnsupportedModel)`）。v1.4.0 起也認得 TensorFold 重新發布的 V2b 版（包括這個 TFQ-4.60），改用伺服器旁邊的 `share\tensorfold\tokenizers\qwen4-ultra`；這個資料夾官方只有 macOS/Linux 發布壓縮檔附，自己編譯沒有，沒有就報 `cannot load pinned Qwen4 Ultra release tokenizer assets (FileNotFound)`。所以補兩個地方：`2-build` 編完把它裝進 `zig-out\native\share`；`3-pull` 下載完、`4-run` 啟動前，再從 Qwen 官方 `Qwen/Qwen4-35B-A3B` 的 `tokenizer-compat/`（固定版本）下載 `tokenizer.json`、`chat_template.jinja` 放進模型資料夾，SHA-256 跟 TensorFold 原始碼裡釘死的 Qwen4 tokenizer 一樣才放；模型的 `tiktoken.model` 不是同一份詞表就不補。已經有的檔案不會動。
- 不固定版本：每次都抓 Hugging Face 上最新的（main），模型有更新時重跑就會更新。
- 模型清單在 `models.ps1`（`3-pull` 和 `4-run` 共用），要加新選項就照格式加一行：`Repo` 是 Hugging Face repo，`Name` 是伺服器的 model 名稱。清單順序就是選單編號，可以插在任何位置：`4-run` 記的是上次用的 repo 名稱，不是編號。

## 4-run 選模型

雙擊 `4-run.cmd` 會列出 `models.ps1` 裡的模型（還沒下載的會標出來，不能選）：

- **第一次**：一直等你輸入編號。
- **之後**：選過的模型（repo 名稱）存在 `tensorfold\lan\4-run-model.txt`，畫面會倒數 30 秒，時間到或直接按 Enter 就用上次的；30 秒內輸入別的編號就換模型，並記成新的。
- 開始打字後就不再倒數，等你按 Enter。
- 用 `-Model` 指定時不問，也會記下來。
- `5-remove-build` 會保留這個記錄（跟 API key 一起放在 `lan`），`6-remove-all` 會一起刪掉。

## 4-run 的參數

雙擊 `4-run.cmd` 會用預設值。要改參數，在 PowerShell 裡執行，例如：

```powershell
.\4-run.ps1 -Context 65536 -NoThinking
```

| 參數 | 預設 | 說明 |
|---|---|---|
| `-Model` | 自動 | 要跑哪個模型：`models.ps1` 清單的編號，或 Hugging Face repo 名稱，例如 `.\4-run.ps1 -Model 3`，給了就不問。不給的話會列出來選，見上面「4-run 選模型」 |
| `-Context` | 看模型 | 每個 stream 的 token 上限。Flash Next 預設 131072、最多 262144；Qwen4 預設 1048576（1M）、最多 1M。超過模型上限會自動改成上限 |
| `-Parallel` | 看模型 | 同時處理幾個請求。Flash Next 預設 2：131072 × 2 約 8 GiB，要 4 個就搭配 `-Context 65536`（約 10 GiB）。Qwen4 預設 1：1M 約 20 GiB，要 2 個可以用 `-Context 524288 -Parallel 2` |
| `-NoThinking` | 關 | 加上去就不思考、直接回答 |
| `-NoVision` | 關 | 讀圖（`--vision`）預設開啟，雙擊就能送圖片；加上去就只收文字。Flash Next 讀圖要 `-Parallel 2` 以上（預設就是 2），版本不支援、或加了 `--vision` 伺服器起不來時，會提醒並自動改成只收文字重開。缺少 JPEG／WebP 解碼程式庫時會列出來。啟動後會檢查 `/v1/models` 回報的 `vision` |
| `-Port` | 8080 | API 埠號 |
| `-Test` | 關 | 加上去才會在載入完成後送一個中文問題測試。預設不送，避免測試請求佔用 KV cache |
| `-LocalOnly` | 關 | 只給這台電腦用（127.0.0.1），不用 API key、不動防火牆 |
| `-ApiKey` | 無 | 改用自己指定的 API key，例如 `.\4-run.ps1 -ApiKey my-tensorfold-key-2026`。至少 16 個字元，只能用英文字母、數字和 `. _ ~ -`。指定一次就會存起來，之後不用再給，舊的 key 會失效 |
| `-NewKey` | 關 | 改用隨機產生的 48 字元 API key，舊的 key 會失效 |

### 讀圖

雙擊 `4-run.cmd` 就會開讀圖（`--vision`）。能讀哪些格式要看 `2-build` 有沒有把解碼程式庫編好，`4-run` 啟動時會逐項列出：

| 格式 | 需要 | 來源 |
|---|---|---|
| PNG | 不需要另外裝（待實測） | — |
| JPEG | `turbojpeg.dll`（libjpeg-turbo **3.1.4.1**，TensorFold 只認這一版） | `2-build` 自動編 |
| WebP | `libwebpdecoder.dll`（libwebp **1.6.0**，TensorFold 只認這一版） | `2-build` 自動編；Windows 上一定要用 `TENSORFOLD_LIBWEBP` 指定，`4-run` 會自動設 |
| 影片 | `tfvideo.dll`，加上 FFmpeg 的 `avcodec`、`avformat`、`avutil`、`swscale` DLL | `2-build` 每次都清掉舊的、重新下載 BtbN 編好的 FFmpeg（Windows ARM64、LGPL、共用 DLL 版）再編 `tfvideo.dll`。版本照 TensorFold 的要求（`zig\build\video.zig` 的 `pinned`，v1.4.6 是 9.0.2）：從 BtbN 現有的分支挑不比要求舊、而且最接近的那個。FFmpeg DLL 放在伺服器執行檔旁邊（`zig-out\native\bin`） |

> **Qwen3.8 Flash Next 從 v1.4.1 起在這套（原生伺服器 + CUDA）上可以看影片**：`/v1/models` 的 `input_types` 是 `text`、`image`、`video`，用 OpenAI 格式的 `video_url`（例如 `data:video/mp4;base64,...`）送就可以，不用再自己截圖當圖片送。v1.4.0 以前原生伺服器的 Flash Next CUDA 讀圖程式（`zig\src\families\flashnext\cuda_images.zig`）只做了圖片，送 `video_url` 會回 HTTP 400。影片要靠 `2-build` 編出來的 `tfvideo.dll` 和 FFmpeg DLL，沒編成功的話 `input_types` 就不會有 `video`。

`2-build` 編解碼程式庫失敗只會出現黃色警告，伺服器照常能用，只是那種格式的圖片會被拒絕。`tfvideo.dll` 也一樣，失敗只是不能送影片。紀錄檔在 `logs\libjpeg-turbo-<時間>.log`、`logs\libwebp-<時間>.log`、`logs\tfvideo-<時間>.log`。

### 讓其他機器連進來（預設）

> **第一次執行會隨機產生 48 字元的 API key**，存起來之後每次雙擊 `4-run.cmd` 都用同一組，啟動完成後畫面會列出來。想換成自己的 key：
>
> ```powershell
> .\4-run.ps1 -ApiKey 你自己的key   # 自己指定（至少 16 個字元，英文字母、數字和 . _ ~ -）
> .\4-run.ps1 -NewKey              # 或重新隨機產生一組 48 字元的 key
> ```
>
> 換一次就會存起來，之後雙擊 `4-run.cmd` 都用新的 key。只給這台電腦自己用的話，加 `-LocalOnly`。

| 項目 | 做法 |
|---|---|
| 監聽位址 | `--host 0.0.0.0`，同一個區域網路的機器都能連 |
| API key | 第一次執行時隨機產生（48 字元），存在 `tensorfold\lan\api-key.txt`，檔案權限只給你的帳號。沒帶 key 的請求會被拒絕 |
| Host 檢查 | 伺服器只接受列在 `--allowed-host` 的名稱，script 會自動把這台電腦的區域網路 IP 和電腦名稱加進去 |
| 防火牆 | 第一次執行時新增規則 `TensorFold (TCP 8080)`：只開這個埠號、只限這支伺服器程式、只限同一個子網路、只在私人/網域網路。會跳一次系統管理員確認 |
| 公用網路 | Windows 在「公用網路」會擋掉連進來的連線，script 會提示。要開放就到 設定 > 網路和網際網路 > 這個網路的內容，改成「私人網路」 |

啟動完成後畫面會列出網址和 key。client 這樣設定：

| 欄位 | 這台電腦 | 其他機器 |
|---|---|---|
| Base URL | `http://127.0.0.1:8080/v1` | `http://<畫面上列的 IP>:8080/v1` |
| API key | 畫面上列的 key | 畫面上列的 key |
| Model | 畫面上列的 Model（Flash Next 是 `flash-next`，Qwen4 35B-A3B 是 `qwen4-35b-a3b`，Uncensored 版是 `qwen4-35b-a3b-uncensored`） | 同左 |

`5-remove-build` 會保留 key 和防火牆規則；`6-remove-all` 會一起刪掉。

## 2-build 的參數

```powershell
.\2-build.ps1 -Clean       # 清掉舊的編譯結果全部重編
.\2-build.ps1 -SkipTests   # 不跑 GPU 測試
```

## 用在其他 Windows on Arm 機器（例如 DGX Station for Windows）

這套 script 是照 RTX Spark（sm_121）寫的。換到其他有 NVIDIA GPU 的 Windows on Arm 機器，只要改 `2-build.ps1` 開頭設定區的一個參數：

```powershell
$Sm = '121'    # 改成那張 GPU 的 compute capability，去掉小數點
```

查 compute capability：`nvidia-smi --query-gpu=name,compute_cap --format=csv`。例如顯示 `12.1` 就填 `121`、`10.3` 就填 `103`。

- 前提是 TensorFold 已經支援那個 compute capability，不支援的話改了也編不過。
- 機器上插了不只一張 GPU 的話，填要跑模型的那一張。
- 其他地方不用改：`1-setup` 的驅動版本只檢查下限，新驅動一定會通過；畫面上寫「RTX Spark」和 N1X 的地方只是說明文字。

## 防毒軟體可能會擋 `2-build`

`2-build` 編讀影片用的 `tfvideo.dll` 時，會用 PowerShell 從 GitHub 下載 FFmpeg 的 zip、解壓出 DLL，再把 DLL 複製到伺服器執行檔旁邊（`zig-out\native\bin`）。這種「從網路抓 DLL 放到執行檔旁邊」的行為，跟惡意程式常用的 DLL side-loading 很像，所以看行為判斷的防毒軟體可能會擋下來。

實際遇過：**卡巴斯基（Kaspersky）的 System Watcher（系統監控）** 跳出「應用程式出現惡意軟體特有的可疑行為」的警告，檢測名稱 `PDM:Trojan.Win32.Generic`，指向 `2-build.cmd`。`PDM` 是行為偵測、`Generic` 是沒有對上任何已知病毒，屬於誤判。

| 處理 | 做法 |
|---|---|
| 1. 先處理跳出來的視窗 | 選「不重新開機直接清除」（不要選要重新開機的那個）。`2-build.cmd` 如果被隔離，加完例外後從隔離區還原，或在這個資料夾跑 `git checkout -- 2-build.cmd` |
| 2. 加例外 | 把這個資料夾加進卡巴斯基的除外清單，套用範圍要包含 System Watcher（系統監控），或直接選全部元件：<br>• 這些 script 所在的資料夾（包含實際下載、解壓、複製 DLL 的 `tensorfold\`） |
| 3. 重跑 | 雙擊 `2-build.cmd` |

- 加例外是放寬防毒設定：被排除的資料夾裡，所有程式都不會再被行為偵測檢查，要自己判斷。
- 不想加例外的話，被擋的只有讀影片（`tfvideo.dll`）這一段，伺服器和讀圖照常能用。

## 注意

- 預設模型是 TensorFold 官方的 `TensorFold/Qwen3.8-Flash-Next-MLX-4bit-MTP`，這是它在 NVIDIA GPU 上主要驗證的 Flash Next 版本（官方在 GB10 上驗證；RTX Spark 跟 GB10 同為 sm_121）。「MLX 4-bit」只是權重格式，執行的是 TensorFold 自己的 CUDA kernel。
- 跑模型時要插電，電源模式切到效能模式，不然 GPU 會降頻。
- 一次只能跑一個模型。要換模型，先關掉伺服器視窗。
- 防毒軟體（例如卡巴斯基）可能會把 `2-build` 當成可疑程式，見上面「防毒軟體可能會擋 `2-build`」。
