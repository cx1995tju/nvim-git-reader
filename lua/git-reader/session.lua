local api, fn = vim.api, vim.fn
local git = require('git-reader.git')
local ui = require('git-reader.ui')
local blame = require('git-reader.blame')
local keymaps = require('git-reader.keymaps')
local M = {}
local trees = require('git-reader.worktrees')
local sessions = {}
local function tab() return api.nvim_get_current_tabpage() end
local function win() return api.nvim_get_current_win() end

local function active(r) return r.history or r.stack[r.index] end

local function snapshot(kind)
  return { kind=kind, tab=tab(), win=win(), buf=api.nvim_get_current_buf(), view=fn.winsaveview() }
end

function M.get()
  local state=sessions[tab()]
  local page=state and active(state)
  if page and page.pwin==win() and ui.visible(page) then
    -- Global Git Reader commands act on the selection in the left pane.
    if page.preview_ready then
      page.return_preview={item=page.preview_item,view=fn.winsaveview()}
    end
    api.nvim_set_current_win(page.win)
  end
  if state and M.current(state) then return state end
  local name=api.nvim_buf_get_name(0)
  local path=vim.bo.buftype=='' and name~='' and vim.fs.dirname(name) or fn.getcwd()
  local root,key=git.repo(path)
  local tip=git.resolve(root,'HEAD')
  local ref=git.read(root,{'symbolic-ref','--short','-q','HEAD'},true) or tip:sub(1,10)
  return { root=root,key=key,ref=ref,tip=tip,dates={},stack={},index=0,origin=snapshot('Origin') }
end

function M.current(r)
  local p=active(r)
  if p and p.tab==tab() and (p.kind=='Source' or p.buf==api.nvim_get_current_buf()) then return p end
  return nil
end

-- The original editing tab stays open while reading. Only resume a session
-- started from this tab and buffer, never one for another checkout.
function M.resume_history()
  local current=sessions[tab()]
  if current and (M.current(current) or (active(current) or {}).pwin==win()) then return M.get() end
  local selected,latest
  for _,r in pairs(sessions) do
    local p=active(r)
    if p and (r==current or (r.origin.tab==tab() and r.origin.buf==api.nvim_get_current_buf()))
        and ui.visible(p) and (not latest or p.tab>latest.tab) then
      selected,latest=r,p
    end
  end
  if latest then
    api.nvim_set_current_win(latest.win)
    return selected,true
  end
end

local function save(r)
  local p=M.current(r)
  if not p then return end
  if not p.return_preview and p.preview_ready and p.pwin and api.nvim_win_is_valid(p.pwin) then
    p.return_preview={item=p.preview_item,view=api.nvim_win_call(p.pwin,fn.winsaveview),focus=false}
  end
  blame.hide(p)
  ui.hide_preview(p)
  p.view=fn.winsaveview()
  p.win,p.buf=win(),api.nvim_get_current_buf()
  if p.kind=='Source' then
    local path=M.context(r,p).path
    if path then p.path=path end
  end
end

local function show(r,p)
  if p.kind=='Source' or p.kind=='Origin' then
    assert(api.nvim_tabpage_is_valid(p.tab),'原 Tab 已关闭')
    if p.kind=='Source' then
      sessions[p.tab]=r
      vim.t[p.tab].git_reader_commit=p.id
    end
    api.nvim_set_current_tabpage(p.tab)
    if api.nvim_win_is_valid(p.win) then api.nvim_set_current_win(p.win) end
    if p.kind=='Source' and api.nvim_get_current_buf()~=p.buf and api.nvim_buf_is_valid(p.buf)
        and vim.bo.buftype=='' and not vim.bo.modified then
      api.nvim_win_set_buf(0,p.buf)
    end
    if api.nvim_get_current_buf()==p.buf then fn.winrestview(p.view or {}) end
    return
  end
  if not r.reader or not api.nvim_win_is_valid(r.reader) then
    vim.cmd('keepjumps tabnew')
    r.reader=win()
    sessions[tab()]=r
  end
  api.nvim_set_current_win(r.reader)
  p.tab,p.win=tab(),win()
  vim.cmd('keepjumps keepalt hide buffer '..p.buf)
  ui.style(p)
  if p.view then fn.winrestview(p.view) end
  if p.pending_future then
    ui.timeline(p,p.pending_future)
    p.pending_future=nil
  end
  if p.pending_items then
    ui.add(p,p.pending_items,true)
    p.pending_items=nil
  end
  ui.preview(p)
  if p.blame then blame.show(p) end
end

local function hide_reader(r)
  if r.reader and api.nvim_win_is_valid(r.reader) then
    local b=api.nvim_win_get_buf(r.reader)
    if vim.b[b].git_reader then api.nvim_win_close(r.reader,false) end
  end
  r.reader=nil
end

local function retire(p)
  if p.kind=='Source' then return end
  blame.hide(p)
  ui.hide_preview(p)
  if p.job and p.kind~='Worktree' then pcall(p.job.kill,p.job,15) end
  if api.nvim_buf_is_valid(p.buf) and not vim.bo[p.buf].modified then
    api.nvim_buf_delete(p.buf,{force=false})
  end
end

-- Keep both directions alive. Opening new content after going back forks
-- the trail. Looking at History, choosing a row, or going Home never does.
local function append(r,p)
  for i=#r.stack,r.index+1,-1 do
    if r.stack[i]==r.home then r.home=nil end
    retire(table.remove(r.stack))
  end
  r.index=r.index+1
  r.stack[r.index]=p
end

function M.push(r,p)
  local overlay=r.history
  if not overlay then save(r) end
  r.history=nil
  p.buf=ui.scratch(p.kind)
  p.title=p.title or p.kind
  p.repo=r
  if p.kind=='History' or p.kind=='Worktrees' then
    r.history=p
  else
    append(r,p)
  end
  show(r,p)
  if overlay then retire(overlay) end
  return p
end

function M.go(r,idx)
  local target=idx==0 and r.origin or r.stack[idx]
  if not target or (idx==r.index and not r.history) then return end
  local close_owned
  if idx==0 then
    assert(api.nvim_tabpage_is_valid(r.origin.tab),'Original editing tab is closed')
    close_owned=trees.prepare_exit(r)
  end
  if target.kind=='Source' and not api.nvim_tabpage_is_valid(target.tab) then
    return M.source(r,{id=target.id,path=target.path},nil,idx)
  end
  local overlay=r.history
  if not overlay then save(r) end
  r.history=nil
  r.index=idx
  show(r,target)
  require('git-reader.notes').refresh(target)
  if target.kind=='Origin' or target.kind=='Source' then hide_reader(r) end
  if overlay then retire(overlay) end
  if close_owned then
    close_owned()
    for i=#r.stack,1,-1 do retire(table.remove(r.stack)) end
    for t,state in pairs(sessions) do
      if state==r then
        local borrowed=trees.for_tab(t)
        sessions[t]=borrowed and borrowed.owner
      end
    end
  end
end

-- Closing a manager should not reopen the very tab the user just released.
function M.close_menu(r)
  local idx=r.index
  while idx>0 and r.stack[idx].kind=='Source' and not api.nvim_tabpage_is_valid(r.stack[idx].tab) do
    idx=idx-1
  end
  -- A session started from :GitReaderSource can start with a worktree.
  -- If it was closed, keep any later visits reachable instead of quitting.
  if idx==0 then
    for i,p in ipairs(r.stack) do
      if p.kind~='Source' or api.nvim_tabpage_is_valid(p.tab) then return M.go(r,i) end
    end
  end
  return M.go(r,idx)
end

-- A native tab switch may select a checkout whose visit is no longer
-- the current one (or was dropped from the forward history).
function M.source_exit(quit)
  local r,item=sessions[tab()],trees.for_tab(tab())
  assert(r and item,'No active worktree')
  if quit then return M.go(r,0) end
  local current=M.current(r)
  if current then save(r) end
  trees.release(r,item.id,false)
  if not current then return show(r,active(r)) end
  return M.close_menu(r)
end

function M.back(r)
  if r.history then return M.close_menu(r) end
  if r.index>1 then return M.go(r,r.index-1) end
end

function M.home(r)
  for i,p in ipairs(r.stack) do
    if p==r.home then
      -- Home always focuses the list. Back can restore focus in Preview.
      if p.return_preview then p.return_preview.focus=false end
      return M.go(r,i)
    end
  end
  if r.index>0 then M.go(r,1) end
end

function M.position(model,row)
  local at=model.locations[row] or (model.focus and model.locations[model.row]) or {}
  local patch_line
  if not model.focus and model.offset and row>model.offset and model.parent==model.parents[1] then
    patch_line=row-model.offset
  end
  return {id=at.id or model.id,path=at.path,line=at.line,commit=model.id,offset=row,patch_line=patch_line,
    parent=model.parent,focus=model.focus,model=model.focus and model}
end

function M.context(r,p)
  local row=fn.line('.')
  if p and p.kind=='Commit' then
    return M.position(p.model or p,row)
  elseif p and p.kind=='File' then
    return {id=p.id,path=p.path,line=row}
  elseif p and p.results then
    local item=ui.item(p)
    if item and item.anchor then return item.anchor end
    if item and item.focus then
      if p.preview_model and p.preview_item==item then
        return M.position(p.preview_model,p.preview_model.row)
      end
      local focus=item.focus
      local target=focus.ranges and focus.ranges[1]
      local old=focus.deleted or (target and target.side=='parent')
      local parent=focus.parent or (old and git.resolve(r.root,item.id..'^') or nil)
      return {id=old and parent or item.id,commit=item.id,parent=parent,focus=focus,
        path=old and focus.old or focus.path,line=target and target.line or 1}
    end
    if item then return {id=item.id or r.tip,path=item.path,line=item.line} end
    error('没有选中条目',0)
  elseif p and p.ctx then return p.ctx end

  local name=api.nvim_buf_get_name(0)
  local root=p and p.root or r.root
  local id=p and p.id or r.tip
  local file=vim.uv.fs_realpath(name) or name
  local base=vim.uv.fs_realpath(root) or root
  if not vim.startswith(file,base..'/') then return {id=id} end
  return {id=id,path=file:sub(#base+2),line=row}
end

function M.load_date(r,id,refresh)
  if r.dates[id] then return end
  git.job(r.root,{'show','-s','--no-show-signature','--format=%cs',id,'--'},function(out,err)
    if err then return end
    r.dates[id]=vim.trim(out)
    refresh()
  end)
end

-- A worktree tab may contain several file windows and a plugin sidebar.
-- Repaint from cached metadata only, never run Git on a buffer switch.
local function worktree_bars(t)
  local item=trees.for_tab(t)
  if not item then return end
  local prefix=item.root..'/'
  local used,limit=trees.count()
  for _,w in ipairs(api.nvim_tabpage_list_wins(t)) do
    local buf=api.nvim_win_get_buf(w)
    local name=api.nvim_buf_get_name(buf)
    local path=name=='' and '.' or (vim.startswith(name,prefix) and name:sub(#prefix+1))
    local previous=vim.w[w].git_reader_bar
    if path and vim.bo[buf].buftype=='' and api.nvim_win_get_config(w).relative=='' then
      local bar=ui.file_bar({win=w,repo=item.owner,id=item.id,path=path},used,limit)
      if vim.wo[w].winbar~=bar then vim.wo[w].winbar=bar end
      vim.w[w].git_reader_bar=bar
    elseif previous and vim.wo[w].winbar==previous then
      vim.wo[w].winbar=''
      vim.w[w].git_reader_bar=nil
    end
  end
end

-- Worktrees are immutable by convention, never reset or automatically deleted.
function M.source(r,ctx,after,restore)
  local current=M.current(r)
  assert(ctx.id and ctx.id:match('^%x+$'),'无效的版本')
  if ctx.path then
    assert(not ctx.path:match('^/') and not ('/'..ctx.path..'/'):find('/../',1,true),'非法路径')
  end
  if not restore and current and current.kind=='Source' and current.id==ctx.id and vim.bo.buftype=='' then
    if after then after() end
    return
  end
  local origin,buf=win(),api.nvim_get_current_buf()
  if r.pending then ui.notify('正在准备源码，稍后可再次进入'); return end
  local function pending(value)
    r.pending=value
    if current and current.kind~='Source' then
      current.preparing=value and ctx.id:sub(1,10) or nil
      ui.bar(current)
    end
  end
  pending(true)
  local ok,err=pcall(trees.acquire,r,ctx.id,ui.safe(function(root,failure)
    pending(nil)
    if failure then error(failure,0) end
    if win()~=origin or api.nvim_get_current_buf()~=buf or M.current(r)~=current then return end
    local view=restore and r.stack[restore].view or (current and current.kind=='File' and fn.winsaveview())
    local path=ctx.path and (root..'/'..ctx.path)
    if path then
      local real=vim.uv.fs_realpath(path)
      assert(real and vim.startswith(real,vim.uv.fs_realpath(root)..'/') and fn.filereadable(path)==1,
        '文件不存在或指向仓库外部')
    end
    local overlay=r.history
    if not overlay then save(r) end
    local target=trees.tab(r,ctx.id)
    if target then
      api.nvim_set_current_tabpage(target)
      if path then
        local fallback
        for _,w in ipairs(api.nvim_tabpage_list_wins(target)) do
          local b=api.nvim_win_get_buf(w)
          if vim.bo[b].buftype=='' then
            fallback=fallback or w
            if api.nvim_buf_get_name(b)==path then fallback=w; break end
          end
        end
        if fallback then api.nvim_set_current_win(fallback) else vim.cmd('keepjumps new') end
      end
    else
      vim.cmd('keepjumps tabnew')
      trees.attach(r,ctx.id,tab(),root)
    end
    sessions[tab()]=r
    vim.cmd('tcd '..fn.fnameescape(root))
    if path then
      if api.nvim_buf_get_name(0)~=path then
        vim.cmd('keepjumps keepalt hide edit '..fn.fnameescape(path))
      end
      if view then fn.winrestview(view)
      else
        fn.cursor(ctx.line or 1,1)
        vim.cmd('normal! zz')
      end
    end
    local page=snapshot('Source')
    page.id,page.root,page.path=ctx.id,root,ctx.path
    page.title='Worktree  '..ctx.id:sub(1,10)
    vim.t.git_reader_commit=ctx.id
    keymaps.refresh()
    worktree_bars(page.tab)
    M.load_date(r,ctx.id,function() worktree_bars(page.tab) end)
    r.history=nil
    hide_reader(r)
    if overlay then retire(overlay) end
    if restore then
      r.stack[restore],r.index=page,restore
    elseif current and current.kind=='File' then
      -- A preview upgraded to its real file occupies one navigation step.
      table.remove(r.stack,r.index)
      r.index=r.index-1
      retire(current)
    end
    if not restore then append(r,page) end
    if after then after()
    elseif not path then vim.notify('Git Reader · '..page.title..'  使用 <leader>ff 查找文件') end
  end),true)
  if not ok then pending(nil); error(err,0) end
end

function M.attach()
  local group=api.nvim_create_augroup('GitReaderSessions',{clear=true})
  api.nvim_create_autocmd({'WinResized','VimResized','TabEnter'},{group=group,callback=function()
    local r=sessions[tab()]
    local p=r and active(r)
    if p and p.kind=='File' then ui.bar(p) end
  end})
  api.nvim_create_autocmd({'TabEnter','BufWinEnter','BufEnter','WinResized','VimResized'},{
    group=group,callback=function()
      if vim.t.git_reader_commit then worktree_bars(tab()) end
    end,
  })
  api.nvim_create_autocmd('TabClosed',{group=group,callback=function()
    vim.schedule(function()
      trees.count()
      for t in pairs(sessions) do
        if not api.nvim_tabpage_is_valid(t) then sessions[t]=nil end
      end
    end)
  end})
end

return M
