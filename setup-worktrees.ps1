<#
.SYNOPSIS
  为每个开发创建独立工作副本（git worktree），避免多个开发在同一个文件夹里切分支互相踩。

.DESCRIPTION
  默认给「说明书开发1~5」各建一个：
    <主仓库>-worktrees\说明书开发N   <- 分支 dev/说明书开发N
  分支不存在就从主线新建；该分支已在别处检出则跳过并提示。
  新增第 6、7 个助手：-Numbers 6 或 -Numbers 6,7。
  工作副本里没有 app\（它被 .gitignore 忽略）：开发只能 verify，不能安装；安装只在主工作副本由负责人做。
  只做本地，不涉及任何远程。
#>
param(
    [string[]]$Numbers,
    [string]$Root,
    [string]$Base
)

. "$PSScriptRoot\_common.ps1"
if (-not $Base) { $Base = $script:DefaultBase }
$Numbers = @($Numbers | ForEach-Object { $_ -split ',' } | Where-Object { $_ } | ForEach-Object { [int]$_ })
if ($Numbers.Count -eq 0) { $Numbers = @($script:Cfg.默认开发编号) }

$main = Get-MainRepoRoot $Root
$wtRoot = if ($script:Cfg.开发工作副本目录) { $script:Cfg.开发工作副本目录 } else { "$main-worktrees" }
New-Item -ItemType Directory -Force $wtRoot | Out-Null

$existing = G $main @('worktree', 'list', '--porcelain')
foreach ($n in $Numbers) {
    $name = ($script:Cfg.开发名称 -f $n)
    $branch = $script:DevPrefix + $name
    $path = Join-Path $wtRoot $name

    $inUse = $existing | Where-Object { $_ -eq "branch refs/heads/$branch" }
    if ($inUse) {
        $where = $null
        for ($i = 0; $i -lt $existing.Count; $i++) {
            if ($existing[$i] -eq "branch refs/heads/$branch") { $where = $existing[$i - 2] -replace '^worktree ', ''; break }
        }
        Warn "$branch 已在工作副本中检出：$where（跳过）"
        continue
    }
    if (Test-Path -LiteralPath $path) { Warn "$path 已存在（跳过）"; continue }

    & git -C $main rev-parse --verify --quiet "refs/heads/$branch" | Out-Null
    if ($LASTEXITCODE -eq 0) {
        & git -C $main worktree add $path $branch
    } else {
        & git -C $main worktree add -b $branch $path $Base
    }
    if ($LASTEXITCODE -eq 0) { Ok "$name -> $path （分支 $branch）" } else { Warn "$name 创建失败，见上方 git 输出" }
}

Info ''
Info '当前工作副本：'
G $main @('worktree', 'list') | ForEach-Object { Info "  $_" }

$stale = G $main @('for-each-ref', '--format=%(refname:short)', ('refs/heads/' + $script:DevPrefix)) |
    Where-Object { $_ -match ([regex]::Escape($script:DevPrefix) + '.*[A-Z]$') }
if ($stale) { Info ''; Warn ("发现旧分支（未使用的话可由负责人用 git branch -d 清理）：" + ($stale -join ', ')) }
