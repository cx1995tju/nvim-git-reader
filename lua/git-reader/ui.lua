local api, fn = vim.api, vim.fn
local M = {}
local notes = require('git-reader.notes')
local ns = api.nvim_create_namespace('GitReader')
local counter = 0

function M.notify(msg) vim.notify(tostring(msg), vim.log.levels.WARN, {title='Git Reader'}) end
function M.safe(cb)
  return function(...)
    local ok,err=pcall(cb,...)
    if not ok then M.notify(err) end
  end
end

function M.clean(str) return (str:gsub('[%c]',' ')) end

function M.scratch(kind)
  counter=counter+1
  local b=api.nvim_create_buf(false,true)
  api.nvim_buf_set_name(b, 'git-reader://' .. counter .. '/' .. kind)
  vim.bo[b].bufhidden='hide'
  vim.bo[b].modeline=false
  vim.bo[b].swapfile=false
  vim.bo[b].undolevels=-1
  vim.b[b].git_reader=kind
  return b
end

function M.lines(b, lines)
  if not api.nvim_buf_is_valid(b) then return end
  vim.bo[b].modifiable=true
  api.nvim_buf_set_lines(b,0,-1,false,lines)
  vim.bo[b].modified=false
  vim.bo[b].modifiable=false
end

function M.commit_header(buf)
  api.nvim_buf_clear_namespace(buf,ns,0,-1)
  api.nvim_buf_add_highlight(buf,ns,'Title',0,0,-1)
  api.nvim_buf_add_highlight(buf,ns,'Comment',1,0,-1)
end

function M.visible(p)
  return p.win and api.nvim_win_is_valid(p.win) and api.nvim_win_get_buf(p.win)==p.buf
end

function M.row(p)
  return M.visible(p) and api.nvim_win_get_cursor(p.win)[1] or 1
end

function M.cursor(p,n)
  if M.visible(p) then
    api.nvim_win_set_cursor(p.win,{math.min(api.nvim_buf_line_count(p.buf),math.max(1,n)),0})
  end
end

function M.item(p) return p.results and p.results[M.row(p)] end

-- Keep short paths intact. Fold long paths even on very wide screens.
local function file_path(path,space)
  local limit=math.min(40,space)
  if limit<1 then return '' end
  if fn.strdisplaywidth(path)<=limit then return path end
  local parts=vim.split(path,'/',{plain=true})
  local tail=parts[#parts]
  for i=#parts-1,math.max(2,#parts-2),-1 do
    local candidate=parts[i]..'/'..tail
    if fn.strdisplaywidth('…/'..candidate)>limit then break end
    tail=candidate
  end
  if fn.strdisplaywidth('…/'..tail)<=limit then return '…/'..tail end
  if fn.strdisplaywidth(tail)<=limit then return tail end
  -- A single filename may itself be wider than the window. Keep its extension.
  tail=fn.strcharpart(tail,math.max(0,fn.strchars(tail)-limit))
  while tail~='' and fn.strdisplaywidth('…'..tail)>limit do
    tail=fn.strcharpart(tail,1)
  end
  return '…'..tail
end

function M.file_bar(p,used,limit)
  local width=api.nvim_win_get_width(p.win)
  local rev=p.id:sub(1,10)..'  '..(p.repo.dates[p.id] or '…')
  local brand=' Git Reader   '
  local kind=used and 'Worktree' or 'File'
  local slots=used and (used..'/'..limit)
  local status=used and ('Active '..slots) or 'Read-only'
  local label=kind..'  '..rev..'  ·  '..status..'  '
  local hint=' '..require('git-reader.keymaps').label()..'gh Help '
  if width<90 then
    brand=' '
    label=kind..'  '..rev..'  ·  '..(slots or 'RO')..'  '
  end
  if width<68 then hint='' end
  if width<48 then label=rev..'  ' end
  local space=width-fn.strdisplaywidth(brand..label..hint)-1
  local path=file_path(M.clean(p.path),space)
  return '%#Title#'..brand..'%*'..label..path:gsub('%%','%%%%')..
    ' %=%#Special#'..hint:gsub('%%','%%%%')..'%*'
end

function M.bar(p)
  if not M.visible(p) then return end
  if p.kind=='File' and not p.preparing then
    vim.wo[p.win].winbar=M.file_bar(p)
    return
  end
  local detail=p.detail or ''
  if p.results then
    detail=(#p.query>0 and ('/'..p.query..'  ') or '')..#p.results..'/'..#p.items..
      (p.more and '  L More' or '')..(p.loading and '  …' or '')
  end
  if p.tracing then detail='Tracing…  '..detail
  elseif p.future then
    local n=#p.future.rows
    detail='→ '..p.future.ref..'  '..(n==0 and 'No later changes found' or n..' later')..'  '..detail
  end
  local text=M.clean(p.title..'  '..detail):gsub('%%','%%%%')
  if p.preparing then text='正在准备 Worktree  '..p.preparing..' …' end
  local hint=p.kind=='File' and require('git-reader.keymaps').label()..'gh' or 'gh'
  if p==p.repo.home then text='Home · '..text end
  vim.wo[p.win].winbar='%#Title# Git Reader %*  '..text..' %=%#Special# '..hint:gsub('%%','%%%%')..' Help %*'
end

function M.style(p)
  local w=vim.wo[p.win]
  if p.kind~='File' or not p.view then
    w.wrap=false
    w.foldenable=p.kind=='File'
  end
  w.number=p.kind=='File'
  w.relativenumber=false
  w.cursorline=true
  w.signcolumn='no'
  w.list=false
  w.spell=false
  M.bar(p)
end

local function cancel_preview(p)
  p.preview_ready=false
  p.tick=(p.tick or 0)+1
  if p.preview_job then
    pcall(p.preview_job.kill,p.preview_job,15)
    p.preview_job=nil
  end
  p.preview_item,p.preview_model,p.preview_locations=nil,nil,nil
end

function M.hide_preview(p)
  cancel_preview(p)
  local w,b=p.pwin,p.pbuf
  p.pwin,p.pbuf=nil,nil
  if w and api.nvim_win_is_valid(w) and api.nvim_win_get_buf(w)==b then
    p.preview_width=api.nvim_win_get_width(w)
    api.nvim_win_close(w,false)
  end
end

local function open_preview(p)
  local b=M.scratch('Preview')
  vim.bo[b].bufhidden='wipe'
  local w=api.nvim_open_win(b,false,{win=p.win,split='right'})
  p.pwin,p.pbuf=w,b
  if p.preview_width then
    local width=api.nvim_win_get_width(p.win)+api.nvim_win_get_width(w)
    api.nvim_win_set_width(w,math.min(p.preview_width,width-25))
  end
  local wo=vim.wo[w]
  wo.wrap,wo.number,wo.relativenumber=false,false,false
  wo.signcolumn,wo.foldenable,wo.cursorline='no',false,false
  local function back()
    if M.visible(p) then api.nvim_set_current_win(p.win) end
  end
  local function close()
    back()
    p.show=false
    M.hide_preview(p)
  end
  require('git-reader.help').bind(b,'Preview',{
    {'Browse',{'<CR>','Open file at line',p.open_preview_line},{'p','Close preview',close}},
    {'Notes',{'m','Add note',p.note},
      {'M','Commit notes',p.show_notes},{'N','All notes',p.all_notes}},
    p.navigation})
  -- A user can close the split or reuse it for an unrelated file.
  api.nvim_create_autocmd('BufWinLeave',{buffer=b,once=true,callback=function()
    if p.pbuf==b then
      cancel_preview(p)
      p.show,p.pwin,p.pbuf=false,nil,nil
    end
  end})
end

function M.preview(p)
  if not M.visible(p) or not p.peek then return end
  local restore=p.return_preview
  p.return_preview=nil
  if not p.show then M.hide_preview(p); return end
  local row=M.item(p)
  if not p.pwin then
    if not row or api.nvim_win_get_width(p.win)<55 then return end
    open_preview(p)
  elseif p.preview_item==row then
    return
  end
  cancel_preview(p)
  local b,tick=p.pbuf,p.tick
  notes.clear(b)
  p.preview_item=row
  local sha=row and row.focus and row.id:sub(1,10) or ''
  vim.wo[p.pwin].winbar='%#Title# Preview %* '..sha..' %= %#Special#gh Help %*'
  api.nvim_buf_clear_namespace(b,ns,0,-1)
  if not row then M.lines(b,{}); return end
  M.lines(b,{'  …'})
  if restore and restore.item==row and api.nvim_get_current_win()==p.win then
    if restore.focus~=false then api.nvim_set_current_win(p.pwin) end
  else
    restore=nil
  end
  vim.defer_fn(function()
    if tick~=p.tick or not M.visible(p) or not api.nvim_buf_is_valid(b) then return end
    p.preview_job=p.peek(row,function(lines,syntax,ready,model,locations)
      if tick~=p.tick or not api.nvim_buf_is_valid(b) then return end
      p.preview_job=nil
      p.preview_ready,p.preview_model=ready,model
      p.preview_locations=model and model.locations or locations
      M.lines(b,lines)
      if model then M.commit_header(b) end
      notes.preview(p)
      vim.bo[b].syntax=syntax or ''
      if restore and ready then
        api.nvim_win_call(p.pwin,function() fn.winrestview(restore.view) end)
      else
        api.nvim_win_set_cursor(p.pwin,{model and model.row or 1,0})
      end
    end)
  end,90)
end

function M.note(target,save)
  local origin,view=api.nvim_get_current_win(),fn.winsaveview()
  local b=M.scratch('Note')
  vim.bo[b].bufhidden='wipe'
  local w=api.nvim_open_win(b,true,{split='below',win=origin,height=3})
  local wo=vim.wo[w]
  wo.number,wo.relativenumber,wo.signcolumn=false,false,'no'
  wo.wrap,wo.cursorline=true,true
  wo.winbar='%#Title# Add note %*  '..M.clean(target):gsub('%%','%%%%')..
    ' %= %#Special#Enter Save   Esc Cancel %*'
  local function finish(write)
    if write then
      local body=table.concat(api.nvim_buf_get_lines(b,0,-1,false),' ')
      if not body:find('%S') then return M.notify('请输入批注，或按 Esc 取消') end
      save(body)
    end
    vim.cmd.stopinsert()
    api.nvim_win_close(w,true)
    if api.nvim_win_is_valid(origin) then
      api.nvim_set_current_win(origin)
      fn.winrestview(view)
    end
  end
  for _,key in ipairs({'<CR>','<Esc>','<C-c>'}) do
    vim.keymap.set({'i','n'},key,M.safe(function() finish(key=='<CR>') end),{buffer=b,nowait=true})
  end
  vim.cmd.startinsert()
end

function M.filter(p,query,keep)
  local old=keep and M.item(p)
  p.query=query
  if query=='' then
    p.results=p.items
  else
    -- Pass only strings across the Lua/Vim boundary for large file trees.
    local matches=fn.matchfuzzy(p.search or {},query)
    p.results={}
    local used,past={},{}
    for _,value in ipairs(matches) do
      local n=(used[value] or 0)+1
      used[value]=n
      local item=p.by_search[value][n]
      local group=p.future and not item.future and past or p.results
      group[#group+1]=item
    end
    vim.list_extend(p.results,past)
  end
  local lines,idx,later={},1,0
  for i,item in ipairs(p.results) do
    lines[i]=item.text
    if item.future then later=later+1 end
    if old and (item==old or (p.future and item.id==old.id) or
        (not p.future and old.key==item.key)) then idx=i end
  end
  if #lines==0 then
    lines[1]=p.loading and '  Loading…' or (#p.items==0 and p.empty or '  No matches')
  end
  M.lines(p.buf,lines)
  api.nvim_buf_clear_namespace(p.buf,ns,0,-1)
  if p.future and later>0 then
    -- A virtual divider is never selectable and does not offset list rows.
    local label='── Current · '..p.id:sub(1,10)..' ──'
    api.nvim_buf_set_extmark(p.buf,ns,later-1,0,{virt_lines={{{label,'Title'}}}})
  end
  if p.commits then
    notes.refresh(p)
    for i=0,math.min(#p.results,500)-1 do
      api.nvim_buf_add_highlight(p.buf,ns,'Identifier',i,0,10)
      api.nvim_buf_add_highlight(p.buf,ns,'Comment',i,12,22)
    end
  end
  M.cursor(p,idx)
  M.bar(p)
  M.preview(p)
end

function M.add(p,items,append,keep)
  if not append then p.items,p.search,p.by_search={},{},{} end
  for _,item in ipairs(items) do
    item.text=M.clean(item.text)
    item.search=item.search or item.text
    item.key=#p.items+1
    p.items[item.key]=item
    p.search[item.key]=item.search
    local bucket=p.by_search[item.search] or {}
    bucket[#bucket+1]=item
    p.by_search[item.search]=bucket
  end
  M.filter(p,p.query,append or keep)
end

function M.timeline(p,result)
  local items={}
  vim.list_extend(items,result.rows)
  for _,item in ipairs(p.items) do
    if not item.future then items[#items+1]=item end
  end
  p.future=result
  M.add(p,items,false,true)
end

-- In insert mode letters such as s, q and gh are ordinary search text.
function M.search(p,accept)
  if not M.visible(p) then return end
  local b=api.nvim_create_buf(false,true)
  vim.bo[b].bufhidden='wipe'
  api.nvim_buf_set_lines(b,0,-1,false,{p.query})
  local width=math.min(72,api.nvim_win_get_width(p.win)-5)
  local w=api.nvim_open_win(b,true,{relative='editor',style='minimal',row=vim.o.lines-5,
    col=math.max(0,math.floor((vim.o.columns-width)/2)-1),width=width,height=1,
    border='rounded',title=' Find  ·  Enter Open  Esc Keep filter ',zindex=60})
  local function update()
    if not api.nvim_buf_is_valid(b) then return end
    local q=api.nvim_buf_get_lines(b,0,1,false)[1] or ''
    if q~=p.query then M.filter(p,q) end
  end
  local function finish(open)
    update()
    vim.cmd.stopinsert()
    if api.nvim_win_is_valid(w) then api.nvim_win_close(w,true) end
    if M.visible(p) then
      api.nvim_set_current_win(p.win)
      if open then accept() end
    end
  end
  api.nvim_create_autocmd({'TextChangedI','TextChanged'},{buffer=b,callback=update})
  api.nvim_create_autocmd('WinLeave',{buffer=b,once=true,callback=function()
    vim.schedule(function() if api.nvim_win_is_valid(w) then api.nvim_win_close(w,true) end end)
  end})
  local function map(k,cb) vim.keymap.set({'i','n'},k,cb,{buffer=b,nowait=true}) end
  map('<Esc>',function() finish(false) end)
  map('<C-c>',function() finish(false) end)
  map('<CR>',function() finish(true) end)
  for k,delta in pairs({['<C-n>']=1,['<C-p>']=-1,['<Down>']=1,['<Up>']=-1}) do
    map(k,function() update(); M.cursor(p,M.row(p)+delta); M.preview(p) end)
  end
  vim.cmd('startinsert!')
end

return M
