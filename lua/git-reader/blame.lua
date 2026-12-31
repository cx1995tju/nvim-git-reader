local api,fn=vim.api,vim.fn
local git=require('git-reader.git')
local ui=require('git-reader.ui')
local help=require('git-reader.help')
local keymaps=require('git-reader.keymaps')
local M={}

local function release(p,b)
  if b.job then pcall(b.job.kill,b.job,15); b.job=nil end
  if b.leave then pcall(api.nvim_del_autocmd,b.leave); b.leave=nil end
  if b.saved and ui.visible(p) then
    for key,value in pairs(b.saved) do vim.wo[p.win][key]=value end
  end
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
  ui.bar(p)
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
  ui.lines(b.buf,lines)
  api.nvim_win_call(b.win,function()
    fn.matchadd('Identifier',[[^\d\{4}-\d\d-\d\d]])
    fn.matchadd('Comment',[[^.\{12}\zs\x\{10}]])
  end)
  -- Both windows must show one screen row per source line. Restore the
  -- original window options when the sidebar closes, including Org folds.
  local main,side=vim.wo[p.win],vim.wo[b.win]
  b.saved={wrap=main.wrap,foldenable=main.foldenable,scrollbind=main.scrollbind,cursorbind=main.cursorbind}
  main.wrap,main.foldenable=false,false
  local view=api.nvim_win_call(p.win,fn.winsaveview)
  api.nvim_win_call(b.win,function() fn.winrestview({lnum=view.lnum,topline=view.topline,col=0}) end)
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
  local open=action(function(row)
    if b.rows then p.open_blame(b.rows[row],row) end
  end)
  local navigation={'Navigation'}
  for i=2,#p.navigation do
    local key,label,cb=unpack(p.navigation[i])
    if key~='q' then table.insert(navigation,{key,label,action(cb)}) end
  end
  local quit=action(function() close(p) end)
  help.bind(b.buf,'Blame',{{'Blame',{'<CR>','Open commit at line',open},{'q','Close blame',quit}},navigation})
  vim.keymap.set('n',keymaps.prefix..'b',quit,{buffer=b.buf,desc='Close blame'})
end

function M.show(p)
  local b=p.blame
  local width=api.nvim_win_get_width(p.win)
  local size=math.min(40,math.max(10,math.floor(width*0.4)))
  local buf=ui.scratch('Blame')
  vim.bo[buf].bufhidden='wipe'
  b.buf=buf
  b.win=api.nvim_open_win(buf,false,{win=p.win,split='left',width=size})
  local side=vim.wo[b.win]
  side.wrap,side.number,side.relativenumber=false,false,false
  side.foldenable,side.signcolumn,side.foldcolumn=false,'no','0'
  side.cursorline,side.winfixwidth=true,true
  side.winbar='%#Title# Blame %*'..(size>=18 and '%=%#Special#gh Help %*' or '')
  ui.bar(p)
  mappings(p,b)
  api.nvim_create_autocmd('BufWinLeave',{buffer=buf,once=true,callback=function()
    if b.buf==buf then
      release(p,b)
      p.blame=nil
    end
  end})
  b.leave=api.nvim_create_autocmd('BufWinLeave',{buffer=p.buf,callback=function()
    vim.schedule(function()
      if b.buf==buf and not ui.visible(p) then close(p) end
    end)
  end})
  if b.rows then return render(p,b) end
  ui.lines(buf,{'  Loading blame…'})
  b.job=git.job(p.repo.root,{'blame','--incremental','--no-textconv',p.id,'--',p.path},function(data,err)
    if b.buf~=buf or not ui.visible(p) then return end
    b.job=nil
    local ok,rows=pcall(git.blame,data)
    if err or not ok then
      close(p)
      return ui.notify(err or rows)
    end
    b.rows=rows
    render(p,b)
  end)
end

function M.toggle(p)
  if p.blame then return close(p) end
  if p.job then return ui.notify('Wait for the file to load') end
  if not p.has_text then return ui.notify('Blame requires a non-empty text file') end
  p.blame={}
  M.show(p)
end

return M
