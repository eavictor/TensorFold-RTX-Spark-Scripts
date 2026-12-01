<#
  TensorFold on NVIDIA RTX Spark (Windows on Arm) - 全部刪除

  跟 5-remove-build.ps1 一樣，再加上 zig-out、logs、整個 TensorFold 資料夾和模型（約 113 GB）。
  NVIDIA 驅動不會動。Visual Studio、Git 會個別詢問。
#>
& (Join-Path $PSScriptRoot '5-remove-build.ps1') -All
exit $LASTEXITCODE
