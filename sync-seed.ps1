<#
.SYNOPSIS
  改完（或解决冲突后）源文件，一键把它同步到「必须一致」的副本文件。

.DESCRIPTION
  项目配置.psd1 里的「必须一致的文件」列出了 @(源, 副本) 文件对。
  本项目是 assets\engine.html -> assets\默认模板.html，两者必须逐字节一致（README 约定 + 单元测试检查）。
  只需要手改源文件，再运行本脚本；不要两个文件各改一遍。没有配置文件对的项目，本脚本什么都不做。
#>
param([string]$Root)

. "$PSScriptRoot\_common.ps1"

$root = Get-RepoRoot $Root
$pairs = @($script:Cfg.必须一致的文件)
if ($pairs.Count -eq 0) { Ok '本项目没有配置需要保持一致的文件，无需同步。'; exit 0 }
if (Test-PairsSame $root) { Ok '配置里的文件对已经一致，无需同步。'; exit 0 }
foreach ($pair in $pairs) {
    $src = Join-Path $root ($pair[0] -replace '/', '\')
    $dst = Join-Path $root ($pair[1] -replace '/', '\')
    if (-not (Test-Path -LiteralPath $src)) { Fail "找不到源文件 $src" }
    Copy-Item -LiteralPath $src -Destination $dst -Force
    Info "已同步：$($pair[0]) -> $($pair[1])"
}
if (Test-PairsSame $root) { Ok '文件已一致。记得 git add 并提交。'; exit 0 }
Fail '同步后仍不一致。'
