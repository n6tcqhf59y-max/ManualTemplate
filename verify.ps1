<#
.SYNOPSIS
  开发交付前的一键自检；负责人验收时也先跑它。

.DESCRIPTION
  在自己的工作副本里运行（默认取当前目录所在仓库）。依次检查：
   1 不在主线上（负责人验主线时加 -AllowBase）
   2 改动都已提交（工作区干净）
   3 已基于最新主线
   4 列出相对主线的改动文件
   5 没碰受保护文件（项目配置.psd1 的「禁止提交路径」）
   6 配置里要求逐字节一致的文件确实一致
   7 新增测试里没有写死的绝对路径
   8 配置里的测试命令全部通过
  结果同时写入 <git目录>\verify-report.md，可直接贴进交付汇报。
  退出码：0 全部通过；1 有未通过项；10 没有 .NET SDK。

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File C:\projects-claude\操作说明书工作流\verify.ps1
#>
param(
    [string]$Root,
    [string]$Base,
    [switch]$SkipTests,
    [switch]$AllowBase
)

. "$PSScriptRoot\_common.ps1"
if (-not $Base) { $Base = $script:DefaultBase }

$root = Get-RepoRoot $Root
$sw = [Diagnostics.Stopwatch]::StartNew()
$rows = New-Object System.Collections.ArrayList
$failed = $false

function Add-Row([string]$Name, [string]$Status, [string]$Detail) {
    [void]$rows.Add([pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail })
    switch ($Status) {
        'PASS' { Ok   "$Name  $Detail" }
        'WARN' { Warn "$Name  $Detail" }
        'SKIP' { Warn "$Name  （已跳过）$Detail" }
        default { Write-Host "[失败] $Name  $Detail" -ForegroundColor Red; $script:failed = $true }
    }
}

$branch = Get-CurrentBranch $root
$head   = (G $root @('rev-parse', '--short', 'HEAD') | Select-Object -First 1)
Info "仓库：$root"
Info "分支：$branch    提交：$head    对比主线：$Base"
Info ''

& git -C $root rev-parse --verify --quiet $Base | Out-Null
if ($LASTEXITCODE -ne 0) { Fail "找不到主线分支 $Base。" }

# 1 分支
if ($branch -eq $Base -and -not $AllowBase) {
    Add-Row '分支' 'FAIL' "当前在主线 $Base 上。开发必须在自己的 dev/ 分支里改，不要直接动主线。"
} else {
    Add-Row '分支' 'PASS' $branch
}

# 2 工作区干净
$dirty = G $root @('status', '--porcelain')
if ($dirty.Count -gt 0) {
    $list = ($dirty | Select-Object -First 8) -join '; '
    Add-Row '改动已提交' 'FAIL' "有 $($dirty.Count) 项未提交：$list"
} else {
    Add-Row '改动已提交' 'PASS' '工作区干净'
}

# 3 已基于最新主线
$changed = @()
if ($branch -ne $Base) {
    & git -C $root merge-base --is-ancestor $Base HEAD
    if ($LASTEXITCODE -eq 0) {
        Add-Row '基于最新主线' 'PASS' "已包含 $Base 的最新提交"
    } else {
        $behind = (G $root @('rev-list', '--count', "HEAD..$Base") | Select-Object -First 1)
        Add-Row '基于最新主线' 'FAIL' "落后主线 $behind 个提交。先运行 dev-sync.ps1 同步、解决冲突并重测。"
    }
    $changed = G $root @('diff', '--name-only', "$Base...HEAD")
} else {
    Add-Row '基于最新主线' 'SKIP' '正在验主线本身'
}

# 4 改动范围
$stat = ''
if ($branch -ne $Base) {
    if ($changed.Count -eq 0) {
        Add-Row '改动范围' 'WARN' "相对 $Base 没有任何提交的改动"
    } else {
        Add-Row '改动范围' 'PASS' "$($changed.Count) 个文件"
        $stat = (G $root @('diff', '--stat', "$Base...HEAD")) -join "`n"
    }
}

# 5 受保护文件
$patterns = @($script:Cfg.禁止提交路径)
$bad = @($changed | Where-Object { $c = $_; @($patterns | Where-Object { $c -match $_ }).Count -gt 0 })
if ($bad.Count -gt 0) {
    Add-Row '受保护文件' 'FAIL' ("改动里包含不该提交的用户数据/发布产物：" + ($bad -join ', '))
} else {
    Add-Row '受保护文件' 'PASS' '未触及用户数据/发布产物'
}

# 6 必须一致的文件对
$mis = @(Get-PairMismatches $root)
if ($script:Cfg.必须一致的文件.Count -eq 0) {
    Add-Row '文件一致' 'SKIP' '本项目未配置'
} elseif ($mis.Count -eq 0) {
    Add-Row '文件一致' 'PASS' '约定必须一致的文件逐字节一致'
} else {
    Add-Row '文件一致' 'FAIL' ("不一致：" + ($mis -join '; ') + '。改完源文件后运行 sync-seed.ps1 同步。')
}

# 7 新增测试里的写死路径
if ($branch -ne $Base -and $script:Cfg.测试目录) {
    $added = G $root @('diff', '-U0', "$Base...HEAD", '--', $script:Cfg.测试目录)
    $hits = @($added | Where-Object {
        $_ -match '^\+' -and $_ -notmatch '^\+\+\+' -and
        $_ -match '(?<![A-Za-z0-9])[A-Za-z]:[\\/]|/workspace/|/home/|/Users/'
    })
    if ($hits.Count -gt 0) {
        Add-Row '测试路径' 'FAIL' ("新增测试里有写死的绝对路径，请改成相对项目根目录（用 TestPaths.RepoRoot）：" + (($hits | Select-Object -First 3) -join ' | '))
    } else {
        Add-Row '测试路径' 'PASS' '新增测试没有写死的绝对路径'
    }
}

# 8 单元测试
$testLine = ''
if ($SkipTests) {
    Add-Row '单元测试' 'SKIP' '指定了 -SkipTests；交付汇报里不能用这个选项'
} elseif (@($script:Cfg.测试命令).Count -eq 0) {
    Add-Row '单元测试' 'SKIP' '本项目未配置测试命令'
} elseif ((Test-NeedsDotnet $script:Cfg.测试命令) -and -not (Find-Dotnet)) {
    Add-Row '单元测试' 'FAIL' '本机没有 .NET SDK，无法运行测试（需安装 .NET 8+ SDK）'
    $sdkMissing = $true
} else {
    Info ''
    Info '正在运行测试……'
    $tsw = [Diagnostics.Stopwatch]::StartNew()
    $r = Invoke-Cmd $script:Cfg.测试命令 $root '' -Quiet
    $tsw.Stop()
    $testLine = (@($r.Output | Where-Object { $_ -match '(已通过|Passed|Failed|失败|通过)' }) | Select-Object -Last 1)
    if ($r.Code -eq 0) {
        Add-Row '单元测试' 'PASS' ("{0}（用时 {1}）" -f $testLine, (Format-Elapsed $tsw.Elapsed))
    } else {
        Write-Host ((@($r.Output) | Select-Object -Last 25) -join "`n")
        Add-Row '单元测试' 'FAIL' "测试命令退出码 $($r.Code)。$testLine"
    }
}

$sw.Stop()
Info ''
$verdict = if ($failed) { '未通过' } else { '通过' }

# 报告
$gitDir = (& git -C $root rev-parse --absolute-git-dir | Select-Object -First 1)
$report = New-Object System.Text.StringBuilder
[void]$report.AppendLine("# 自检报告（$verdict）")
[void]$report.AppendLine("- 分支：$branch @ $head")
[void]$report.AppendLine("- 对比主线：$Base    自检用时：$(Format-Elapsed $sw.Elapsed)")
[void]$report.AppendLine('')
[void]$report.AppendLine('| 检查项 | 结果 | 说明 |')
[void]$report.AppendLine('|---|---|---|')
foreach ($r in $rows) { [void]$report.AppendLine("| $($r.Name) | $($r.Status) | $($r.Detail -replace '\|','/') |") }
if ($changed.Count -gt 0) {
    [void]$report.AppendLine('')
    [void]$report.AppendLine('## 改动文件')
    foreach ($c in $changed) { [void]$report.AppendLine("- $c") }
    [void]$report.AppendLine('')
    [void]$report.AppendLine('```')
    [void]$report.AppendLine($stat)
    [void]$report.AppendLine('```')
}
$reportPath = Join-Path $gitDir 'verify-report.md'
[System.IO.File]::WriteAllText($reportPath, $report.ToString(), (New-Object System.Text.UTF8Encoding($true)))

if ($failed) {
    Write-Host "自检未通过（用时 $(Format-Elapsed $sw.Elapsed)）。报告：$reportPath" -ForegroundColor Red
    if ($sdkMissing) { exit 10 }
    exit 1
}
Write-Host "自检全部通过（用时 $(Format-Elapsed $sw.Elapsed)）。报告：$reportPath" -ForegroundColor Green
exit 0
