-- Exercise the actual disk file before entering the reader, including an
-- unsaved edit and a jump across the fixture's rename.
local api,fn=vim.api,vim.fn
local function press(keys)
  api.nvim_feedkeys(api.nvim_replace_termcodes(keys,true,false,true),'xt',false)
end
local function wait(test,msg)
  assert(vim.wait(4000,test,15),msg)
end
local function run()
  vim.o.columns=140
  if vim.env.GR_PLUGIN then
    vim.opt.rtp:prepend(vim.env.GR_PLUGIN)
    vim.g.mapleader=' '
    require('git-reader').setup()
  end
  local s=require('git-reader.session')
  local function page(kind)
    wait(function()
      if vim.b.git_reader~=kind then return end
      local p=s.current(s.get())
      return p and not p.job
    end,kind)
    return s.current(s.get())
  end
  local file,win=api.nvim_get_current_buf(),api.nvim_get_current_win()
  local disk=fn.readfile(api.nvim_buf_get_name(file))
  local bar,wrap,fold=vim.wo.winbar,vim.wo.wrap,vim.wo.foldenable
  assert(fn.maparg(' fvb','n')~='' and fn.exists(':GitReaderBlame')==2)
  api.nvim_buf_set_lines(file,0,0,false,{'local line'})
  press('3G<Space>fvb')
  local side=fn.win_getid(1)
  assert(side~=win and vim.wo[win].winbar==bar)
  local function label(row)
    local buf=api.nvim_win_get_buf(side)
    return api.nvim_buf_get_lines(buf,row-1,row,false)[1] or ''
  end
  wait(function() return label(1)=='Uncommitted' end,'missing unsaved line')
  assert(label(3):find('2025-07-02',1,true),label(3))
  assert((vim.wo[side].winbar=='')==(bar==''))
  press('<C-w>hgg<CR>')
  assert(api.nvim_get_current_win()==side and vim.b.git_reader=='Blame')
  press('3G<CR>')
  local c=page('Commit')
  assert(c.focus.path=='b file.txt' and fn.getline('.')=='+new line')
  press('gb')
  assert(api.nvim_get_current_win()==win and fn.line('.')==3 and vim.bo.modified)
  assert(vim.deep_equal(fn.readfile(api.nvim_buf_get_name(file)),disk))
  press('<C-w>h2GO')
  local f=page('File')
  assert(f.path=='a file.txt' and fn.line('.')==1)
  press('<Space>fvgb')
  assert(api.nvim_get_current_win()==win and fn.line('.')==2)
  api.nvim_buf_set_lines(file,0,2,false,{'first'})
  api.nvim_exec_autocmds('TextChanged',{buffer=file})
  wait(function() return label(2):find('2025-07-02',1,true) and label(4)=='' end,'refresh timeout')
  assert(label(1):find('2025-06-30',1,true))
  press('<C-w>h2Go')
  page('Commit')
  press('q')
  vim.cmd('GitReaderBlame')
  assert(not api.nvim_win_is_valid(side))
  assert(vim.wo.winbar==bar and vim.wo.foldenable==fold and vim.wo.wrap==wrap)
  assert(not vim.wo.scrollbind and not vim.wo.cursorbind)
  assert(vim.deep_equal(fn.readfile(api.nvim_buf_get_name(file)),disk))
  press('<Space>fvb')
  wait(function() return vim.wo.scrollbind end,'cannot reopen blame')
  vim.cmd('hide edit another')
  wait(function() return #api.nvim_tabpage_list_wins(0)==1 end,'stale blame after :edit')
  assert(not vim.wo.scrollbind and not vim.wo.cursorbind)
  vim.cmd('buffer '..file)
  assert(not vim.wo.scrollbind and not vim.wo.cursorbind)
  assert(vim.wo.foldenable==fold and vim.wo.wrap==wrap)
  print('PASS working file, unsaved blame, original file, commit, refresh and return')
end
local ok,err=xpcall(run,debug.traceback)
if not ok then print(err);vim.cmd('cquit 1') end
vim.cmd('qa!')
