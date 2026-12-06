<#
.SYNOPSIS
  负责人用：把一个或多个已验收的开发分支合并进主线，测一次，再安装一次。

.DESCRIPTION
  在主工作副本里执行（C:\projects-claude\操作说明书模板生成器）。流程：
   1 主线必须干净（否则停下，避免混入没提交的东西）
   2 依次 --no-ff 合并所列分支；某个分支冲突就跳过它并报告（该开发需 dev-sync.ps1 后重交），其余继续
   3 合并后只跑一次单元测试；未通过则整体回退到合并前，主线不留半成品
   4 调用 install.ps1 安装一次（-NoInstall 可只合并不安装）
   5 输出摘要；给了 -RoundStart 就打印「本轮修复总用时」，可直接贴进私聊
  退出码：0 成功；3 有分支被跳过（其余已装）；4 测试未通过已回退；其他 失败。

.EXAMPLE
  .\merge-install.ps1 -Branches dev/说明书开发1,dev/说明书开发3 -RoundStart '2026-12-01 03:10'
#>
param(
    [Parameter(Mandatory = $true)][string[]]$Branches,
    [string]$Root,
    [string]$Base,
    [datetime]$RoundStart,
    [switch]$SkipTests,
    [switch]$NoInstall,
    [switch]$Force
)

. "$PSScriptRoot\_common.ps1"
if (-not $Base) { $Base = $script:DefaultBase }

$sw = [Diagnostics.Stopwatch]::StartNew()
$root = Get-MainRepoRoot $Root
$Branches = @($Branches | ForEach-Object { $_ -split ',' } | Where-Object { $_ })

$cur = Get-CurrentBranch $root
if ($cur -ne $Base) {
    $d = G $root @('status', '--porcelain')
    if ($d.Count -gt 0) { Fail "主工作副本在 $cur 上且不干净，不能切回主线。" }
    & git -C $root switch $Base
    if ($LASTEXITCODE -ne 0) { Fail "切换到 $Base 失败。" }
}
$dirty = G $root @('status', '--porcelain')
if ($dirty.Count -gt 0) {
    Write-Host ($dirty | Select-Object -First 10) -Separator "`n"
    Fail '主线有未提交的改动，不能合并。请先处理（提交，或确认后丢弃）。'
}
$hasTests = (@($script:Cfg.测试命令).Count -gt 0) -and -not $SkipTests
$willInstall = [bool]$script:Cfg.安装目录 -and -not $NoInstall
if (-not $script:Cfg.安装目录 -and -not $NoInstall) { Info '本项目未配置安装目录：只合并和测试，不安装。' }
if (($hasTests -and (Test-NeedsDotnet $script:Cfg.测试命令)) -or ($willInstall -and (Test-NeedsDotnet $script:Cfg.发布命令))) { $null = Require-Dotnet }

$pre = (G $root @('rev-parse', 'HEAD') | Select-Object -First 1)
$merged = @(); $skipped = @()

foreach ($b in $Branches) {
    & git -C $root rev-parse --verify --quiet $b | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail "分支不存在：$b" }
    & git -C $root merge-base --is-ancestor $b HEAD
    if ($LASTEXITCODE -eq 0) { Warn "$b 已经在主线里，跳过。"; continue }

    Info "合并 $b ……"
    & git -C $root merge --no-ff --no-edit -m "合并 $b" $b
    if ($LASTEXITCODE -ne 0) {
        $conf = G $root @('diff', '--name-only', '--diff-filter=U')
        & git -C $root merge --abort
        Write-Host "[跳过] $b 与主线冲突：$($conf -join ', ')。让该开发运行 dev-sync.ps1 同步主线、解决冲突、重新 verify 后再交付。" -ForegroundColor Red
        $skipped += $b
    } else {
        $merged += $b
    }
}

if ($merged.Count -eq 0) {
    Warn '没有合并任何分支，不安装。'
    if ($skipped.Count -gt 0) { exit 3 } else { exit 0 }
}

# 合并后一致性与测试（只跑一次）
function Rollback([string]$why) {
    & git -C $root reset --hard $pre | Out-Null
    Fail "$why 已把主线回退到合并前（$($pre.Substring(0,7))）。各开发分支未受影响。" 4
}
$mis = @(Get-PairMismatches $root)
if ($mis.Count -gt 0) { Rollback ("合并后约定必须一致的文件不一致：" + ($mis -join '; ') + '。') }
if ($hasTests) {
    Info '合并完成，运行测试（只跑这一次）……'
    $r = Invoke-Cmd $script:Cfg.测试命令 $root
    if ($r.Code -ne 0) { Rollback '合并后测试未通过。' }
    Ok '合并后测试通过。'
}

if ($willInstall) {
    $args2 = @{ Root = $root; Base = $Base }
    if ($Force) { $args2.Force = $true }
    & "$PSScriptRoot\install.ps1" @args2
    if ($LASTEXITCODE -ne 0) { Fail "合并已完成但安装失败（见上方信息）。排除原因后可单独运行 install.ps1。" $LASTEXITCODE }
}

$sw.Stop()
$sha = (G $root @('rev-parse', '--short', 'HEAD') | Select-Object -First 1)
Info ''
Ok ("已合并：{0}；主线现在是 {1}" -f ($merged -join ', '), $sha)
if ($skipped.Count -gt 0) { Warn ("被跳过（冲突）：{0}" -f ($skipped -join ', ')) }
Info ("合并+安装用时 {0}" -f (Format-Elapsed $sw.Elapsed))
if ($PSBoundParameters.ContainsKey('RoundStart')) {
    Info ("本轮修复总用时：{0}" -f (Format-Elapsed ((Get-Date) - $RoundStart)))
}
if ($skipped.Count -gt 0) { exit 3 }
exit 0
