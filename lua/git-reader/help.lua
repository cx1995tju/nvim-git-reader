local api = vim.api
local M = {}

local aliases = {['<Tab>']='Tab', ['<CR>']='Enter', ['<C-u>']='Ctrl-U'}
local names = {
  History='提交历史', ['File History']='文件历史', Evolution='行演进',
  Commit='提交详情', File='只读文件', Preview='右侧预览', Changes='变更文件',
  Files='版本文件', Notes='批注', Draft='AI 草稿', Path='阅读路径',
}
local function visible(key,p)
  if not p then return true end
  if key=='Ctrl-W l' then return p.pwin~=nil end
  if key=='<C-u>' then return p.query~='' end
  if key=='L' and p.commits then return p.more end
  if key=='P' then return p.parents and #p.parents>1 end
  if (key=='J' or key=='K') and p.kind=='Commit' then return p.list~=nil end
  return true
end

-- Each cell is one action. Derive it from the same definitions as the maps.
local function labels(groups,p)
  local rows,keys,widths={},{0,0},{0,0}
  local leader=vim.g.mapleader or string.char(92)
  for _,group in ipairs(groups) do
    local cells={}
    for i=2,#group do
      local key,text,cb=unpack(group[i])
      -- Configurations can scope or remove the global prefix mappings.
      local mapped=cb or key:match('^Ctrl%-W') or vim.fn.maparg(key,'n')~=''
      if text and mapped and visible(key,p) then
        key=aliases[key] or key:gsub('<leader>',function() return leader==' ' and 'Space ' or leader end)
        if key=='b' then key='b / q' end
        local col=#cells%2+1
        keys[col]=math.max(keys[col],vim.fn.strdisplaywidth(key))
        widths[col]=math.max(widths[col],vim.fn.strdisplaywidth(text))
        cells[#cells+1]={key,text}
      end
    end
    if #cells>0 then rows[#rows+1]={name=group[1],cells=cells} end
  end
  local right=4+keys[1]+2+widths[1]+5
  local wide=right+keys[2]+2+widths[2]+3<=vim.o.columns-4
  if not wide then keys[1]=math.max(unpack(keys)) end
  local lines,marks={},{}
  for _,group in ipairs(rows) do
    marks[#marks+1]={'Title',#lines,0,-1}
    lines[#lines+1]='  '..group.name
    for i,cell in ipairs(group.cells) do
      local col=wide and i%2==0 and 2 or 1
      if col==1 then lines[#lines+1]='    '
      else lines[#lines]=lines[#lines]..string.rep(' ',right-vim.fn.strdisplaywidth(lines[#lines])) end
      local start=#lines[#lines]
      local key,text=unpack(cell)
      marks[#marks+1]={'Special',#lines-1,start,start+#key}
      lines[#lines]=lines[#lines]..key..string.rep(' ',keys[col]-vim.fn.strdisplaywidth(key)+2)..text
    end
  end
  return lines,marks
end

local function show(title,groups,p)
  local lines,marks=labels(groups,p)
  local b=api.nvim_create_buf(false,true)
  vim.bo[b].bufhidden='wipe'
  api.nvim_buf_set_lines(b,0,-1,false,lines)
  vim.bo[b].modifiable=false
  local width=math.max(40,unpack(vim.tbl_map(vim.fn.strdisplaywidth,lines)))+3
  width=math.min(width,vim.o.columns-4)
  local height=math.min(#lines,math.max(1,vim.o.lines-5))
  local heading=' '..title..' · '..(names[title] or 'Git Reader')..' '
  if vim.fn.strdisplaywidth(heading)>width then heading=' '..title..' ' end
  local w=api.nvim_open_win(b,true,{
    relative='editor',style='minimal',border='rounded',width=width,height=height,
    row=math.max(0,math.floor((vim.o.lines-height-3)/2)),col=math.floor((vim.o.columns-width)/2),
    title=heading, title_pos='center',
    footer=' ? Quickstart     q 关闭速查 ',footer_pos='right',
  })
  vim.wo[w].wrap=true
  vim.wo[w].cursorline=false
  for _,mark in ipairs(marks) do api.nvim_buf_add_highlight(b,-1,unpack(mark)) end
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

function M.bind(buf,title,groups,p)
  for _,group in ipairs(groups) do
    for i=2,#group do
      local key,text,cb=unpack(group[i])
      if cb then
        vim.keymap.set('n',key,cb,{buffer=buf,nowait=true,silent=true,desc=text or key})
      end
    end
  end
  vim.keymap.set('n','gh',function() show(title,groups,p) end,{buffer=buf,nowait=true,desc='Git Reader · 速查'})
end
return M
