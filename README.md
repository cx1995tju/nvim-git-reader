# git-reader.nvim

在 Neovim 里连续阅读 Git 历史。核心依赖 Neovim 0.10+ 和 Git。AI 对话默认用 Codex CLI，也可以换成其他 CLI 或 gp.nvim。

## Quickstart

在 Git Reader 页面按 `gh` 查看快捷键，再按 `?` 打开 [Quickstart](doc/git-reader.txt)。也可以直接执行 `:help git-reader-quickstart`。

1. 在仓库内按 `<leader>fvv`，输入 `/fix`，按 `Esc` 保留筛选。
2. `Enter` 读 diff，`i` 查看完整 SHA、parent、时间和原始提交说明。再按 `i` 收起。在改动行按 `Enter` 读对应文件。删除行进入 parent，新增行进入当前提交。
3. `b` 回原 hunk，`J/K` 继续读筛选结果。任一专用页面按 `gh` 看当前快捷键。
4. 历史文件按原文件名设置 `filetype`，支持依赖 FileType 的插件。需要真实路径时按 `s` 或执行 `:GitReaderSource`。等顶部显示 `Source <SHA>` 再用文件搜索、Neo-tree 或 Git blame。按 `<leader>fvb` 回原位置。

首次进入完整源码时才需检出文件。用 `:GitReaderSource Neotree` 或 `:GitReaderSource LeaderfFile` 可以等切换完成后自动打开对应工具。切换保留文件和光标位置。同一版本的其他文件直接在这个 Tab 中打开，无需再次切换。

### 从文件追踪历史

| 入口 | 右侧 Preview 和 Enter 打开的内容 |
| --- | --- |
| `<leader>fvh` | 当前文件的 diff，跟随 Git 识别出的重命名 |
| `<leader>fvl` | 当前行或选区涉及的 hunk。按 `F` 向后查修改或删除候选 |
| `<leader>fvv` | 整个提交 |

前两个入口保留提交说明和变更文件总数。在详情页按 `Tab` 展开完整提交，光标跟到同一处改动。再按一次回到原位置。`J/K` 继续按筛选结果逐条聚焦，`d` 仍列出全部变更文件。按 `m` 批注或 `a` 生成 AI 草稿时会保留当前文件或 hunk 的上下文。列表、Preview 和 Commit 按 `R` 看阅读路径。

列表与 Preview 使用原生左右分屏，`p` 开关预览。左侧历史列表按 `Enter` 读提交。右侧在文件名或 diff 行按 `Enter` 直接读文件，删除行进入父版本。`b` 回到刚才的预览行。宽度至少 100 列时自动显示预览，55–99 列时可手动开启。

### 页面快捷键

| 操作 | Git Reader 局部键 | 前缀键 |
| --- | --- | --- |
| 开关阅读路径 | 所有只读页面 `R` | `<leader>fvj`，Worktree 和草稿也可用 |
| 文件历史、行演进 | Commit 和 File 中 `H`、`L` | `<leader>fvh`、`<leader>fvl` |
| 本次变更、该版本全部文件 | 历史列表、Commit 和 File 中 `d`、`f` | `<leader>fvd`、`<leader>fvf` |
| 当前提交批注、全部批注 | `M`、`N` | `<leader>fvM` 查全部批注 |

按 `gh` 查看当前页面的局部键。前缀键可由本机配置按页面限定。

### 只读 File

在 diff 行按 `Enter` 后，用 `s` 进入 Worktree，`b` 返回。文件名是唯一的虚拟路径，不会写出历史文件。跨文件链接、索引等需要磁盘文件的功能请在 Worktree 使用。

详见 [Keymaps](doc/git-reader.txt) 或 `:help git-reader`。用 `:GitReader branch` 指定起点。

### 批注

- `m` 写批注，`Enter` 保存，`Esc` 取消。History 行尾显示数量，能定位的 diff 或文件行显示最新摘要。同一行多条批注合并计数，复制代码时不包含这些标记。
- `M` 查当前提交，`N` 查全仓库。按 `/` 筛选，`Enter` 回到原位置，`e` 编辑原始 Markdown，保留首行定位信息。
- 在 Notes 按 `dd`，确认后永久删除选中的本地 Markdown 批注文件。默认取消。删除后保留筛选，返回时同步更新批注计数和行尾摘要。
- 每次阅读会话首次使用时建立内存索引。本次新增的批注立即可见。其他进程修改后，在 History 按 `N` 重新读取。原有前缀快捷键继续可用。

## Setup

将仓库放在 `stdpath('config')/local/git-reader.nvim`，在 Neovim 配置中加载。使用插件管理器时可省略 runtimepath 设置。

```lua
vim.opt.rtp:prepend(vim.fn.stdpath('config') .. '/local/git-reader.nvim')
require('git-reader').setup({
  prefix = '<leader>fv',
  agent = 'codex',
  agents = {
    -- 示例：安装对应 CLI 后，将 agent 改成 'claude'
    claude = { 'claude', '{prompt}' },
  },
})
```

## AI

1. 在 Commit 按 `a`，在文件或选区按 `<leader>fva`。草稿包含选区、版本、最多 8 条行历史和提交差异节选。编辑问题，检查要发送的内容。`Y` 可以只复制全文。
2. 在草稿的 Normal 模式按 `C`，在新 Tab 的交互终端启动 Agent 并传入完整草稿。首次可能需要登录或确认工作目录。默认用 `codex --sandbox read-only -- {prompt}`。
3. 终端内按 `Ctrl-\ Ctrl-N` 后按 `b` 回到草稿。对话运行中再按 `C` 只切回原终端。退出 Agent 后按 `C` 会重新启动并发送。

CLI 的工作目录为研究提交的 detached worktree。直接在 diff 删除行提问时，工作目录是这次变更后的版本，草稿同时给出删除前的选区版本。进入旧文件后再提问则使用旧版本。

设置 `agent = 'gp'` 可恢复 gp.nvim 草稿交接，无需 Worktree。自定义 CLI 使用字符串数组，仅允许一个独立的 `{prompt}` 参数。草稿作为命令行参数直接传递，不经过 shell，可能出现在本机进程列表中。其他 CLI 的权限由自身参数和配置决定。

## Behavior

- History 异步加载前 200 条，停留时继续加载到 2,000 条。`L` 再加载 5,000 条。模糊匹配覆盖已加载的 SHA、标题、作者。已知 SHA 可用 `G` 直接打开。
- 行历史基于 Git 版本的行号。工作区有未提交的增删行时，先打开对应历史预览核对行号。向后追踪以 reverse blame 给出候选，需读 patch 核实。
- 预览不改当前分支。完整源码使用独立 Tab 和 detached worktree，默认保留以便复用。复用前检查仓库、HEAD 和本地修改。未保存的编辑、LSP 与索引仍由 Neovim 和各插件管理。
- Worktree 默认在 `stdpath('cache')/git-reader`。若仓库存在仅大小写不同的路径，可把 `setup` 的 `worktree_dir` 设为区分大小写的卷上的绝对目录，或传入接收仓库根路径的函数，返回目录或 nil。旧缓存保留并优先于重新检出。
- 只读预览中用 `<leader>fvf` 搜索该版本全部文件。LeaderF 和 Neo-tree 读取磁盘目录，需要先按 `<leader>fvs` 进入对应版本。
- 批注按本地仓库存储。生成草稿不启动 Agent。

## Test

在本目录执行 `sh tests/run.sh`，可用 `NVIM_BIN` 指定 Neovim。测试使用临时仓库、隔离的 XDG 路径和 `-u NONE`，打印测试目录供复查。
