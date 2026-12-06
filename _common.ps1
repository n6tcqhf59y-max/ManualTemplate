# 公共函数。由其他脚本用 ". $PSScriptRoot\_common.ps1" 引入，不要单独运行。
# 项目相关的内容都在同目录的「项目配置.psd1」里。
# 约定：不使用 $ErrorActionPreference='Stop'（Windows PowerShell 5.1 下会把 git 的 stderr 当异常），
# 一律检查 $LASTEXITCODE，失败时调用 Fail。

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$script:WorkflowDir = $PSScriptRoot
$cfgPath = Join-Path $PSScriptRoot '项目配置.psd1'
if (-not (Test-Path -LiteralPath $cfgPath)) { Write-Host "[失败] 找不到配置文件：$cfgPath" -ForegroundColor Red; exit 1 }
$script:Cfg = Import-PowerShellDataFile -LiteralPath $cfgPath

$script:MainRepoDefault   = $script:Cfg.主仓库
$script:DefaultBase       = $script:Cfg.主线分支
$script:DevPrefix         = $script:Cfg.开发分支前缀
$script:ProtectedAppFiles = @($script:Cfg.受保护文件)
$script:ProtectedAppDirs  = @($script:Cfg.受保护目录)

function Fail([string]$Message, [int]$Code = 1) {
    Write-Host ''
    Write-Host "[失败] $Message" -ForegroundColor Red
    exit $Code
}

function Info([string]$Message)  { Write-Host $Message }
function Ok([string]$Message)    { Write-Host "[通过] $Message" -ForegroundColor Green }
function Warn([string]$Message)  { Write-Host "[警告] $Message" -ForegroundColor Yellow }

# 在指定仓库根目录执行 git，返回输出行数组；退出码在 $LASTEXITCODE。
function G([string]$Root, [string[]]$GitArgs) {
    $out = & git -C $Root -c core.quotepath=false @GitArgs
    return @($out)
}

# 解析仓库根目录：优先 -Root，其次当前目录所在仓库。
function Get-RepoRoot([string]$Root) {
    if ($Root) {
        if (-not (Test-Path -LiteralPath $Root)) { Fail "路径不存在：$Root" }
        $top = & git -C $Root rev-parse --show-toplevel
    } else {
        $top = & git rev-parse --show-toplevel
    }
    if ($LASTEXITCODE -ne 0 -or -not $top) { Fail '当前目录不在 git 仓库里。请先 cd 到你的工作副本，或用 -Root 指定。' }
    return (Resolve-Path -LiteralPath $top).Path
}

# 主工作副本（负责人合并、安装的那一份，安装目录在这里）。
function Get-MainRepoRoot([string]$Root) {
    if ($Root) { return (Get-RepoRoot $Root) }
    if ($script:MainRepoDefault -and (Test-Path -LiteralPath $script:MainRepoDefault)) { return (Get-RepoRoot $script:MainRepoDefault) }
    $top = Get-RepoRoot ''
    $first = & git -C $top worktree list --porcelain | Select-Object -First 1
    return ($first -replace '^worktree ', '')
}

function Get-CurrentBranch([string]$Root) {
    $b = & git -C $Root rev-parse --abbrev-ref HEAD
    return ($b | Select-Object -First 1)
}

# 找 dotnet.exe（要求装了 SDK，只有运行时不行）。找不到返回 $null。
function Find-Dotnet {
    $cands = @()
    $cmd = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($cmd) { $cands += $cmd.Source }
    $cands += 'C:\Program Files\dotnet\dotnet.exe'
    $cands += (Join-Path $env:USERPROFILE '.dotnet\dotnet.exe')
    $cands += (Join-Path $env:LOCALAPPDATA 'Microsoft\dotnet\dotnet.exe')
    if ($env:DOTNET_ROOT) { $cands += (Join-Path $env:DOTNET_ROOT 'dotnet.exe') }
    foreach ($c in ($cands | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $c)) { continue }
        $sdks = & $c --list-sdks
        if ($sdks) { return $c }
    }
    return $null
}

function Require-Dotnet {
    $d = Find-Dotnet
    if (-not $d) {
        Fail ('本机没有 .NET SDK（只有运行时不够，无法 dotnet test / publish）。' +
              "`n  请先安装 .NET 8 或更新的 SDK：https://dotnet.microsoft.com/download/dotnet/8.0" +
              "`n  装好后重开终端再试。") 10
    }
    return $d
}

# 配置里的命令数组是否以 dotnet 开头（决定要不要检查 SDK）。
function Test-NeedsDotnet([object[]]$Cmd) { return ($Cmd -and $Cmd.Count -gt 0 -and $Cmd[0] -eq 'dotnet') }

# 执行配置里的命令（数组：程序 + 参数）。在 $Root 下运行，{OUT} 替换为 $Out。
# 返回 @{ Code; Output }；输出同时实时打印到屏幕（除非 -Quiet）。
function Invoke-Cmd([object[]]$Cmd, [string]$Root, [string]$Out = '', [switch]$Quiet) {
    $exe = $Cmd[0]
    if ($exe -eq 'dotnet') { $exe = Require-Dotnet }
    $argv = @($Cmd | Select-Object -Skip 1 | ForEach-Object { ([string]$_).Replace('{OUT}', $Out) })
    Push-Location -LiteralPath $Root
    try {
        $o = & $exe @argv
        $code = $LASTEXITCODE
    } finally { Pop-Location }
    if (-not $Quiet) { @($o) | ForEach-Object { Write-Host $_ } }
    return @{ Code = $code; Output = @($o) }
}

# 必须逐字节一致的文件对（配置「必须一致的文件」）。没配置就视为一致。
function Get-PairMismatches([string]$Root) {
    $bad = @()
    foreach ($pair in @($script:Cfg.必须一致的文件)) {
        if (-not $pair -or $pair.Count -lt 2) { continue }
        $a = Join-Path $Root ($pair[0] -replace '/', '\')
        $b = Join-Path $Root ($pair[1] -replace '/', '\')
        if (-not (Test-Path -LiteralPath $a) -or -not (Test-Path -LiteralPath $b) -or
            (Get-FileHash -LiteralPath $a -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $b -Algorithm SHA256).Hash) {
            $bad += ("{0} <> {1}" -f $pair[0], $pair[1])
        }
    }
    return $bad
}
function Test-PairsSame([string]$Root) { return ((Get-PairMismatches $Root).Count -eq 0) }

function Format-Elapsed([TimeSpan]$ts) {
    if ($ts.TotalMinutes -ge 1) { return ('{0} 分 {1} 秒' -f [int][math]::Floor($ts.TotalMinutes), $ts.Seconds) }
    return ('{0} 秒' -f [int][math]::Round($ts.TotalSeconds))
}
