<#
  TensorFold on NVIDIA RTX Spark (Windows on Arm) - 全部刪除

  跟 5-remove-build.ps1 一樣，再加上這個資料夾裡的 tensorfold\（含 zig-out、logs、lan）、models\（全部模型）、cache\。
  NVIDIA 驅動不會動。Visual Studio、Git 會個別詢問。
#>
& (Join-Path $PSScriptRoot '5-remove-build.ps1') -All
exit $LASTEXITCODE
