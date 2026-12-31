# git-reader.nvim

在 Neovim 里连续阅读 Git 历史。核心依赖 Neovim 0.10+ 和 Git。AI 对话默认用 Codex CLI，也可以换成其他 CLI 或 gp.nvim。

## Quickstart

从普通文件选择入口。下文以空格作为 `<leader>`。

| 入口 | 视图 | 内容 |
| --- | --- | --- |
| `Space fvh` | Commit List | 完整提交 |
| `Space fvl` | Evolution | 当前行或选区涉及的 hunk |
| `Space fvf` | File History | 当前文件的 diff，跟随 Git 识别出的重命名 |
| `Space fvb` | Blame | 每行最后修改的日期、短 SHA 和作者 |

1. 在列表按 `/` 筛选 SHA、标题或作者，`Esc` 保留筛选。按 `Enter` 读提交，`J/K` 连续阅读。聚焦的 diff 用 `D` 展开完整提交，再按一次回到原位置。`i` 查看完整提交信息。
2. 在 Commit 或右侧 Preview 的文件名、diff 行按 `Enter` 读文件。删除行进入 parent，新增行进入当前版本。按 `Space fvgb` 回到原来的行。
3. 在 Commit 按 `F` 查文件历史，`L` 查行历史。在只读 File 按 `Space fvF` 或 `Space fvL`。在 File History 或 Evolution 按 `F` 追踪后续改动。
4. 按 `H` 查看浏览记录，`Enter` 选中任一步。按 `gH` 回到最初的列表，保留筛选和选中项。只有回退后打开新内容才会清除后续记录。

### 追踪后续改动

第一次按 `F` 追到本次阅读开始时的分支顶端。再次按 `F` 可改用其他分支或提交。终点必须包含正在阅读的版本。查询在原列表上方补入结果，保留筛选和选中提交。用 `K` 向上查看，`Enter` 阅读对应 diff。

- File History 展示后续文件变更，沿 Git 识别出的新路径继续，到删除为止。
- Evolution 查每行的下一次修改或删除。遇到合并时优先找原始改动，来源不明确时保留候选。请结合 diff 判断是否为移动或重构。在修改后的 `+` 行按 `L`，再按 `F` 可继续追踪。

### 导航

| 操作 | 专用页面 | 只读 File 和 Worktree |
| --- | --- | --- |
| 后退 / 前进 | `gb` / `gB` | `Space fvgb` / `Space fvgB` |
| 浏览记录 / Home | `H` / `gH` | `Space fvH` / `Space fvgH` |
| 管理 Worktree | `W` | `Space fvW` |
| 退出阅读 | `q` | `Space fvq` |

History、Worktrees 和帮助里的 `q` 只关闭当前界面。专用页面按 `gh` 速查，只读 File 和 Worktree 按 `Space fvgh`。在速查中按 `?` 打开 [Quickstart](doc/git-reader.txt)，也可执行 `:help git-reader-quickstart`。浏览记录独立于 Vim jumplist。

列表和 Preview 使用原生左右分屏，`p` 开关预览。宽度至少 100 列时自动显示预览，55–99 列时可手动开启。用 `:GitReader branch` 指定起点。

### 只读 File 和 Worktree

只读 File 按原文件名设置 `filetype`，使用虚拟路径。所有 Git Reader 操作都加 `Space fv` 前缀，包括 `d` 查本次变更、`f` 查版本全部文件、`m` 批注和 `a` 编辑 AI 草稿。

需要真实路径时按 `Space fvs` 或执行 `:GitReaderSource`。等顶部显示 `Worktree <SHA>` 再用文件搜索或 Neo-tree。也可以用 `:GitReaderSource Neotree` 或 `:GitReaderSource LeaderfFile` 自动打开工具。Worktree 接替只读 File 的浏览位置，保留文件和光标。

Worktree 顶栏显示短 SHA、提交日期、Active 用量和相对路径。长路径自动折叠。

- `Space fvgb` 返回上一页，保持 Tab 打开。
- `Space fvx` 关闭当前 Worktree Tab 并返回，历史位置和缓存保留。
- `Space fvq` 或专用阅读页面的 `q` 退出本次阅读，回到原编辑窗口。退出前检查本次新建的全部 Worktree Tab。若有未保存的修改或 Tab 内嵌终端，先处理再退出。退出时保留复用的其他会话 Tab、独立的 Codex 终端和全部磁盘缓存。

### 管理 Worktree

专用页面按 `W`，File 或 Worktree 按 `Space fvW`。普通文件可运行 `:GitReaderWorktrees`。列表包含当前仓库之前保留的 Git Reader 缓存，可用 `/` 筛选。History 中也能管理对应的 Worktree。

| 状态 | 占用 | 操作 |
| --- | --- | --- |
| Active | 阅读 Tab 和磁盘 | `x` 关 Tab，保留缓存 |
| Cached | 仅磁盘 | `Enter` 复用，`X` 确认后移除缓存 |
| Released | 仅保留浏览记录 | 在 History 按 `Enter` 重新检出并返回原位置 |

默认每个 Neovim 实例最多开 3 个阅读 Tab，每个仓库最多保留 5 份缓存，含正在阅读的版本。Codex 和其他 CLI 共用缓存，同一提交复用一份。终端不占阅读 Tab。达到上限时停止加载，保留当前位置和草稿，不自动清理。

`X` 也可以直接移除 Active 版本。未保存的编辑、正在使用该目录的 Agent、Git 锁、本地修改、未跟踪或忽略的文件都会阻止删除。Tab、缓冲区和 Agent 检查限于当前 Neovim 实例。

### Blame

普通文件、只读 File 和 Worktree 按 `Space fvb` 或执行 `:GitReaderBlame` 开关左侧分屏。普通文件和 Worktree 读取当前缓冲区，包括未保存的编辑。修改后自动刷新，未提交行显示 `Uncommitted`。只读 File 按当前阅读的提交追踪，无需检出。

两侧同步滚动。侧栏按 `Enter` 或 `o` 查看原始改动，`O` 读当时的文件，`s` 进入对应 Worktree。支持跨重命名跳转。在 Commit 按 `gb` 返回，在文件中用 `Space fvgb`。侧栏按 `q` 关闭，`gh` 速查。

### 批注

- `m` 写批注，`Enter` 保存，`Esc` 取消。提交列表行尾显示数量，能定位的 diff 或文件行显示最新摘要。同一行多条批注合并计数，复制代码时不包含这些标记。
- `M` 查当前提交，`N` 查全仓库。按 `/` 筛选，`Enter` 回到原位置，`e` 编辑原始 Markdown，保留首行定位信息。
- 在 Notes 按 `dd`，确认后永久删除选中的本地 Markdown 批注文件。默认取消。删除后保留筛选，返回时同步更新批注计数和行尾摘要。
- 每次阅读会话首次使用时建立内存索引。本次新增的批注立即可见。其他进程修改后，在提交列表按 `N` 重新读取。

## Setup

将仓库放在 `stdpath('config')/local/git-reader.nvim`，在 Neovim 配置中加载。使用插件管理器时可省略 runtimepath 设置。

```lua
vim.opt.rtp:prepend(vim.fn.stdpath('config') .. '/local/git-reader.nvim')
require('git-reader').setup({
  prefix = '<leader>fv',
  worktree = { max_active = 3, max_cached = 5 },
  agent = 'codex',
  agents = {
    -- 示例：安装对应 CLI 后，将 agent 改成 'claude'
    claude = { 'claude', '{prompt}' },
  },
})
```

## AI

1. 在 Commit 按 `a`，在只读 File 或 Worktree 的行或选区按 `<leader>fva`。草稿包含选区、版本、最多 8 条行历史和提交差异节选。编辑问题，检查要发送的内容。`Y` 可以只复制全文。
2. 在草稿的 Normal 模式按 `C`，在新 Tab 的交互终端启动 Agent 并传入完整草稿。首次可能需要登录或确认工作目录。默认用 `codex --sandbox read-only -- {prompt}`。
3. 终端内按 `Ctrl-\ Ctrl-N` 后按 `b` 回到草稿。对话运行中再按 `C` 只切回原终端。退出 Agent 后按 `C` 会重新启动并发送。

CLI 的工作目录为研究提交的 detached worktree。直接在 diff 删除行提问时，工作目录是这次变更后的版本，草稿同时给出删除前的选区版本。进入旧文件后再提问则使用旧版本。

设置 `agent = 'gp'` 可恢复 gp.nvim 草稿交接，无需 Worktree。自定义 CLI 使用字符串数组，仅允许一个独立的 `{prompt}` 参数。草稿作为命令行参数直接传递，不经过 shell，可能出现在本机进程列表中。其他 CLI 的权限由自身参数和配置决定。

## Behavior

- Commit List 异步加载前 200 条，停留时继续加载到 2,000 条。`L` 再加载 5,000 条。模糊匹配覆盖已加载的 SHA、标题、作者。已知 SHA 可用 `G` 直接打开。
- 行历史基于 Git 版本的行号。工作区有未提交的增删行时，先打开对应历史预览核对行号。向后追踪以 reverse blame 给出候选，需读 patch 核实。
- 预览不改当前分支。完整源码使用独立 Tab 和 detached worktree，默认保留以便复用。复用前检查仓库、HEAD 和本地修改。未保存的编辑、LSP 与索引仍由 Neovim 和各插件管理。
- Worktree 默认在 `stdpath('cache')/git-reader`。若仓库存在仅大小写不同的路径，可把 `setup` 的 `worktree_dir` 设为区分大小写的卷上的绝对目录，或传入接收仓库根路径的函数，返回目录或 nil。旧缓存保留并优先于重新检出。
- 只读预览中用 `<leader>fvf` 搜索该版本全部文件。LeaderF 和 Neo-tree 读取磁盘目录，需要先按 `<leader>fvs` 进入对应版本。
- 批注按本地仓库存储。生成草稿不启动 Agent。

## Test

在本目录执行 `sh tests/run.sh`，可用 `NVIM_BIN` 指定 Neovim。测试使用临时仓库、隔离的 XDG 路径和 `-u NONE`，打印测试目录供复查。
