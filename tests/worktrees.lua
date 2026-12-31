local api,fn=vim.api,vim.fn
if vim.env.GR_PLUGIN then
  vim.opt.rtp:prepend(vim.env.GR_PLUGIN)
  vim.g.mapleader=' '
end
local reader=require('git-reader')
local session=require('git-reader.session')
local trees=require('git-reader.worktrees')
local git=require('git-reader.git')
local ui=require('git-reader.ui')
local last=''
local function press(s)
  api.nvim_feedkeys(api.nvim_replace_termcodes(s,true,false,true),'xt',false)
end
local function wait(test,why)
  assert(vim.wait(7500,test,15),why..' '..fn.getline(1)..' '..last)
end
local function page(kind)
  local p
  wait(function()
    p=session.current(session.get())
    return p and p.kind==kind and not p.job
  end,kind)
  return p
end
local function pick(menu,id)
  for i,item in ipairs(menu.results) do
    if item.tree==id then ui.cursor(menu,i);return item end
  end
  error('Missing '..id..' in '..vim.inspect(menu.results))
end
local function test()
  vim.o.columns=145
  vim.o.lines=38
  reader.setup({worktree={max_active=1,max_cached=2}})
  local root=vim.env.GR_REPO
  local old=git.resolve(root,'HEAD~')
  local newest=git.resolve(root,'HEAD')
  local base=git.resolve(root,'HEAD~2')
  -- A user's own detached worktree is outside Git Reader's namespace.
  local manual=vim.env.XDG_CACHE_HOME..'/manual checkout'
  git.read(root,{'worktree','add','--quiet','--detach',manual,base})
  local origin=api.nvim_get_current_buf()
  local warn=ui.notify
  ui.notify=function(msg) last=tostring(msg);print(last) end
  vim.cmd('GitReaderWorktrees')
  assert(#page('Worktrees').items==0)
  press('q')
  assert(api.nvim_get_current_buf()==origin)
  press('<Space>fvh')
  local home=page('Commit List')
  local r=home.repo
  press('j<CR>')
  page('Commit')
  assert(fn.search('^+new line','cw')>0)
  press('s')
  local a=page('Source')
  assert(a.id==old and fn.line('.')==2)
  local bar=vim.wo.winbar
  assert(bar:find('Worktree') and bar:find('2025-07-02',1,true) and bar:find('Active 1/1',1,true),bar)
  assert(bar:find('b file.txt',1,true) and bar:find('Space fvgh Help',1,true))
  press('<Space>fvgh')
  local help=table.concat(api.nvim_buf_get_lines(0,0,-1,false),'\n')
  assert(help:find('Close worktree tab') and help:find('Prefix  Space fv'),help)
  press('q')
  vim.cmd('edit 中文.md')
  assert(vim.wo.winbar:find('中文.md',1,true),vim.wo.winbar)
  vim.cmd('edit b\\ file.txt')
  fn.cursor(2,1)
  local buf=a.buf
  local inv=trees.inventory(r)
  assert(#inv.items==1 and inv.active==1 and inv.by_id[old].state=='Active')
  local clone=vim.env.XDG_CACHE_HOME..'/second repo'
  git.read(root,{'clone','--quiet','--local',root,clone})
  local _,clone_key=git.repo(clone)
  local second={root=clone,key=clone_key}
  local other_inv=trees.inventory(second)
  assert(#other_inv.items==0 and other_inv.active==1)
  local opened,err=pcall(trees.acquire,second,old,function() error('unexpected tab') end,true)
  assert(not opened and err:find('Active limit'))
  press('<Space>fvgb')
  page('Commit')
  press('s')
  assert(page('Source').tab==a.tab)
  press('<Space>fvgH')
  assert(page('Commit List')==home)
  press('ggs')
  assert(last:find('Active limit') and page('Commit List')==home and not r.pending)
  assert(#trees.inventory(r).items==1)
  -- Agent-only checkout is Cached and does not need a Source slot.
  local agent_path
  -- Changing cache location keeps the old checkout in the same quota.
  local external=vim.env.XDG_CACHE_HOME..'/new cache'
  reader.setup({worktree={max_active=1,max_cached=2},worktree_dir=external})
  trees.acquire(r,newest,function(path,err) assert(not err,err);agent_path=path end)
  assert(not pcall(trees.acquire,r,base,function() error('overbooked') end))
  wait(function() return agent_path end,'agent')
  assert(vim.startswith(agent_path,vim.uv.fs_realpath(external)..'/'))
  assert(trees.inventory(r).active==1)
  local ok=pcall(trees.acquire,r,base,function() error('unexpected creation') end)
  assert(not ok and #trees.inventory(r).items==2)
  press('H')
  local history=page('History')
  assert(history.title:find('Active 1/1  Cached 2/2',1,true),history.title)
  assert(pick(history,old).text:find('Active'))
  api.nvim_buf_set_lines(buf,0,1,false,{'unsaved'})
  press('x')
  assert(last:find('Save or discard') and api.nvim_tabpage_is_valid(a.tab))
  api.nvim_buf_set_lines(buf,0,1,false,{'first'})
  vim.bo[buf].modified=false
  press('x')
  assert(not api.nvim_tabpage_is_valid(a.tab))
  assert(pick(history,old).text:find('Cached'))
  press('<CR>')
  local reloaded=page('Source')
  assert(reloaded.id==old and fn.line('.')==2 and r.index==3 and #r.stack==3)
  press('<Space>fvW')
  local menu=page('Worktrees')
  assert(pick(menu,old).text:find('Cached')==nil)
  press('x')
  assert(pick(menu,old).text:find('Cached'))
  -- Closing the manager does not recreate the tab just released.
  press('q')
  page('Commit')
  assert(trees.inventory(r).active==0)
  press('gB')
  page('Source')
  press('<Space>fvW')
  menu=page('Worktrees')
  pick(menu,old)
  press('xqgH')
  page('Commit List')
  press('ggjjs')
  assert(last:find('Cache limit') and not r.pending and page('Commit List')==home,last)
  press('W')
  menu=page('Worktrees')
  assert(#menu.items==2)
  pick(menu,newest)
  press('<CR>')
  local other=page('Source')
  assert(other.id==newest and other.root==agent_path)
  press('<Space>fvW')
  menu=page('Worktrees')
  pick(menu,newest)
  local confirm=fn.confirm
  fn.confirm=function(_,_,default) assert(default==1);return 1 end
  press('X')
  assert(api.nvim_tabpage_is_valid(other.tab))
  fn.confirm=function() return 2 end
  local function blocked(file,message)
    assert(fn.writefile({'local'},file)==0)
    press('X')
    assert(last:find(message) and api.nvim_tabpage_is_valid(other.tab),last)
  end
  git.read(root,{'worktree','lock',other.root})
  press('X')
  assert(last:find('locked') and api.nvim_tabpage_is_valid(other.tab))
  git.read(root,{'worktree','unlock',other.root})
  local exclude=root..'/.git/info/exclude'
  assert(fn.writefile({'/ignored-file'},exclude,'a')==0)
  blocked(other.root..'/ignored-file','ignored')
  assert(fn.delete(other.root..'/ignored-file')==0)
  blocked(other.root..'/untracked','untracked')
  assert(fn.delete(other.root..'/untracked')==0)
  blocked(other.root..'/another','modified')
  assert(fn.writefile({'hello'},other.root..'/another')==0)
  vim.b.git_reader_agent_root=other.root
  press('X')
  assert(last:find('Agent') and api.nvim_tabpage_is_valid(other.tab))
  vim.b.git_reader_agent_root=nil
  press('X')
  assert(not vim.uv.fs_stat(other.root) and #menu.items==1,last)
  press('H')
  history=page('History')
  assert(pick(history,newest).text:find('Released'))
  press('<CR>')
  assert(page('Source').id==newest and vim.uv.fs_stat(other.root))
  press('<Space>fvH')
  history=page('History')
  pick(history,newest)
  press('Xq')
  fn.confirm=confirm
  assert(page('Commit List')==home)
  press('ggjjs')
  assert(page('Source').id==base)
  press('<Space>fvq')
  assert(api.nvim_get_current_buf()==origin)
  vim.cmd('GitReaderWorktrees')
  menu=page('Worktrees')
  assert(#menu.items==2 and pick(menu,base).text:find('Cached'))
  assert(trees.inventory(r).active==0)
  pick(menu,base)
  press('<CR>')
  assert(page('Source').id==base)
  press('<Space>fvgb')
  assert(api.nvim_get_current_buf()==origin)
  -- Forking after Back drops the visit but leaves its tab owned by the
  -- session. Quit checks even a hidden edit there before closing either tab.
  reader.setup({worktree={max_active=3,max_cached=2},worktree_dir=external})
  press('<Space>fvh')
  home=page('Commit List')
  r=home.repo
  press('j<CR>')
  page('Commit')
  assert(fn.search('^+new line','cw')>0)
  press('s')
  local first=page('Source')
  local edited=first.buf
  press('<Space>fvx')
  assert(page('Commit').repo==r and not api.nvim_tabpage_is_valid(first.tab))
  assert(#r.stack==3 and trees.inventory(r).by_id[old].state=='Cached')
  press('gB')
  first=page('Source')
  assert(first.id==old and fn.line('.')==2)
  edited=first.buf
  vim.cmd('edit 中文.md')
  press('<Space>fvgH')
  page('Commit List')
  press('ggjjs')
  local second=page('Source')
  assert(second.id==base and trees.inventory(r).active==2)
  assert(vim.wo.winbar:find('Active 2/3',1,true),vim.wo.winbar)
  api.nvim_buf_set_lines(edited,0,1,false,{'unsaved'})
  last=''
  press('<Space>fvq')
  assert(last:find('Save or discard') and api.nvim_get_current_tabpage()==second.tab,last)
  assert(api.nvim_tabpage_is_valid(first.tab) and trees.inventory(r).active==2)
  api.nvim_buf_set_lines(edited,0,1,false,{'first'})
  vim.bo[edited].modified=false
  local registry=git.read(root,{'worktree','list'})
  -- A second reader can temporarily borrow the existing tab.
  api.nvim_set_current_tabpage(r.origin.tab)
  vim.cmd('GitReaderWorktrees')
  menu=page('Worktrees')
  pick(menu,base)
  press('<CR>')
  assert(page('Source').tab==second.tab)
  press('<Space>fvq')
  assert(api.nvim_get_current_buf()==origin and trees.inventory(r).active==2)
  api.nvim_set_current_tabpage(second.tab)
  assert(session.get()==r)
  api.nvim_set_current_tabpage(first.tab)
  press('<Space>fvq')
  assert(api.nvim_get_current_buf()==origin)
  assert(not api.nvim_tabpage_is_valid(first.tab) and not api.nvim_tabpage_is_valid(second.tab))
  assert(git.read(root,{'worktree','list'})==registry and trees.inventory(r).active==0)
  print('PASS worktree header, help, close/back, ownership, all-or-nothing quit and cache retention')
  assert(git.resolve(manual,'HEAD')==base)
  ui.notify=warn
  print('PASS active/cache limits, reuse, history restoration, x/X, dirty files, Agent pin and manager')
end
local ok,err=xpcall(test,debug.traceback)
if not ok then print(err);vim.cmd('cquit 1') end
vim.cmd('qa!')
