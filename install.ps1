<#
.SYNOPSIS
  把主线当前代码编译并安装到 app\（桌面快捷方式运行的那份），不覆盖用户数据。

.DESCRIPTION
  只在主工作副本（C:\projects-claude\操作说明书模板生成器）的主线上运行。流程：
   1 检查：在主线上、工作区干净（避免把没提交的东西装进去）、有 .NET SDK
   2 备份并记录 app\默认模板.html、草稿.html、程序设置.json 的哈希；顺手清理上次留下的 *.old-*（删不掉就忽略）
   3 先发布到临时目录（失败不会破坏现有 app\）
   4 默认程序开着也可以装，不关闭、不强杀。只有加了 -CloseApp 时，才尝试正常关闭窗口；关不掉就停下（不强杀，免得丢未保存内容）
   5 把发布结果拷进 app\，跳过受保护文件和浏览器数据。目标不存在则直接拷贝；哈希相同则跳过；内容不同则先试覆盖，文件被占用就改名为「原文件名.old-时间戳」再写入
   6 复核受保护文件哈希；不一致就从备份还原并报错
  不跑单元测试（merge-install.ps1 合并后已跑一次）。单独使用时可加 -RunTests。
  退出码：0 成功；1 失败；5 文件被占用且无法改名（或 -CloseApp 时程序关不掉）；10 没有 SDK。
#>
param(
    [string]$Root,
    [string]$Base,
    [switch]$AllowDirty,
    [switch]$RunTests,
    [switch]$Force,
    [switch]$CloseApp,
    [datetime]$RoundStart
)

. "$PSScriptRoot\_common.ps1"
if (-not $Base) { $Base = $script:DefaultBase }

$sw = [Diagnostics.Stopwatch]::StartNew()
$root = Get-MainRepoRoot $Root
if (-not $script:Cfg.安装目录) { Fail '项目配置里没有设置「安装目录」，本项目不需要安装步骤。' }
if (-not $script:Cfg.发布命令 -or @($script:Cfg.发布命令).Count -eq 0) { Fail '项目配置里没有设置「发布命令」。' }
$app = Join-Path $root $script:Cfg.安装目录
$procName = $script:Cfg.运行中的进程名
$mustExist = $script:Cfg.安装后必须存在
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

# 1 检查
$branch = Get-CurrentBranch $root
if ($branch -ne $Base) { Fail "主工作副本当前在 $branch，不是主线 $Base。安装只装主线代码。" }
$dirty = G $root @('status', '--porcelain')
if ($dirty.Count -gt 0 -and -not $AllowDirty) {
    Write-Host ($dirty | Select-Object -First 10) -Separator "`n"
    Fail '主线有未提交的改动：装进去的东西和主线对不上。请先把这些改动提交（或确认丢弃）。确有需要可加 -AllowDirty。'
}
$mis = @(Get-PairMismatches $root)
if ($mis.Count -gt 0) { Fail ("约定必须一致的文件不一致，先修正再安装：" + ($mis -join '; ')) }
if ((Test-NeedsDotnet $script:Cfg.发布命令) -or (Test-NeedsDotnet $script:Cfg.测试命令)) { $null = Require-Dotnet }
$sha = (G $root @('rev-parse', '--short', 'HEAD') | Select-Object -First 1)
Info "安装主线 $Base @ $sha  ->  $app"

if ($RunTests -and @($script:Cfg.测试命令).Count -gt 0) {
    Info '运行测试……'
    $r = Invoke-Cmd $script:Cfg.测试命令 $root
    if ($r.Code -ne 0) { Fail '测试未通过，已停止安装。' }
}

if ($Force) {
    Warn '已不再强制结束正在运行的程序（-Force 不会强杀）。程序开着也可以直接安装；如需先尝试正常关闭窗口，请加 -CloseApp。'
}

# 2 备份并记录哈希；清理上次留下的 *.old-*
$backupRoot = Join-Path $script:WorkflowDir '备份'
$backupDir = Join-Path $backupRoot $stamp
$hashes = @{}
New-Item -ItemType Directory -Force $app | Out-Null
$appFull = (Resolve-Path -LiteralPath $app).Path.TrimEnd('\')
Get-ChildItem -LiteralPath $appFull -Recurse -File -Filter '*.old-*' -ErrorAction SilentlyContinue | ForEach-Object {
    $relOld = $_.FullName.Substring($appFull.Length + 1)
    $topOld = $relOld.Split('\')[0]
    if ($script:ProtectedAppDirs -contains $topOld) { return }
    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
}
foreach ($f in $script:ProtectedAppFiles) {
    $p = Join-Path $app $f
    if (Test-Path -LiteralPath $p) {
        $hashes[$f] = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
        New-Item -ItemType Directory -Force $backupDir | Out-Null
        Copy-Item -LiteralPath $p -Destination (Join-Path $backupDir $f) -Force
    } else {
        $hashes[$f] = $null
    }
}

# 3 先发布到临时目录
$stage = Join-Path $env:TEMP "manual-publish-$stamp"
Info '正在编译发布到临时目录……'
$psw = [Diagnostics.Stopwatch]::StartNew()
$pub = Invoke-Cmd $script:Cfg.发布命令 $root $stage
if ($pub.Code -ne 0) { Fail "发布命令失败（退出码 $($pub.Code)）。现有安装目录没有被改动。" }
if ($mustExist -and -not (Test-Path -LiteralPath (Join-Path $stage $mustExist))) { Fail "发布结果里没有 $mustExist。" }
Info ("编译发布用时 {0}" -f (Format-Elapsed $psw.Elapsed))

# 4 默认不关闭正在运行的程序。只有 -CloseApp 才尝试正常关闭窗口（不强杀）
function Get-AppProcesses {
    if (-not $procName) { return @() }
    return @(Get-Process -Name $procName -ErrorAction SilentlyContinue | Where-Object {
        try { $_.Path -and $_.Path.StartsWith($app, [StringComparison]::OrdinalIgnoreCase) } catch { $false }
    })
}
$procs = @(Get-AppProcesses)
$runningDuringInstall = $procs.Count -gt 0
if ($runningDuringInstall -and $CloseApp) {
    Info '已指定 -CloseApp，尝试正常关闭窗口……'
    foreach ($p in $procs) { [void]$p.CloseMainWindow() }
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline -and (@(Get-Process -Name $procName -ErrorAction SilentlyContinue | Where-Object { $_.Id -in $procs.Id }).Count -gt 0)) {
        Start-Sleep -Milliseconds 300
    }
    $left = @(Get-Process -Name $procName -ErrorAction SilentlyContinue | Where-Object { $_.Id -in $procs.Id })
    if ($left.Count -gt 0) {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
        Fail '程序还开着，关不掉（可能在等你保存）。请先关闭程序再重新运行安装；也可以不加 -CloseApp，让安装在程序开着时直接替换被占用的文件（不会强杀）。' 5
    }
    $runningDuringInstall = $false
}

# 5 拷贝，跳过受保护文件和浏览器数据
$stageFull = (Resolve-Path -LiteralPath $stage).Path.TrimEnd('\')
$copied = 0
Get-ChildItem -LiteralPath $stageFull -Recurse -File | ForEach-Object {
    $srcPath = $_.FullName
    $rel = $srcPath.Substring($stageFull.Length + 1)
    $top = $rel.Split('\')[0]
    if ($script:ProtectedAppDirs -contains $top) { return }
    if ($script:ProtectedAppFiles -contains $rel) {
        # 只在用户还没有这个文件时才放种子（首次安装）
        if (Test-Path -LiteralPath (Join-Path $app $rel)) { return }
    }
    $dest = Join-Path $app $rel
    New-Item -ItemType Directory -Force (Split-Path $dest -Parent) | Out-Null
    if (-not (Test-Path -LiteralPath $dest)) {
        Copy-Item -LiteralPath $srcPath -Destination $dest
        $script:copied++
        return
    }
    $same = (Get-FileHash -LiteralPath $srcPath -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash
    if ($same) { return }
    try {
        Copy-Item -LiteralPath $srcPath -Destination $dest -Force -ErrorAction Stop
        $script:copied++
        return
    } catch {
        $oldLeaf = (Split-Path $dest -Leaf) + ".old-$stamp"
        $oldPath = Join-Path (Split-Path $dest -Parent) $oldLeaf
        if (Test-Path -LiteralPath $oldPath) {
            $oldLeaf = (Split-Path $dest -Leaf) + ".old-$stamp-" + (Get-Date -Format 'fff')
            $oldPath = Join-Path (Split-Path $dest -Parent) $oldLeaf
        }
        try {
            Rename-Item -LiteralPath $dest -NewName $oldLeaf -ErrorAction Stop
        } catch {
            $renameErr = $_.Exception.Message
            Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
            Fail ("文件被占用，无法替换，连重命名也失败：$rel`n$renameErr`n请先关闭占用该文件的程序后重试；也可以给 install.ps1 加上 -CloseApp，先尝试正常关闭窗口（不会强杀）。") 5
        }
        $copiedAfterRename = $false
        $copyErr = $null
        foreach ($attempt in 1..5) {
            try {
                Copy-Item -LiteralPath $srcPath -Destination $dest -ErrorAction Stop
                $copiedAfterRename = $true
                break
            } catch {
                $copyErr = $_.Exception.Message
                Start-Sleep -Milliseconds 200
            }
        }
        if (-not $copiedAfterRename) {
            Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
            Fail ("已把占用中的文件改名为 $oldLeaf，但把新文件拷到 $rel 失败。$copyErr`n请检查后重试；也可以给 install.ps1 加上 -CloseApp，先尝试正常关闭窗口（不会强杀）。") 5
        }
        $script:copied++
    }
}
Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue

# 6 复核受保护文件
$restored = @()
foreach ($f in $script:ProtectedAppFiles) {
    if ($null -eq $hashes[$f]) { continue }
    $p = Join-Path $app $f
    $now = if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash } else { $null }
    if ($now -ne $hashes[$f]) {
        Copy-Item -LiteralPath (Join-Path $backupDir $f) -Destination $p -Force
        $restored += $f
    }
}
if ($restored.Count -gt 0) { Fail ("安装过程改动了用户文件，已从备份还原：" + ($restored -join ', ') + "。请排查后再装。") }

# 备份只留最近 3 份
if (Test-Path -LiteralPath $backupRoot) {
    Get-ChildItem -LiteralPath $backupRoot -Directory | Sort-Object Name -Descending | Select-Object -Skip 3 |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
}

$exeNote = ''
if ($mustExist) {
    $exeTime = (Get-Item -LiteralPath (Join-Path $app $mustExist)).LastWriteTime.ToString('HH:mm:ss')
    $exeNote = "，$mustExist 时间 $exeTime"
}
$sw.Stop()
Ok ("安装完成：主线 {0}，更新 {1} 个文件{2}，用户文件校验一致。" -f $sha, $copied, $exeNote)
if (@(Get-AppProcesses).Count -gt 0 -or $runningDuringInstall) {
    Info '程序正在运行时已安装，当前开着的窗口仍是旧版本，重启软件后生效。'
}
Info ("安装用时 {0}" -f (Format-Elapsed $sw.Elapsed))
if ($PSBoundParameters.ContainsKey('RoundStart')) {
    Info ("本轮修复总用时：{0}" -f (Format-Elapsed ((Get-Date) - $RoundStart)))
}
$line = "{0}  安装 {1}@{2}  用时 {3}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Base, $sha, (Format-Elapsed $sw.Elapsed)
Add-Content -LiteralPath (Join-Path $script:WorkflowDir '安装记录.log') -Value $line -Encoding UTF8
exit 0
