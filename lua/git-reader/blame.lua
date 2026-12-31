local api,fn=vim.api,vim.fn
local git=require('git-reader.git')
local ui=require('git-reader.ui')
local help=require('git-reader.help')
local keymaps=require('git-reader.keymaps')
local M={}
-- A real file can be displayed in several windows, each with its own split.
local owners={}

local bound={wrap=false,foldenable=false,scrollbind=true,cursorbind=true}
local function options(p,values)
  if values and ui.visible(p) then
    for key,value in pairs(values) do vim.wo[p.win][0][key]=value end
  end
end

local function release(p,b)
  if b.job then pcall(b.job.kill,b.job,15); b.job=nil end
  owners[b.win],owners[p.win]=nil,nil
  for _,id in ipairs(b.events or {}) do pcall(api.nvim_del_autocmd,id) end
  b.events=nil
  options(p,b.saved)
  b.saved,b.win,b.buf=nil,nil,nil
end

-- A temporary visit (History, Commit, etc.) keeps the already parsed ranges.
-- Only close our own split, never a window reused for another file.
function M.hide(p)
  local b=p.blame
  if not b or not b.win then return end
  local win,buf=b.win,b.buf
  release(p,b)
  if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win)==buf then
    api.nvim_win_close(win,false)
  end
  if not p.live then ui.bar(p) end
end

local function close(p)
  M.hide(p)
  p.blame=nil
end

local function render(p,b)
  -- Keep the date in view when cursorbind follows a long source line.
  local width=api.nvim_win_get_width(b.win)
  local lines,labels={},{}
  for i=1,api.nvim_buf_line_count(p.buf) do
    local group=b.rows[i]
    if not group then
      close(p)
      return ui.notify('Blame does not match the displayed file')
    end
    if not labels[group.id] then
      local text=group.text
      if width<19 then
        text=text:sub(1,10)
      elseif width<26 then
        text=text:sub(1,math.min(width,22))
      elseif fn.strdisplaywidth(text)>width then
        text=fn.strcharpart(text,0,width-1)
        while fn.strdisplaywidth(text..'…')>width do text=fn.strcharpart(text,0,fn.strchars(text)-1) end
        text=text..'…'
      end
      labels[group.id]=text
    end
    lines[i]=labels[group.id]
  end
  local main,side=vim.wo[p.win][0],vim.wo[b.win][0]
  if not b.saved then
    api.nvim_win_call(b.win,function()
      fn.matchadd('Identifier',[[^\d\{4}-\d\d-\d\d]])
      fn.matchadd('Comment',[[^.\{12}\zs\x\{10}]])
      fn.matchadd('WarningMsg',[[^Uncommitted]])
    end)
    -- Temporarily display one screen row per line, including in Org files.
    b.saved={wrap=main.wrap,foldenable=main.foldenable,scrollbind=main.scrollbind,cursorbind=main.cursorbind}
    main.wrap,main.foldenable=false,false
  end
  ui.lines(b.buf,lines)
  local view=api.nvim_win_call(p.win,fn.winsaveview)
  api.nvim_win_call(b.win,function() fn.winrestview({lnum=view.lnum,topline=view.topline,col=view.col,curswant=view.curswant}) end)
  main.scrollbind,side.scrollbind=true,true
  main.cursorbind,side.cursorbind=true,true
end

local function mappings(p,b)
  local function action(cb)
    return ui.safe(function()
      local row=fn.line('.')
      api.nvim_set_current_win(p.win)
      if b.rows then api.nvim_win_set_cursor(p.win,{row,api.nvim_win_get_cursor(p.win)[2]}) end
      cb(row)
    end)
  end
  local function select_line(mode)
    return ui.safe(function()
      if not b.rows or (p.live and b.tick~=api.nvim_buf_get_changedtick(p.buf)) then
        return ui.notify('Waiting for blame to refresh')
      end
      local group=b.rows[fn.line('.')]
      if not group or group.uncommitted then return ui.notify('Line is not committed yet') end
      action(function(row) p.open_blame(group,row,mode) end)()
    end)
  end
  local navigation={'Navigation'}
  for i=2,#p.navigation do
    local key,label,cb=unpack(p.navigation[i])
    if key~='q' then table.insert(navigation,{key,label,action(cb)}) end
  end
  local quit=action(function() close(p) end)
  local open,source=select_line('commit'),select_line('source')
  help.bind(b.buf,'Blame',{{'Blame',{'<CR>','Open commit at line',open},{'o',nil,open},
    {'O','Open original file',select_line('file')},{'s','Open worktree',source},{'q','Close blame',quit}},navigation})
  vim.keymap.set('n',keymaps.prefix..'s',source,{buffer=b.buf,desc='Open worktree'})
  vim.keymap.set('n',keymaps.prefix..'b',quit,{buffer=b.buf,desc='Close blame'})
end

local function contents(buf)
  local bo=vim.bo[buf]
  local sep=bo.fileformat=='dos' and '\r\n' or '\n'
  local lines=api.nvim_buf_get_lines(buf,0,-1,false)
  if #lines==1 and lines[1]=='' then return end
  local text=table.concat(lines,sep)
  if text:find('\0',1,true) then return end
  if bo.endofline then text=text..sep end
  if bo.bomb and (bo.fileencoding=='' or bo.fileencoding=='utf-8') then text='\239\187\191'..text end
  return text
end

local function load(p,b)
  local buf=b.buf
  local args={'blame','--incremental','--no-textconv'}
  local input
  if p.live then
    input=contents(p.buf)
    if not input then
      close(p)
      return ui.notify('Blame requires a non-empty text file')
    end
    b.tick=api.nvim_buf_get_changedtick(p.buf)
    vim.list_extend(args,{'--contents','-'})
  else
    table.insert(args,p.id)
  end
  vim.list_extend(args,{'--',p.path})
  local tick=b.tick
  b.job=git.job(p.repo.root,args,function(data,err)
    if b.buf~=buf or not ui.visible(p) or tick~=b.tick then return end
    b.job=nil
    if p.live and tick~=api.nvim_buf_get_changedtick(p.buf) then return end
    local ok,rows=pcall(git.blame,data)
    if err or not ok then
      close(p)
      return ui.notify(err or rows)
    end
    b.rows=rows
    render(p,b)
  end,nil,input)
end

local function watch(p,b)
  local buf=b.buf
  local function changed()
    local tick=api.nvim_buf_get_changedtick(p.buf)
    if b.tick==tick then return end
    if b.job then pcall(b.job.kill,b.job,15); b.job=nil end
    b.tick,b.rows=tick,nil
    vim.defer_fn(function()
      if b.buf==buf and ui.visible(p) and b.tick==tick then load(p,b) end
    end,220)
  end
  table.insert(b.events,api.nvim_create_autocmd({'TextChanged','TextChangedI','TextChangedP','BufWritePost','BufEnter'},
    {buffer=p.buf,callback=changed}))
end

function M.show(p)
  local b=p.blame
  local width=api.nvim_win_get_width(p.win)
  local size=math.min(40,math.max(10,math.floor(width*0.4)))
  local buf=ui.scratch('Blame')
  vim.bo[buf].bufhidden='wipe'
  b.buf=buf
  b.win=api.nvim_open_win(buf,false,{win=p.win,split='left',width=size})
  local side=vim.wo[b.win][0]
  side.wrap,side.number,side.relativenumber=false,false,false
  side.foldenable,side.signcolumn,side.foldcolumn=false,'no','0'
  side.cursorline,side.winfixwidth=true,true
  -- A winbar on just one side would shift every annotation down a row.
  side.winbar=vim.wo[p.win].winbar~='' and ('%#Title# Blame %*'..(size>=18 and '%=%#Special#gh Help %*' or '')) or ''
  owners[p.win],owners[b.win]=p,p
  if not p.live then ui.bar(p) end
  mappings(p,b)
  api.nvim_create_autocmd('BufWinLeave',{buffer=buf,once=true,callback=function()
    if b.buf==buf then
      release(p,b)
      p.blame=nil
    end
  end})
  b.events={api.nvim_create_autocmd({'BufWinLeave','BufLeave'},{buffer=p.buf,callback=function(ev)
    -- Neovim saves per-buffer window options before BufWinLeave. Restore
    -- them early so :edit followed by :buffer does not revive scrollbind.
    if ev.event=='BufLeave' then options(p,b.saved) end
    vim.schedule(function()
      if b.buf==buf and not ui.visible(p) then close(p) end
    end)
  end})}
  table.insert(b.events,api.nvim_create_autocmd('BufEnter',{callback=function()
    if b.saved then options(p,bound) end
  end}))
  if b.rows then return render(p,b) end
  ui.lines(buf,{'  Loading blame…'})
  if p.live then watch(p,b) end
  load(p,b)
end

function M.toggle(p,open)
  local win=api.nvim_get_current_win()
  local active=owners[win]
  if active then
    if ui.visible(active) then api.nvim_set_current_win(active.win) end
    return close(active)
  end
  if not p then
    local name=api.nvim_buf_get_name(0)
    assert(vim.bo.buftype=='' and name~='','Open a tracked file to use blame')
    local path=vim.uv.fs_realpath(name) or name
    local root=git.repo(vim.fs.dirname(path))
    local base=vim.uv.fs_realpath(root) or root
    assert(vim.startswith(path,base..'/'),'File is outside the repository')
    p={win=win,buf=api.nvim_get_current_buf(),live=true,repo={root=root},
       path=path:sub(#base+2),navigation={},has_text=true}
  end
  p.open_blame=open
  if p.job then return ui.notify('Wait for the file to load') end
  if not p.has_text then return ui.notify('Blame requires a non-empty text file') end
  p.blame={}
  M.show(p)
end

return M
