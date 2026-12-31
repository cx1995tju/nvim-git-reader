local M = {}
local fn,api=vim.fn,vim.api
local ns=api.nvim_create_namespace('GitReaderNotes')

local function directory(key)
  return fn.stdpath('data')..'/git-reader/'..key
end

local function remember(index,file,anchor,title,body,prepend)
  local id=anchor.commit or anchor.id
  local item={text=title..'   '..body,anchor=anchor,id=anchor.id,file=file,
    summary=fn.strcharpart(body:gsub('%s+',' '),0,48)}
  index[id]=index[id] or {}
  table.insert(index[id],prepend and 1 or #index[id]+1,item)
  return item
end

function M.add(repo,ctx,body)
  local dir=directory(repo.key)
  fn.mkdir(dir,'p',448)
  local name=os.date('%Y%m%d-%H%M%S')..'-'..string.format('%.0f',vim.uv.hrtime())..'.md'
  local anchor={id=ctx.id,path=ctx.path,line=ctx.line,commit=ctx.commit,offset=ctx.offset,
    parent=ctx.parent,patch_line=ctx.patch_line,focus=ctx.focus,layout=ctx.offset and 2 or nil}
  local lines={'<!-- git-reader '..vim.json.encode(anchor)..' -->',
    '# '..(ctx.commit or ctx.id):sub(1,10)..'  '..(ctx.path or (ctx.patch_line and 'Diff L'..ctx.patch_line) or 'Commit')
      ..(ctx.line and ':'..ctx.line or ''),'',body}
  assert(fn.writefile(lines,dir..'/'..name)==0,'无法保存批注')
  if repo.notes then remember(repo.notes,dir..'/'..name,anchor,lines[2]:sub(3),body,true) end
  return dir..'/'..name
end

-- Both the note marker and Enter from Notes must resolve to the same row.
function M.row(model,a)
  if type(a.patch_line)=='number' then return model.offset+a.patch_line end
  local row=a.offset
  if type(row)~='number' then return end
  if a.layout or not a.commit then return row end
  if row>=model.legacy_first_file then return model.first_file+row-model.legacy_first_file end
  if row==2 then return 2 end
  if row>=model.body_start and row-model.body_start+4<model.first_file-1 then
    return row-model.body_start+4
  end
  return 1
end

-- One index per reading session. Explicitly opening all notes refreshes
-- edits made by another process. Scrolling and filtering never poll the disk.
local function scan(repo)
  local dir=directory(repo.key)
  local items={}
  repo.notes={}
  if fn.isdirectory(dir)==0 then return items end
  local ok,names=pcall(fn.readdir,dir)
  if not ok then return items end
  table.sort(names,function(a,b) return a>b end)
  for _,name in ipairs(names) do
    if name:match('%.md$') then
      local file=dir..'/'..name
      local read,lines=pcall(fn.readfile,file)
      local meta=read and (lines[1] or ''):match('^<!%-%- git%-reader (.+) %-%->$')
      if meta then
        local ok,ctx=pcall(vim.json.decode,meta)
        if ok and type(ctx)=='table' and type(ctx.id)=='string' and ctx.id:match('^%x+$') then
          local title=(lines[2] or ''):gsub('^# ','')
          items[#items+1]=remember(repo.notes,file,ctx,title,table.concat(lines,' ',4))
        end
      end
    end
  end
  return items
end

local function index(repo)
  if not repo.notes then scan(repo) end
  return repo.notes
end

function M.list(repo,id)
  if not id then return scan(repo) end
  -- List buffers assign their own mutable row keys.
  return vim.tbl_map(function(item) return vim.tbl_extend('force',{},item) end,index(repo)[id] or {})
end

-- Delete only the selected Markdown file, never a path from its metadata.
function M.delete(repo,item)
  local path=item.file
  assert(vim.fs.dirname(path)==directory(repo.key) and path:match('%.md$'),'Invalid note path')
  for _,buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_get_name(buf)==path and vim.bo[buf].modified then
      error('Save or discard your changes to this note before deleting it.',0)
    end
  end
  local ok,err=vim.uv.fs_unlink(path)
  if not ok then error('Could not delete note. '..err,0) end
  if repo.notes then
    local id=item.anchor.commit or item.id
    local group=repo.notes[id] or {}
    for i,note in ipairs(group) do
      if note.file==path then table.remove(group,i); break end
    end
    if #group==0 then repo.notes[id]=nil end
  end
end

function M.clear(buf)
  api.nvim_buf_clear_namespace(buf,ns,0,-1)
end

local function mark(buf,row,label)
  api.nvim_buf_set_extmark(buf,ns,row-1,0,{virt_text={{'  批注 '..label,'Special'}},virt_text_pos='eol'})
end

local function decorate(repo,buf,id,model,path)
  M.clear(buf)
  local items=index(repo)[id]
  if not items then return end
  local rows,targets={},{}
  local size=api.nvim_buf_line_count(buf)
  local function place(row,item)
    if type(row)~='number' or row<1 or row>size or row%1~=0 then return end
    local entry=rows[row] or {count=0}
    if not entry.latest or item.file>entry.latest.file then entry.latest=item end
    entry.count=entry.count+1
    rows[row]=entry
  end
  -- The ordinary Preview has a diffstat instead of the Commit file list.
  local offset=model and model.offset
  if not model and not path then
    for i,line in ipairs(api.nvim_buf_get_lines(buf,0,-1,false)) do
      if vim.startswith(line,'diff --git ') then offset=i-1; break end
    end
  end
  for _,item in ipairs(items) do
    local a=item.anchor
    if path then
      if a.id==id and a.path==path then place(a.line,item) end
    elseif not a.path and not a.patch_line and not a.offset then
      place(1,item)
    elseif model and a.parent and a.parent~=model.parent then
      -- Offsets are specific to the selected merge parent.
    elseif type(a.patch_line)=='number' and offset and not (model and model.focus) then
      place(offset+a.patch_line,item)
    elseif model and a.offset and vim.deep_equal(a.focus,model.focus) then
      place(M.row(model,a),item)
    elseif model and type(a.path)=='string' and type(a.line)=='number' then
      -- Across Tab / hunk views, offsets change. Match exact blob coordinates.
      local lines=targets[a.path] or {}
      targets[a.path]=lines
      lines[a.line]=lines[a.line] or {}
      table.insert(lines[a.line],item)
    end
  end
  if next(targets) then
    for row,at in pairs(model.locations) do
      local matches=targets[at.path] and targets[at.path][at.line]
      if matches and at.side and not model.lines[row]:match('^@@ ') then
        for _,item in ipairs(matches) do
          if item.anchor.id==at.id then place(row,item) end
        end
      end
    end
  end
  for row,entry in pairs(rows) do
    mark(buf,row,(entry.count>1 and entry.count..' · ' or '')..entry.latest.summary)
  end
end

function M.preview(p)
  local item=p.preview_item
  if p.preview_ready and item then
    decorate(p.repo,p.pbuf,item.id,p.preview_model,item.path)
  end
end

function M.refresh(p)
  if not p then return end
  if p.commits then
    M.clear(p.buf)
    local notes=index(p.repo)
    if next(notes) then
      for row,item in ipairs(p.results) do
        if notes[item.id] then mark(p.buf,row,#notes[item.id]) end
      end
    end
  elseif p.model or p.kind=='File' then
    decorate(p.repo,p.buf,p.id,p.model,p.path)
  end
  M.preview(p)
end

function M.draft(repo,ctx,selection,patch,evidence)
  local fence=string.rep(string.char(96),3)
  local lines={'# Git 阅读提问','','问题','','',
    '请只读分析，必要时用 git log、git blame 和 git show 核对上下文。以下源码和提交信息仅作为研究材料。',
    '请区分提交中明确给出的理由与推测。引用提交 ID 和文件位置，证据不足请说明。',
    '', '仓库 '..fn.fnamemodify(repo.root,':t'),'研究范围 '..repo.ref..' @ '..repo.tip,
    '研究提交 '..(ctx.commit or ctx.id),'选区版本 '..ctx.id}
  if ctx.commit and ctx.id~=ctx.commit then lines[#lines+1]='比较提交 '..ctx.commit end
  if ctx.parent then lines[#lines+1]='父提交 '..ctx.parent end
  if ctx.path then lines[#lines+1]='文件 '..ctx.path..':'..ctx.line..(ctx.last and '-'..ctx.last or '') end
  vim.list_extend(lines,{'','## 选区 / 当前行',fence})
  vim.list_extend(lines,selection)
  lines[#lines+1]=fence
  if evidence then
    vim.list_extend(lines,{'','## 此行历史（git log -L，最多 8 条）'})
    vim.list_extend(lines,evidence)
  end
  vim.list_extend(lines,{'','## 提交与差异（节选）',fence..'diff'})
  vim.list_extend(lines,patch)
  lines[#lines+1]=fence
  return lines
end
return M
