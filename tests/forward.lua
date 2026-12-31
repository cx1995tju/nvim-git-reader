vim.opt.rtp:prepend(vim.env.GR_PLUGIN)
vim.o.columns=152
vim.o.lines=38
vim.g.mapleader=' '
local api,fn=vim.api,vim.fn
local session=require('git-reader.session')
local ui=require('git-reader.ui')
local git=require('git-reader.git')
local root=vim.env.GR_REPO
local function resolve(ref) return git.resolve(root,ref) end
local function press(s)
  api.nvim_feedkeys(api.nvim_replace_termcodes(s,true,false,true),'xt',false)
end
local function page(kind)
  local p
  assert(vim.wait(6000,function()
    p=session.current(session.get())
    return p and p.kind==kind and not p.job
  end,10),kind..' '..fn.getline(1))
  return p
end
local function ready(p)
  assert(vim.wait(3000,function() return p.preview_ready and p.preview_item==ui.item(p) end,10))
end
local function test()
  require('git-reader').setup()
  local c,d,e,h=resolve('C'),resolve('feature~'),resolve('feature'),resolve('main')
  local registry=git.read(root,{'worktree','list'})
  vim.cmd('GitReaderCommit C')
  page('Commit')
  assert(fn.search('^+timeout','cw')>0)
  press('F')
  local file=page('File History')
  assert(not file.future and #file.items==200 and file.more)
  ui.filter(file,'timeout')
  ready(file)
  local before,model=ui.item(file),file.preview_model
  local count=#file.repo.stack
  local input=fn.input
  local ref,calls='',0
  fn.input=function() calls=calls+1;return ref end
  press('F')
  assert(page('File History')==file and #file.repo.stack==count and calls==0)
  assert(file.query=='timeout' and #file.results==2 and file.results[1].id==e)
  assert(ui.item(file)==before and file.preview_model==model and before.id==c)
  assert(file.future.id==h and #file.future.rows==3)
  assert(file.items[1].id==h and file.items[2].id==e and file.items[3].id==d)
  local marks=api.nvim_buf_get_extmarks(file.buf,api.nvim_get_namespaces().GitReader,0,-1,{details=true})
  local divider=false
  for _,mark in ipairs(marks) do
    if mark[4].virt_lines then divider=mark[2]==0 end
  end
  assert(divider)
  press('K<CR>')
  local edit=page('Commit')
  assert(edit.id==e and edit.focus.path=='new name.c')
  press('gb')
  assert(page('File History')==file and ui.item(file).id==e)
  ref='feature'
  press('F')
  assert(page('File History').future.id==e and ui.item(file).id==e and calls==1)
  ref=''
  press('F')
  assert(calls==2 and file.future.id==e)
  ref='C~'
  press('F')
  assert(page('File History').future.id==e and file.query=='timeout')
  press('<C-u>L')
  assert(#page('File History').items==204 and not file.more,#file.items)
  local seen={}
  for _,row in ipairs(file.items) do assert(not seen[row.id]);seen[row.id]=true end
  press('gbL')
  local line=page('Evolution')
  local initial=ui.item(line)
  press('F')
  assert(page('Evolution')==line and line.future.id==h and #line.future.rows==1)
  assert(ui.item(line)==initial and line.items[1].id==e and calls==3)
  press('K<CR>')
  assert(page('Commit').id==e and fn.getline('.')=='-timeout = 200',fn.getline('.'))
  assert(fn.search('^+timeout','cw')>0)
  press('L')
  local next_line=page('Evolution')
  press('F')
  assert(#page('Evolution').future.rows==1 and next_line.items[1].id==h)
  press('K<CR>')
  assert(page('Commit').id==h and fn.getline('.')=='-timeout = 500')
  press('q')
  -- Same source line, but the selected revision postdates the fork.
  local ctx={id=resolve('main~2'),path='before.c'}
  local rows,err
  require('git-reader.future').load(root,ctx,'1,3',h,function(data,msg) rows,err=data,msg end)
  assert(vim.wait(4000,function() return rows or err end,10))
  assert(rows and #rows==1 and rows[1].id==e,err or vim.inspect(rows))
  local resolution=resolve('resolution')
  rows,err=nil,nil
  require('git-reader.future').load(root,ctx,'2,2',resolution,function(data,msg) rows,err=data,msg end)
  assert(vim.wait(4000,function() return rows or err end,10))
  assert(rows and #rows==2,err or vim.inspect(rows))
  local ids={[rows[1].id]=true,[rows[2].id]=true}
  assert(ids[e] and ids[resolution])
  fn.input=input
  assert(git.read(root,{'worktree','list'})==registry)
  print('PASS inline trace, filter, paging, endpoints, rename, original merge edit and subsequent deletion')
end
local ok,err=xpcall(test,debug.traceback)
if not ok then print(err);vim.cmd('cquit 1') end
vim.cmd('qa!')
