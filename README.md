# 提速工作流

一个人负责、若干开发助手在本地用 Git 协作时用的脚本和说明。开发各自在 `dev/` 分支上改，负责人在主工作副本合并并安装。

本目录不是程序本体。程序在 `项目配置.psd1` 的「主仓库」，当前是 `C:\projects-claude\操作说明书模板生成器`（操作说明书模板生成器）。这里只有协作规则，以及检查、同步、合并、安装用的 PowerShell 脚本。

## 环境

- Windows PowerShell 5.1 或更新
- Git 2.38 或更新（`check-conflicts.ps1` 会用 `git merge-tree`）
- 当前配置里的测试和发布命令是 `dotnet`，主仓库需要已安装的 .NET SDK

本目录不用 `npm install`。

## 怎么用

在本目录打开 PowerShell 运行脚本，例如：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1 -AllowBase -SkipTests
powershell -NoProfile -ExecutionPolicy Bypass -File .\check-conflicts.ps1
```

| 脚本 | 谁用 | 做什么 |
|---|---|---|
| `setup-worktrees.ps1` | 负责人 | 给每个开发建独立工作副本（git worktree） |
| `dev-sync.ps1` | 开发 | 把自己的 `dev/` 分支同步到最新主线 |
| `sync-seed.ps1` | 开发 | 把配置里「必须一致」的源文件同步到副本。当前是主仓库的 `assets\engine.html` → `assets\默认模板.html` |
| `verify.ps1` | 开发交付前，负责人验收时 | 自检。结果写到该仓库的 `verify-report.md` |
| `check-conflicts.ps1` | 负责人 | 不动工作区，预判多个开发分支会不会冲突 |
| `merge-install.ps1` | 负责人，在主仓库主线上 | 合并已验收的分支，跑一次测试，再安装一次 |
| `install.ps1` | 负责人，在主仓库主线上 | 把主线编译安装到主仓库的 `app\`，不覆盖用户文件 |

规则正文在 `协作流程.md`。当前项目的分诊和约束在 `整改方案.md`。搬到别的项目看 `复用指南.md`。

## 换到别的项目

把本目录整夹复制到新位置，只改新目录里的 `项目配置.psd1`（主仓库路径、分支名、测试命令、发布命令、受保护文件）。脚本不要按项目改。

## 个人数据放在哪

用户文件在主仓库的 `app\` 里，不在本目录：

- `app\默认模板.html`
- `app\草稿.html`
- `app\程序设置.json`
- `app\浏览器数据\`

安装不会覆盖这些。安装前的副本写在本目录 `备份\`，只留最近 3 份。安装过程会追加本目录的 `安装记录.log`（该文件不提交）。
