local api,fn=vim.api,vim.fn
local git=require('git-reader.git')
local detail=require('git-reader.detail')
local ui=require('git-reader.ui')
local blame=require('git-reader.blame')
local session=require('git-reader.session')
local notes=require('git-reader.notes')
local agent=require('git-reader.agent')
local trees=require('git-reader.worktrees')
local future=require('git-reader.future')
local help=require('git-reader.help')
local M={}
local keymaps=require('git-reader.keymaps')
local history,commit,preview,files,step,dispatch,forward,annotations

local function split(s)
  return vim.split(s:gsub('\n$',''),'\n',{plain=true})
end
local function short(id) return id:sub(1,10) end
local function run(p,args,cb)
  if p.job then pcall(p.job.kill,p.job,15) end
  local seq=(p.seq or 0)+1
  p.seq=seq
  p.job=git.job(p.repo.root,args,ui.safe(function(data,err)
    if not api.nvim_buf_is_valid(p.buf) or seq~=p.seq then return end
    p.job=nil
    if err then
      p.loading=false
      ui.lines(p.buf,split(err))
      ui.bar(p)
      return
    end
    cb(data)
  end))
end

local function add_maps(p,groups)
  local function action(key) return ui.safe(function() dispatch(key) end) end
  local menu=p.kind=='History' or p.kind=='Worktrees'
  if not menu and p.kind~='Draft' then
    local research={'Notes & AI',{'m','Add note',action('m')}}
    if p.peek or p.kind=='Commit' or p.kind=='File' then
      p.show_notes=ui.safe(function()
        local r=session.get()
        local item=ui.item(p)
        if p.results and not item then return ui.notify('没有选中条目') end
        annotations(r,item and item.id or p.id)
      end)
      research[#research+1]={'M','Commit notes',p.show_notes}
      p.all_notes=action('M')
      research[#research+1]={'N','All notes',p.all_notes}
    end
    research[#research+1]={'a','Edit AI prompt',action('a')}
    groups[#groups+1]=research
  end
  p.navigation={'Navigation',{'gb','Back',action('b')},{'gB','Forward',action('B')},
    {'H',p.kind=='History' and 'Close history' or 'History',action('j')},{'gH','Home',action('home')},
    {'W',p.kind=='Worktrees' and 'Close worktrees' or 'Worktrees',action('W')},
    {'q',menu and 'Close' or 'Quit reader',action('q')}}
  groups[#groups+1]=p.navigation
  help.bind(p.buf,p.kind,groups,p)
end

local function annotate(r,ctx)
  local target=short(ctx.commit or ctx.id)
  if ctx.path then target=target..'  '..ctx.path..':'..ctx.line
  elseif ctx.patch_line then target=target..'  Diff L'..ctx.patch_line end
  ui.note(target,function(body)
    notes.add(r,ctx,body)
    notes.refresh(r.stack[r.index])
    vim.notify('批注已保存 · '..target)
  end)
end

local function preview_note(p)
  local item=ui.item(p)
  if not item then return ui.notify('没有选中条目') end
  if not p.preview_ready then
    return ui.notify(p.preview_ready==false and '请等待预览加载完成' or '当前预览无法定位文本行')
  end
  local ctx={id=item.id}
  if p.preview_model and p.preview_item==item then
    ctx=session.position(p.preview_model,fn.line('.'))
  elseif item.path then
    ctx.path,ctx.line=item.path,fn.line('.')
  else
    -- Preview includes a diffstat. Commit has a different header and file list.
    -- Store the position relative to the first patch line shared by both.
    local row=fn.line('.')
    for i,line in ipairs(api.nvim_buf_get_lines(p.pbuf,0,row,false)) do
      if vim.startswith(line,'diff --git ') then
        ctx.commit,ctx.patch_line=item.id,row-i+1
        break
      end
    end
  end
  annotate(p.repo,ctx)
end

local function open_preview_line(p,choose)
  local item,row=ui.item(p),fn.line('.')
  if not item or item~=p.preview_item or p.preview_ready==false then
    return ui.notify('Preview is loading')
  end
  local at=p.preview_locations and p.preview_locations[row]
  if item.path then at={id=item.id,path=item.path,line=row} end
  if at then p.return_preview={item=item,view=fn.winsaveview()} end
  api.nvim_set_current_win(p.win)
  if at then return preview(p.repo,at) end
  choose()
end

local function list_page(r,kind,title,accept,extras,peek)
  local p=session.push(r,{kind=kind,title=title,items={},results={},query='',loading=true,peek=peek})
  p.show=api.nvim_win_get_width(p.win)>=100
  local choose=ui.safe(function()
    local item=ui.item(p)
    if item then accept(item,p) end
  end)
  local search=function() ui.search(p,choose) end
  local enter=({['Commit List']='Open commit', ['File History']='Open file diff', Evolution='Open matching hunks',
    Files='Open read-only file', Changes='Open read-only file', History='Jump to step', Worktrees='Open worktree', Notes='Jump to note'})[kind]
  local groups={{'Browse',{'<CR>',enter or 'Open selection',choose},
    {'/','Filter list',search},{'i',nil,search}}}
  if peek then
    p.open_preview_line=ui.safe(function() open_preview_line(p,choose) end)
    p.note=ui.safe(function() preview_note(p) end)
    table.insert(groups[1],{'p','Toggle preview',function() p.show=not p.show; ui.preview(p) end})
    api.nvim_create_autocmd('CursorMoved',{buffer=p.buf,callback=function() ui.preview(p) end})
    api.nvim_create_autocmd('BufWinLeave',{buffer=p.buf,callback=function()
      vim.schedule(function() if not ui.visible(p) then ui.hide_preview(p) end end)
    end})
  end
  table.insert(groups[1],{'<C-u>',nil,function() ui.filter(p,'') end,'Clear filter'})
  if extras then vim.list_extend(groups,extras(p)) end
  add_maps(p,groups)
  ui.lines(p.buf,{'  正在读取…'})
  return p
end

local function fill(p,items,append)
  p.loading=false
  ui.add(p,items,append)
end

local function peek(r,isfile)
  return function(item,done)
    if item.focus then
      return detail.load(r.root,item.id,nil,item.focus,function(model,err)
        if err then return done(split(err)) end
        done(model.lines,'git',true,model)
      end,true)
    end
    local args=isfile and {'cat-file','blob',item.id..':'..item.path} or
      {'show','--no-show-signature','--no-ext-diff','--no-textconv','--raw','-z','--stat','--patch',
        '--diff-merges=first-parent','-M','--no-relative','--src-prefix=a/','--dst-prefix=b/',
        '--format=%P%x00%h  %as  %an%n%n%s%n',item.id,'--'}
    return git.job(r.root,args,function(data,err)
      if not isfile and not err then
        local lines,locations=git.preview(data,item.id)
        return done(lines,'diff',true,nil,locations)
      end
      local out=err or data
      if out:find('\0',1,true) then return done({'  Binary'}) end
      done(split(out),not isfile and 'diff' or '',not err or nil)
    end,32768)
  end
end

local function keys(spec)
  local g={spec[1]}
  for i=2,#spec do
    local key,text,call=unpack(spec[i])
    g[#g+1]={key,text,ui.safe(type(call)=='function' and call or function() dispatch(call or key) end)}
  end
  return g
end

local function reading_keys()
  return keys({'Commits',{'J','Next commit',']'},{'K','Previous commit','['}})
end

local function file_keys()
  return keys({'Files',{'d','Changed files'},{'f','All files at revision'},{'s','Open worktree'}})
end

local function trace_keys(p)
  vim.keymap.set('x',keymaps.prefix..'a',ui.safe(function() dispatch('a',true) end),
    {buffer=p.buf,silent=true,desc='Edit AI prompt'})
  vim.keymap.set('x',p.kind=='File' and keymaps.prefix..'L' or 'L',ui.safe(function() dispatch('l',true) end),
    {buffer=p.buf,nowait=true,desc='Selection history'})
  local trace=keys({'Trace',{'F','File history','h'},{'L','Line history','l'}})
  if p.kind=='File' then
    trace[#trace+1]={'b','Toggle blame',ui.safe(function() dispatch('blame') end)}
  end
  return trace
end

local function open_item(item,p)
  commit(p.repo,item.id,p,ui.row(p))
end

local function fetch(p,amount)
  if p.job then return end
  p.loading=true
  ui.bar(p)
  local offset=#p.items-(p.future and #p.future.rows or 0)
  -- --follow can count unrelated commits in --skip. Page by actual matches.
  local skip=p.path and 0 or offset
  run(p,git.log(p.id,p.path,p.range,skip,amount+1+offset-skip,p.path),function(out)
    local data=git.history(out,p.path,p.range)
    if skip<offset then data=vim.list_slice(data,offset+1) end
    p.more=#data>amount
    if p.more then table.remove(data) end
    for _,item in ipairs(data) do p.repo.dates[item.id]=item.date end
    if offset>0 and not ui.visible(p) then
      -- Keep the current result order stable while reading a diff.
      p.pending_items,p.loading=data,false
      return
    end
    fill(p,data,offset>0)
    if offset==0 and p.more and not p.path then
      vim.defer_fn(function()
        if ui.visible(p) and not p.job and #p.items==amount then fetch(p,1800) end
      end,200)
    end
  end)
end

history=function(r,ctx,path,range)
  local id=ctx.id
  local label=range and 'Evolution' or (path and 'File History' or 'Commit List')
  local title=label..'  '..(path or r.ref)..'  '..short(id)
  if range then title=title..'  L'..range end
  local p=list_page(r,label,title,open_item,function(page)
    local browse=reading_keys()
    browse[#browse+1]={'L','Load more commits',function()
      if page.more then fetch(page,5000) end
    end}
    browse[#browse+1]={'G','Open SHA or ref',ui.safe(function()
      local ref=fn.input('Commit / ref > ')
      if ref~='' then commit(r,git.resolve(r.root,ref)) end
    end)}
    if path then
      browse[#browse+1]={'F','Trace / change endpoint',ui.safe(function() forward(page,ctx) end)}
    end
    return {browse,file_keys()}
  end,peek(r,false))
  p.id,p.path,p.range,p.commits=id,path,range,true
  r.home=r.home or p
  fetch(p,200)
end

forward=function(p,ctx)
  if p.job then return ui.notify('History is still loading') end
  local r=p.repo
  local ref,endpoint=r.start_ref or r.ref,r.start_tip or r.tip
  if p.tried_future then
    ref=vim.trim(fn.input('Trace to branch or commit > ',p.future and p.future.ref or ref))
    if ref=='' then return end
    endpoint=git.resolve(r.root,ref)
  end
  p.tried_future,p.tracing=true,true
  ui.bar(p)
  p.job=future.load(r.root,ctx,p.range,endpoint,ui.safe(function(rows,err)
    p.job,p.tracing=nil,nil
    if not api.nvim_buf_is_valid(p.buf) then return end
    if err then
      ui.bar(p)
      return ui.notify(err)
    end
    for _,row in ipairs(rows) do r.dates[row.id]=row.date end
    local result={rows=rows,ref=ref,id=endpoint}
    if ui.visible(p) then ui.timeline(p,result)
    else p.pending_future=result end
  end))
end

local function display(p,model,anchor)
  p.model,p.files,p.locations=model,model.files,model.locations
  p.parent,p.parents=model.parent,model.parents
  local label=model.focus and (model.focus.ranges and 'Hunk' or 'File diff') or 'Full diff'
  p.title=short(p.id)..'  ·  '..label
  if #p.parents>1 then p.title=p.title..'  ·  parent '..short(p.parent) end
  p.detail=p.list and ('·  '..p.index..'/'..#p.list.results) or ''
  ui.bar(p)
  ui.lines(p.buf,model.lines)
  ui.commit_header(p.buf)
  notes.refresh(p)
  vim.bo[p.buf].syntax='git'
  local row=anchor and notes.row(model,anchor)
  ui.cursor(p,row or model.row or 1)
end

local function load_patch(p,parent,anchor)
  if p.job then p.job:kill() end
  p.full,p.narrow,p.model,p.files,p.locations=nil,nil,nil,nil,{}
  notes.clear(p.buf)
  ui.lines(p.buf,{'  正在读取…'})
  p.job=detail.load(p.repo.root,p.id,parent,p.focus,function(model,err)
    p.job=nil
    if not api.nvim_buf_is_valid(p.buf) then return end
    if err then return ui.lines(p.buf,split(err)) end
    if p.focus then p.narrow=model end
    display(p,model,anchor)
  end)
end

local function toggle(p)
  if p.job or not p.narrow then return end
  if p.model==p.full then
    display(p,p.narrow)
    return fn.winrestview(p.saved_view)
  end
  local function expand()
    p.saved_view=fn.winsaveview()
    display(p,p.full,{offset=detail.match(p.full,p.narrow,p.saved_view.lnum)})
  end
  if p.full then return expand() end
  p.job=detail.load(p.repo.root,p.id,p.parent,nil,function(model,err)
    p.job=nil
    if not api.nvim_buf_is_valid(p.buf) then return end
    if err then return ui.notify(err) end
    p.full=model
    if ui.visible(p) then api.nvim_win_call(p.win,expand) end
  end)
end

commit=function(r,id,list,index,anchor)
  local focus=anchor and anchor.focus or (list and list.results[index].focus)
  local cached=list and list.preview_model
  local p=session.push(r,{kind='Commit',id=id,list=list,index=index,focus=focus,title='Commit  '..short(id)})
  local function parents()
    if not p.parents or #p.parents<2 then return ui.notify('当前提交没有多个 parent') end
    vim.ui.select(p.parents,{prompt='比较 Parent'},function(choice)
      if choice and ui.visible(p) then load_patch(p,choice) end
    end)
  end
  local diff=keys({'Browse',{'<CR>','Open file at line',function()
    local ctx=session.context(r,p)
    if ctx.path then preview(r,ctx) else files(r,p.id,true,p) end
  end},{'i','Commit info',function()
    if p.model then help.info(detail.info(p.model)) end
  end},{'P','Choose parent',parents}})
  if focus then
    diff[#diff+1]={'D','Toggle full diff',ui.safe(function() toggle(p) end)}
  end
  add_maps(p,{diff,reading_keys(),trace_keys(p),file_keys()})
  if cached and cached.focus==focus and cached.id==id and not cached.truncated then
    p.narrow=cached
    display(p,cached)
  else
    load_patch(p,anchor and anchor.parent,anchor)
  end
end

step=function(r,p,delta)
  if p and p.commits then
    ui.cursor(p,ui.row(p)+delta)
    return ui.preview(p)
  end
  local list=p and p.list
  if not list then return ui.notify('请从历史列表打开提交') end
  -- A delayed trace can prepend rows while this commit is in History.
  for i,item in ipairs(list.results) do
    if item.id==p.id and item.focus==p.focus then p.index=i; break end
  end
  local idx=p.index+delta
  local row=list.results[idx]
  if not row then return ui.notify('已到当前结果边界') end
  session.back(r)
  for i,item in ipairs(list.results) do
    if item.id==row.id then idx=i; break end
  end
  ui.cursor(list,idx)
  commit(r,row.id,list,idx)
end

preview=function(r,ctx)
  local p=session.push(r,{kind='File',id=ctx.id,path=ctx.path,
    title='File  '..short(ctx.id)..'  ·  Read-only  '..ctx.path})
  ui.lines(p.buf,{'  正在读取…'})
  add_maps(p,{trace_keys(p),file_keys()})
  -- A deleted line opens its parent, which may not be in the loaded list.
  -- Read that revision's committer date without delaying the blob request.
  session.load_date(r,p.id,function() ui.bar(p) end)
  run(p,{'cat-file','blob',ctx.id..':'..ctx.path},function(data)
    if data:find('\0',1,true) then
      ui.lines(p.buf,{'  二进制文件 · '..#data..' bytes'})
      return
    end
    p.has_text=#data>0
    ui.lines(p.buf,split(data))
    notes.refresh(p)
    -- Give ftplugins the historical basename and populated buffer. Avoid
    -- BufRead/modelines and never reuse the working tree buffer.
    api.nvim_buf_call(p.buf,function()
      -- Some plugins resolve URI names as local paths. No file is created.
      local base=fn.resolve(fn.tempname())..'/git-reader/'..short(ctx.id)
      api.nvim_buf_set_name(p.buf,base..'/'..ctx.path)
      local ft,detect=vim.filetype.match({filename=ctx.path,buf=p.buf})
      if ft then
        if detect then detect(p.buf) end
        vim.bo[p.buf].filetype=ft
      end
      vim.bo[p.buf].modifiable=false
    end)
    ui.cursor(p,ctx.line or 1)
    if ui.visible(p) then api.nvim_win_call(p.win,function() vim.cmd('normal! zz') end) end
  end)
end

files=function(r,id,changed,from)
  local kind=changed and 'Changes' or 'Files'
  local p=list_page(r,kind,kind..'  '..short(id),function(row) preview(r,row) end,
    function() return {keys({'Files',{'s','Open worktree'}})} end,peek(r,true))
  p.id=id
  if not changed then
    run(p,{'ls-tree','-r','-z','--name-only',id},function(data)
      local items={}
      for path in data:gmatch('[^%z]+') do
        items[#items+1]={id=id,path=path,line=1,text=path}
      end
      fill(p,items)
    end)
  elseif from and from.files then
    fill(p,vim.deepcopy(from.files))
  else
    run(p,git.meta(id),function(meta)
      local parent=meta:match('^(%x+)')
      run(p,git.patch(id,parent,false),function(out)
        local changed_files=git.files(out,id,parent)
        fill(p,changed_files)
      end)
    end)
  end
end

local function history_rows(r,inv)
  local rows={}
  for i,page in ipairs(r.stack) do
    local path=page.focus and ('  '..ui.clean(page.focus.path)) or ''
    local line=page.kind=='File' and (page.view and page.view.lnum)
    local title=page.kind=='Commit' and 'Commit  '..page.title or page.title
    local marker=i==r.index and '▶' or ' '
    local id
    if page.kind=='Source' then
      id=page.id
      local tree=inv.by_id[id]
      title=title..'  '..(tree and tree.state or 'Released')
      path=page.path and '  '..page.path or ''
      line=page.path and page.view.lnum
    end
    rows[i]={text=('%s %02d  %s%s%s%s'):format(marker,i,page==r.home and 'Home · ' or '',
      title,path,line and (':'..line) or ''),index=i,tree=id}
  end
  return rows
end

local function tree_rows(r,inv)
  local rows={}
  if #inv.items==0 then return rows end
  local args={'log','--no-walk','--no-show-signature','--format=%H%x09%cs%x09%s'}
  for _,item in ipairs(inv.items) do table.insert(args,item.id) end
  table.insert(args,'--')
  for line in git.read(r.root,args):gmatch('[^\n]+') do
    local id,date,subject=line:match('^(%x+)\t(.-)\t(.*)$')
    local item=inv.by_id[id]
    if item then
      rows[#rows+1]={tree=id,text=('%s  %s  %-8s  %s'):format(short(id),date,item.state,subject)}
    end
  end
  return rows
end

local function show_menu(r,kind)
  local history=kind=='History'
  local function refresh(page)
    local inv=trees.inventory(r)
    page.title=kind..'  ·  '..inv.label
    fill(page,history and history_rows(r,inv) or tree_rows(r,inv))
  end
  local function choose(row)
    if history then return session.go(r,row.index) end
    -- Reopening an existing visit preserves the forward trail.
    for i=#r.stack,1,-1 do
      local visit=r.stack[i]
      if visit.kind=='Source' and visit.id==row.tree then return session.go(r,i) end
    end
    if r.index==0 then r.back_to_origin=true end
    return session.source(r,{id=row.tree})
  end
  local function extras(page)
    local function release(remove)
      local item=ui.item(page)
      if not item or not item.tree then return ui.notify('Select a Worktree') end
      local row=ui.row(page)
      if remove then
        local msg='Remove Worktree '..short(item.tree)..' from disk?\nHistory will be kept.'
        if fn.confirm(msg,'&Cancel\n&Remove',1,'Question')~=2 then return end
      end
      local ok,err=pcall(trees.release,r,item.tree,remove)
      refresh(page)
      ui.cursor(page,row)
      if not ok then ui.notify(err) end
    end
    return {keys({'Worktrees',{'x','Close tab',function() release(false) end},
      {'X','Remove from disk',function() release(true) end}})}
  end
  local p=list_page(r,kind,kind,choose,extras)
  p.empty='  No cached worktrees'
  refresh(p)
  if history then ui.cursor(p,r.index) end
end

annotations=function(r,id)
  local title=id and ('Notes  '..short(id)) or 'Notes  ·  All commits'
  local p=list_page(r,'Notes',title,function(row)
    local ctx=row.anchor
    if ctx.commit then commit(r,ctx.commit,nil,nil,ctx)
    elseif ctx.path then preview(r,ctx)
    else commit(r,ctx.id) end
  end,function(page)
    return {keys({'Notes',{'e','Edit Markdown',function()
      local item=ui.item(page)
      if not item then return end
      api.nvim_create_autocmd('BufEnter',{buffer=page.buf,once=true,callback=function()
        page.repo.notes=nil
        fill(page,notes.list(page.repo,id))
      end})
      vim.cmd('tabedit '..fn.fnameescape(item.file))
    end},{'dd','Delete note',function()
      local item=ui.item(page)
      if not item then return end
      local prompt='Permanently delete this note?\n'..fn.strcharpart(item.text,0,120)
      if fn.confirm(prompt,'&Cancel\n&Delete',1,'Question')~=2 then return end
      notes.delete(r,item)
      -- A note may also appear in an earlier list on the navigation stack.
      for _,view in ipairs(r.stack) do
        if view.kind=='Notes' then
          local row=ui.row(view)
          fill(view,vim.tbl_filter(function(n) return n.file~=item.file end,view.items))
          ui.cursor(view,row)
        end
      end
    end}})}
  end)
  p.empty='  No notes. Use m to add a note while reading.'
  fill(p,notes.list(r,id))
end

local function draft(r,ctx,selection)
  local id=ctx.commit or ctx.id
  local p=session.push(r,{kind='Draft',id=id,ctx=ctx,agent=agent.name,command=agent.command,
    title='AI draft  '..short(id)..'  ·  '..agent.name,detail='Not sent'})
  local function copy()
    local lines=api.nvim_buf_get_lines(p.buf,0,-1,false)
    fn.setreg('"',lines,'l')
    if fn.has('clipboard')==1 then fn.setreg('+',lines,'l') end
    vim.notify('已复制草稿')
  end
  local send=p.agent=='gp' and 'Send to gp.nvim' or 'Send to '..p.agent
  add_maps(p,{keys({'Draft',{'C',send,function() agent.open(p) end},{'Y','Copy prompt',copy}})})
  ui.lines(p.buf,{'  正在准备上下文…'})
  local args={'show','--no-ext-diff','--no-textconv','--no-show-signature','--format=fuller',id,'--'}
  if ctx.path then args[#args+1]=ctx.path end
  local function render(data,evidence)
    local patch=vim.list_slice(split(data:sub(1,32000)),1,150)
    ui.lines(p.buf,notes.draft(r,ctx,selection,patch,evidence))
    vim.bo[p.buf].syntax='markdown'
    vim.bo[p.buf].modifiable=true
    vim.bo[p.buf].undolevels=100
    p.ready=true
    p.detail='Not sent · C '..send
    ui.bar(p)
    ui.cursor(p,4)
  end
  local function evidence(data)
    if not ctx.line or not ctx.path then return render(data) end
    local range=ctx.line..','..(ctx.last or ctx.line)
    p.job=git.job(r.root,git.log(ctx.id,ctx.path,range,0,8),ui.safe(function(out,err)
      if not api.nvim_buf_is_valid(p.buf) then return end
      p.job=nil
      render(data,err and {'行历史不可用，请核对该版本的行号。'} or split(out))
    end))
  end
  if ctx.focus then
    if ctx.model then return evidence(detail.excerpt(ctx.model,ctx.offset)) end
    p.job=detail.load(r.root,id,ctx.parent,ctx.focus,function(model,err)
      p.job=nil
      if err then return ui.lines(p.buf,split(err)) end
      evidence(detail.excerpt(model,ctx.offset))
    end)
  else
    run(p,args,evidence)
  end
end

local function jump(r,key)
  if key=='b' or key=='B' then
    local idx=r.index+(key=='b' and -1 or 1)
    if idx==0 and r.back_to_origin then return session.go(r,0) end
    if r.stack[idx] then return session.go(r,idx) end
    return ui.notify(key=='b' and 'No earlier page' or 'No later page')
  elseif key=='home' then return session.home(r)
  elseif key=='q' then
    if r.history then return session.close_menu(r) end
    return session.go(r,0)
  elseif key=='o' then
    for i,page in ipairs(r.stack) do
      if page.kind=='Commit' then return session.go(r,i) end
    end
    return session.go(r,0)
  end
  local function source(p) return p.kind=='File' or p.kind=='Source' end
  local function target(p) return (key=='S' and source(p)) or (key=='c' and p.kind=='Commit') end
  local last=r.stack[r.index]
  local skip=key=='c' and last and source(last)
  for i=r.index-1,1,-1 do
    if target(r.stack[i]) then
      if not skip then return session.go(r,i) end
      skip=false
    end
  end
  ui.notify('没有更早的阅读位置')
end

local function source(r,ctx,p,after)
  if not ctx.path then
    for _,file in ipairs(p and p.files or {}) do
      if file.id==ctx.id then ctx=file; break end
    end
  end
  return session.source(r,ctx,after)
end

local function open_blame(group,row,mode)
  local r=session.get()
  if r.index==0 then r.back_to_origin=true end
  local ctx={id=group.id,path=group.path,line=row+group.offset}
  if mode=='file' then return preview(r,ctx) end
  if mode=='source' then return session.source(r,ctx) end
  local focus={path=ctx.path,ranges={{side='commit',line=ctx.line}}}
  commit(r,ctx.id,nil,nil,{focus=focus})
end

dispatch=function(key,visual)
  if vim.t.git_reader_commit and (key=='x' or key=='q') then
    return session.source_exit(key=='q')
  end
  if key=='blame' then
    local p=vim.b.git_reader=='File' and session.current(session.get()) or nil
    return blame.toggle(p,open_blame)
  end
  if key=='j' then
    local r,resumed=session.resume_history()
    if not r then return ui.notify('No active history') end
    if r.history and r.history.kind=='History' then
      if not resumed then session.close_menu(r) end
      return
    end
    if #r.stack==0 then return ui.notify('No active history') end
    return show_menu(r,'History')
  end
  local r=session.get()
  local p=session.current(r)
  if key=='W' then
    if p and p.kind=='Worktrees' then return session.close_menu(r) end
    return show_menu(r,'Worktrees')
  end
  if key=='v' then
    if r.home then return session.home(r) end
    return history(r,{id=r.tip})
  end
  if key=='M' then return annotations(r) end
  if key=='[' or key==']' then return step(r,p,key==']' and 1 or -1) end
  if key=='home' or key:match('^[bBSocq]$') then return jump(r,key) end

  local first,last=fn.line('.'),fn.line('.')
  if visual then
    first,last=math.min(fn.line('v'),first),math.max(fn.line('v'),last)
    vim.cmd('normal! '..string.char(27))
  end
  local ctx=session.context(r,p)
  if key=='s' then return source(r,ctx,p)
  elseif key=='f' or key=='d' then return files(r,ctx.commit or ctx.id,key=='d',p)
  elseif key=='h' or key=='l' then
    assert(ctx.path,'请将光标移到文件或 Diff 行')
    local range
    if key=='l' then
      local start=ctx.line
      if visual and p and p.kind=='Commit' then
        local a,b=p.locations[first],p.locations[last]
        assert(a and b and a.path==b.path and a.id==b.id,'请选择同一文件和版本')
        start,last,first=a.line,b.line,a.line
      elseif visual then start=first end
      range=('%d,%d'):format(start,start+last-first)
    end
    return history(r,ctx,ctx.path,range)
  elseif key=='m' then
    annotate(r,ctx)
  elseif key=='a' then
    if visual and ctx.path and not ctx.commit then
      ctx.line,ctx.last=first,last
    end
    return draft(r,ctx,api.nvim_buf_get_lines(0,first-1,last,false))
  end
end

function M.open(ref)
  local r=session.get()
  if ref and ref~='' then
    if r.index>0 and not r.start_tip then r.start_ref,r.start_tip=r.ref,r.tip end
    r.ref,r.tip=ref,git.resolve(r.root,ref)
  end
  history(r,{id=r.tip})
end

function M.setup(opts)
  opts=opts or {}
  trees.configure(opts)
  agent.configure(opts)
  session.attach()
  keymaps.setup(opts.prefix or '<leader>fv',ui.safe(dispatch))
  api.nvim_create_user_command('GitReader',ui.safe(function(args) M.open(args.args) end),
    {nargs='?',desc='Browse history [branch / commit]',force=true})
  api.nvim_create_user_command('GitReaderBlame',ui.safe(function() dispatch('blame') end),
    {desc='Toggle blame for the current file or revision',force=true})
  api.nvim_create_user_command('GitReaderWorktrees',ui.safe(function() dispatch('W') end),
    {desc='Manage Git Reader worktrees',force=true})
  local tools={'Neotree','LeaderfFile'}
  api.nvim_create_user_command('GitReaderSource',ui.safe(function(args)
    local tool=args.args
    local after
    if tool~='' then
      assert(vim.tbl_contains(tools,tool),'用法：GitReaderSource [Neotree|LeaderfFile]')
      assert(fn.exists(':'..tool)==2,'未安装或未加载 '..tool)
      after=function() vim.cmd(tool) end
    end
    local r=session.get()
    local p=session.current(r)
    source(r,session.context(r,p),p,after)
  end),{nargs='?',desc='Open worktree for this revision',complete=function() return tools end,force=true})
  api.nvim_create_user_command('GitReaderCommit',ui.safe(function(args)
    local r=session.get()
    commit(r,git.resolve(r.root,args.args))
  end),{nargs=1,force=true})
end

M.action=dispatch
return M
