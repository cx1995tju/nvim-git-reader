local api, fn = vim.api, vim.fn
local ui = require('git-reader.ui')
local trees = require('git-reader.worktrees')
local M = {}
local codex = {'codex', '--sandbox', 'read-only', '--', '{prompt}'}

function M.configure(opts)
  M.name = opts.agent or 'codex'
  M.command = (opts.agents or {})[M.name] or (M.name == 'codex' and codex or nil)
end

local function argv_for(p,prompt)
  local cmd = p.command
  assert(type(cmd)=='table' and type(cmd[1])=='string', '未配置 Agent 命令 '..p.agent)
  assert(fn.executable(cmd[1])==1, '找不到 '..cmd[1]..'，按 Y 复制草稿')
  local argv, found = {}, false
  for i,arg in ipairs(cmd) do
    assert(type(arg)=='string', 'Agent 命令必须是字符串数组')
    if arg=='{prompt}' then
      assert(i>1 and not found, 'Agent 命令只允许一个 {prompt} 参数')
      found=true
      arg=prompt
    end
    argv[i]=arg
  end
  assert(found, 'Agent 命令缺少独立的 {prompt} 参数')
  return argv
end

local function bar(p, status)
  p.detail=status
  ui.bar(p)
end

-- One interactive terminal per draft. Refocusing a live session never resends.
local function launch(p, root, argv)
  vim.cmd('tabnew')
  local b=api.nvim_get_current_buf()
  local function back()
    if ui.visible(p) then api.nvim_set_current_win(p.win) else vim.cmd('tabprevious') end
  end
  local opts={cwd=root,on_exit=vim.schedule_wrap(function(_,code)
    if p.terminal~=b then return end
    if api.nvim_buf_is_valid(b) then vim.b[b].git_reader_agent_root=nil end
    p.terminal=nil
    bar(p,'Exited '..code..' · C Send again')
  end)}
  local ok,job=pcall(function()
    vim.cmd('tcd '..fn.fnameescape(root))
    if fn.has('nvim-0.11')==1 then
      opts.term=true
      return fn.jobstart(argv,opts)
    end
    return fn.termopen(argv,opts)
  end)
  if not ok or job<=0 then
    if api.nvim_get_current_buf()==b then vim.cmd('tabclose') end
    error('Agent 启动失败，请检查命令和草稿长度',0)
  end
  p.terminal=b
  vim.b[b].git_reader_agent_root=root
  -- Keep the multiline prompt out of the buffer name and tab list.
  api.nvim_buf_set_name(b,('git-reader://agent/%d/%s'):format(b,p.agent))
  vim.bo[b].buflisted=false
  vim.wo.number=false
  vim.wo.relativenumber=false
  vim.wo.winbar='%#Title# '..p.agent:gsub('%%','%%%%')..'  '..p.id:sub(1,10)..
    ' %* %= b Back to draft '
  vim.keymap.set('n','b',back,{buffer=b,desc='Return to Git Reader draft'})
  bar(p,'C Resume chat')
  vim.cmd.startinsert()
end

function M.open(p)
  if not p.ready then return ui.notify('草稿尚未就绪') end
  if p.starting then return ui.notify('正在准备源码') end
  if p.terminal and api.nvim_buf_is_valid(p.terminal) then
    local w=fn.win_findbuf(p.terminal)[1]
    if w then api.nvim_set_current_win(w)
    else vim.cmd('tab sbuffer '..p.terminal) end
    vim.cmd.startinsert()
    return
  end
  if p.agent=='gp' then
    if fn.exists(':GpChatNew')~=2 then return ui.notify('未加载 gp.nvim，按 Y 复制') end
    vim.cmd('1,$GpChatNew vsplit')
    return
  end
  local prompt=table.concat(api.nvim_buf_get_lines(p.buf,0,-1,false),'\n')
  assert(prompt:find('%S'),'草稿为空')
  local argv=argv_for(p,prompt)
  local tick=api.nvim_buf_get_changedtick(p.buf)
  p.starting=true
  bar(p,'正在准备源码…')
  local ok,err=pcall(trees.acquire,p.repo,p.id,ui.safe(function(root,failure)
    p.starting=nil
    bar(p,'Not sent')
    if failure then error(failure,0) end
    if not ui.visible(p) or api.nvim_get_current_win()~=p.win or
        api.nvim_buf_get_changedtick(p.buf)~=tick or vim.fn.mode():sub(1,1)=='i' then
      return ui.notify('草稿或窗口已切换，未发送。回到草稿按 C 重试')
    end
    launch(p,root,argv)
  end))
  if not ok then
    p.starting=nil
    bar(p,'Not sent')
    error(err,0)
  end
end

return M
