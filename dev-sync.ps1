<#
.SYNOPSIS
  开发在自己的工作副本里，把自己的 dev/ 分支同步到最新主线。

.DESCRIPTION
  - 开始新任务前跑一次：如果上一件事已经被合并进主线，分支直接对齐主线；
  - 交付前再跑一次：把主线上别人新合并的内容并进来。有冲突就留在本分支里，
    由开发自己解决、提交，然后重新跑 verify.ps1。
  - 不会丢任何未合并的提交：只有在「本分支所有提交都已在主线里」时才会对齐主线。
  退出码：0 完成；2 工作区不干净；3 合并有冲突；其他 失败。
#>
param(
    [string]$Root,
    [string]$Base,
    [switch]$AllowNonDev
)

. "$PSScriptRoot\_common.ps1"
if (-not $Base) { $Base = $script:DefaultBase }

$root = Get-RepoRoot $Root
$branch = Get-CurrentBranch $root

if ($branch -eq $Base) { Fail "当前在主线 $Base 上，不能在这里同步。请切到自己的 dev/ 分支所在的工作副本。" }
$pre = $script:DevPrefix + '*'
if ($branch -notlike $pre -and -not $AllowNonDev) { Fail "当前分支是 $branch，不是 $($script:DevPrefix) 开头的开发分支。确认无误可加 -AllowNonDev。" }

$dirty = G $root @('status', '--porcelain')
if ($dirty.Count -gt 0) {
    Write-Host ($dirty | Select-Object -First 10) -Separator "`n"
    Fail '工作区有未提交的改动。先提交（或确认丢弃）再同步。' 2
}

& git -C $root rev-parse --verify --quiet $Base | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "找不到主线分支 $Base。" }

$before = (G $root @('rev-parse', '--short', 'HEAD') | Select-Object -First 1)
$baseSha = (G $root @('rev-parse', '--short', $Base) | Select-Object -First 1)

& git -C $root merge-base --is-ancestor HEAD $Base
if ($LASTEXITCODE -eq 0) {
    # 本分支的提交都已在主线里（或还没有新提交）：直接对齐主线。
    & git -C $root reset --hard $Base | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail 'git reset 失败。' }
    Ok "分支已对齐主线 $Base（$before -> $baseSha）。可以开始新任务。"
    exit 0
}

& git -C $root merge-base --is-ancestor $Base HEAD
if ($LASTEXITCODE -eq 0) {
    Ok "已经基于最新主线（$baseSha），无需同步。"
    exit 0
}

& git -C $root merge --no-edit -m "同步主线 $Base 到 $branch" $Base
if ($LASTEXITCODE -ne 0) {
    $conf = G $root @('diff', '--name-only', '--diff-filter=U')
    Write-Host ''
    Write-Host '以下文件有冲突，请在本分支里解决：' -ForegroundColor Red
    $conf | ForEach-Object { Write-Host "  $_" }
    Write-Host '解决后：git add 这些文件 -> git commit --no-edit -> 重新运行 verify.ps1。' -ForegroundColor Yellow
    Write-Host '想放弃这次同步：git merge --abort' -ForegroundColor Yellow
    exit 3
}
Ok "已把主线 $Base（$baseSha）并入 $branch。请重新运行 verify.ps1 再交付。"
exit 0
