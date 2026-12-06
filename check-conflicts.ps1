<#
.SYNOPSIS
  负责人用：多个开发分支同时交付时，不动工作区，预判冲突并给出建议合并顺序。

.DESCRIPTION
  对每个分支报告：相对主线改了哪些文件、和主线试合并是否冲突；
  再两两试合并，找出互相冲突的组合。使用 git merge-tree，不改任何文件、分支或工作区。
  不指定 -Branches 时，自动取所有「比主线多提交」的 dev/ 分支。
  需要 git 2.38+。
#>
param(
    [string]$Root,
    [string]$Base,
    [string[]]$Branches
)

. "$PSScriptRoot\_common.ps1"
if (-not $Base) { $Base = $script:DefaultBase }

$root = Get-MainRepoRoot $Root

$Branches = @($Branches | ForEach-Object { $_ -split ',' } | Where-Object { $_ })

if (-not $Branches -or $Branches.Count -eq 0) {
    $all = G $root @('for-each-ref', '--format=%(refname:short)', ('refs/heads/' + $script:DevPrefix))
    $Branches = @($all | Where-Object {
        $n = (G $root @('rev-list', '--count', "$Base..$_") | Select-Object -First 1)
        [int]$n -gt 0
    })
}
if ($Branches.Count -eq 0) { Ok "没有任何开发分支比 $Base 多提交，无需检查。"; exit 0 }

function Get-Changed([string]$br) { return @(G $root @('diff', '--name-only', "$Base...$br")) }

# 返回 @{ Clean = bool; Files = string[] }
function Test-Merge([string]$a, [string]$b) {
    $out = & git -C $root -c core.quotepath=false merge-tree --write-tree --name-only $a $b
    $code = $LASTEXITCODE
    $files = @()
    if ($code -ne 0) {
        $lines = @($out)
        for ($i = 1; $i -lt $lines.Count; $i++) {
            if ([string]::IsNullOrWhiteSpace($lines[$i])) { break }
            $files += $lines[$i]
        }
    }
    return @{ Clean = ($code -eq 0); Files = $files; Code = $code }
}

foreach ($b in $Branches) {
    & git -C $root rev-parse --verify --quiet "refs/heads/$b" | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail "分支不存在：$b" }
}

$info = @{}
Info "主线：$Base    待检查分支：$($Branches -join ', ')"
Info ''
foreach ($b in $Branches) {
    $ch = Get-Changed $b
    $m = Test-Merge $Base $b
    if ($m.Code -gt 1) { Fail "git merge-tree 执行失败（需要 git 2.38+）：$b" }
    $info[$b] = @{ Files = $ch; Main = $m }
    $tag = if ($m.Clean) { '可干净合并' } else { '与主线冲突：' + ($m.Files -join ', ') }
    Info ("{0}  改动 {1} 个文件  ->  {2}" -f $b, $ch.Count, $tag)
    foreach ($f in $ch) { Info "    $f" }
}

Info ''
Info '两两检查：'
$pairBad = 0
for ($i = 0; $i -lt $Branches.Count; $i++) {
    for ($j = $i + 1; $j -lt $Branches.Count; $j++) {
        $a = $Branches[$i]; $b = $Branches[$j]
        $overlap = @($info[$a].Files | Where-Object { $info[$b].Files -contains $_ })
        $m = Test-Merge $a $b
        if (-not $m.Clean) {
            $pairBad++
            Write-Host "[冲突] $a  x  $b  -> $($m.Files -join ', ')" -ForegroundColor Red
        } elseif ($overlap.Count -gt 0) {
            Warn "$a  x  $b  改了同一文件但能自动合并（合并后务必重跑测试）：$($overlap -join ', ')"
        } else {
            Ok "$a  x  $b  无重叠"
        }
    }
}

Info ''
$order = $Branches | Sort-Object { $info[$_].Files.Count }
Info "建议合并顺序（改动少的先合）：$($order -join '  ->  ')"
if ($pairBad -gt 0) {
    Write-Host "有 $pairBad 组互相冲突：先合并其中一个并安装，再让另一个开发运行 dev-sync.ps1 同步主线、解决冲突、重新 verify 后重新交付。" -ForegroundColor Yellow
    exit 1
}
Ok '分支之间没有冲突，可一次性合并，再统一安装一次。'
exit 0
