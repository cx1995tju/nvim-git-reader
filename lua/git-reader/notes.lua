local M = {}
local fn=vim.fn

local function directory(key)
  return fn.stdpath('data')..'/git-reader/'..key
end

function M.add(repo,ctx,body)
  local dir=directory(repo.key)
  fn.mkdir(dir,'p',448)
  local name=os.date('%Y%m%d-%H%M%S')..'-'..string.format('%.0f',vim.uv.hrtime())..'.md'
  local anchor={id=ctx.id,path=ctx.path,line=ctx.line,commit=ctx.commit,offset=ctx.offset,
    parent=ctx.parent,patch_line=ctx.patch_line,focus=ctx.focus}
  local lines={'<!-- git-reader '..vim.json.encode(anchor)..' -->',
    '# '..(ctx.commit or ctx.id):sub(1,10)..'  '..(ctx.path or (ctx.patch_line and 'Diff L'..ctx.patch_line) or 'Commit')
      ..(ctx.line and ':'..ctx.line or ''),'',body}
  assert(fn.writefile(lines,dir..'/'..name)==0,'无法保存批注')
  return dir..'/'..name
end

function M.list(repo)
  local dir=directory(repo.key)
  local items={}
  if fn.isdirectory(dir)==0 then return items end
  local names=fn.readdir(dir)
  table.sort(names,function(a,b) return a>b end)
  for _,name in ipairs(names) do
    if name:match('%.md$') then
      local file=dir..'/'..name
      local lines=fn.readfile(file)
      local meta=(lines[1] or ''):match('^<!%-%- git%-reader (.+) %-%->$')
      if meta then
        local ok,ctx=pcall(vim.json.decode,meta)
        if ok and type(ctx)=='table' and type(ctx.id)=='string' and ctx.id:match('^%x+$') then
          local title=(lines[2] or ''):gsub('^# ','')..'   '..table.concat(lines,' ',4)
          items[#items+1]={text=title,anchor=ctx,id=ctx.id,file=file}
        end
      end
    end
  end
  return items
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
