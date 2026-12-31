local api = vim.api
local M = {}

-- Group equivalent bindings on one row. Only include keys present on this page.
local pairs_of_keys = {
  ['/'] = {'i', '/  i', '模糊查找 · Esc 保留结果'},
  H = {'L', 'H  L', '文件历史 / 行演进'},
  s = {'f', 's  f', 'Worktree / 查找文件'},
  J = {'K', 'J  K', '下一条 / 上一条提交'},
  f = {'d', 'f  d', '全部文件 / 变更文件'},
  m = {'a', 'm  a', '添加批注 / AI 草稿'},
  b = {'q', 'b  q', '返回 / 关闭'},
}
local aliases = {['<Tab>']='Tab', ['<CR>']='Enter', ['<C-u>']='Ctrl-U'}
local function labels(groups)
  local lines, marks = {}, {}
  for _,group in ipairs(groups) do
    marks[#lines+1] = true
    lines[#lines+1] = '  '..group[1]
    local included, skip = {}, {}
    for i=2,#group do included[group[i][1]]=true end
    for i=2,#group do
      local key,text=unpack(group[i])
      if text and not skip[key] then
        local pair=pairs_of_keys[key]
        if pair and included[pair[1]] and (key~='s' or included.H) then
          skip[pair[1]]=true
          key,text=pair[2],pair[3]
        end
        local leader=vim.g.mapleader or string.char(92)
        local prefix=leader==' ' and 'Space ' or leader
        key=aliases[key] or key:gsub('<leader>',function() return prefix end)
        lines[#lines+1]='    '..key..string.rep(' ',math.max(2,13-vim.fn.strdisplaywidth(key)))..text
      end
    end
  end
  return lines,marks
end

local function show(title,groups)
  local lines,marks=labels(groups)
  local b=api.nvim_create_buf(false,true)
  vim.bo[b].bufhidden='wipe'
  api.nvim_buf_set_lines(b,0,-1,false,lines)
  vim.bo[b].modifiable=false
  local width=math.max(40,unpack(vim.tbl_map(vim.fn.strdisplaywidth,lines)))+3
  width=math.min(width,vim.o.columns-4)
  local height=math.min(#lines,math.max(1,vim.o.lines-5))
  local w=api.nvim_open_win(b,true,{
    relative='editor',style='minimal',border='rounded',width=width,height=height,
    row=math.max(0,math.floor((vim.o.lines-height-3)/2)),col=math.floor((vim.o.columns-width)/2),
    title=' Git Reader  ·  '..title..' ', title_pos='center',
    footer=' ? Quickstart   gh / q / Esc 关闭 ',footer_pos='right',
  })
  vim.wo[w].wrap=true
  vim.wo[w].cursorline=false
  for i,line in ipairs(lines) do
    if marks[i] then
      api.nvim_buf_add_highlight(b,-1,'Title',i-1,0,-1)
    else
      api.nvim_buf_add_highlight(b,-1,'Special',i-1,4,17)
    end
  end
  local function close()
    if api.nvim_win_is_valid(w) then api.nvim_win_close(w,true) end
  end
  for _,key in ipairs({'q','gh','<Esc>'}) do vim.keymap.set('n',key,close,{buffer=b,nowait=true}) end
  vim.keymap.set('n','?',function()
    close()
    vim.cmd.help('git-reader-quickstart')
  end,{buffer=b,nowait=true,desc='Git Reader · Quickstart'})
  api.nvim_create_autocmd('WinLeave',{buffer=b,once=true,callback=function() vim.schedule(close) end})
end

function M.bind(buf,title,groups)
  for _,group in ipairs(groups) do
    for i=2,#group do
      local key,text,cb=unpack(group[i])
      if cb then
        vim.keymap.set('n',key,cb,{buffer=buf,nowait=true,silent=true,desc=text or key})
      end
    end
  end
  vim.keymap.set('n','gh',function() show(title,groups) end,{buffer=buf,nowait=true,desc='Git Reader · 速查'})
end
return M
