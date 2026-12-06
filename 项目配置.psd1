@{
    # ===== 本文件是这套工作流唯一需要按项目修改的地方 =====
    # 复用到别的项目：整夹复制本工作流目录，只改这个文件（见「复用指南.md」）。
    # 路径写法：除「主仓库」外，都是相对主仓库根目录的路径。

    项目名       = '操作说明书模板生成器'
    主仓库       = 'C:\projects-claude\操作说明书模板生成器'   # 主工作副本：负责人合并、安装都在这里
    主线分支     = 'master'
    开发分支前缀 = 'dev/'
    开发名称     = '说明书开发{0}'                              # {0} 会替换成编号；分支名 = 前缀 + 名称
    默认开发编号 = @(1, 2, 3, 4, 5)
    开发工作副本目录 = ''                                       # 留空 = 主仓库路径 + '-worktrees'

    # --- 自检 ---
    测试目录     = 'tests'                                      # 检查新增测试里有没有写死的绝对路径
    测试命令     = @('dotnet', 'test', 'tests\ManualApp.Core.Tests\ManualApp.Core.Tests.csproj', '-c', 'Release', '--nologo', '-v', 'q')
                                                                # 留空数组 @() = 本项目没有自动测试
    # 改动里不允许出现的文件（正则，用 / 分隔路径）：用户数据、发布产物
    禁止提交路径 = @('^app/', '(^|/)草稿\.html$', '(^|/)程序设置\.json$', '^默认模板\.html$', '浏览器数据/')
    # 必须逐字节一致的文件对：@(源, 副本)。改源文件后用 sync-seed.ps1 同步。没有就写 @()
    必须一致的文件 = @(
        , @('assets/engine.html', 'assets/默认模板.html')
    )

    # --- 安装 ---
    安装目录     = 'app'                                        # 留空 = 本项目不需要安装步骤
    受保护文件   = @('默认模板.html', '草稿.html', '程序设置.json')   # 安装目录内：安装时绝不覆盖
    受保护目录   = @('浏览器数据')
    发布命令     = @('dotnet', 'publish', 'src\ManualApp\ManualApp.csproj', '-c', 'Release', '-r', 'win-x64',
                     '--self-contained', 'false', '-p:PublishSingleFile=false', '-p:RollForward=LatestMajor',
                     '-o', '{OUT}', '--nologo', '-v', 'q')      # {OUT} = 脚本提供的临时输出目录
    运行中的进程名 = 'ManualTemplate'                           # 安装前需要先关闭的程序（不带 .exe）
    安装后必须存在 = 'ManualTemplate.exe'                       # 发布结果里必须有的文件
}
