local M = {}
local fn = vim.fn

-- Use argv throughout: paths, subjects and ref names are never shell programs.
local function command(root, args)
  local argv = { 'git', '--no-pager', '--literal-pathspecs', '-C', root, '-c', 'color.ui=false', '-c', 'core.quotePath=false' }
  return vim.list_extend(argv, args)
end

function M.read(root, args, optional)
  local r = vim.system(command(root, args)):wait(5000)
  if r.code ~= 0 then
    if optional then return end
    error(vim.trim(r.stderr or '') ~= '' and vim.trim(r.stderr) or 'Git 查询失败', 0)
  end
  return (r.stdout:gsub('\n$', ''))
end

function M.job(root, args, callback, limit, stdin)
  local opts, proc, prefix, truncated = {stdin=stdin}, nil, '', false
  if limit then
    -- Bound the preview before buffering a large blob or patch in Neovim.
    opts.stdout = function(_, chunk)
      if not chunk or truncated then return end
      prefix = prefix .. chunk:sub(1, limit - #prefix)
      if #prefix == limit then
        truncated = true
        pcall(proc.kill, proc, 15)
      end
    end
  end
  proc = vim.system(command(root, args), opts, vim.schedule_wrap(function(r)
    local err = not truncated and r.code ~= 0 and ('Git: ' .. vim.trim(r.stderr or '') .. ' (' .. r.code .. ')') or nil
    callback(limit and prefix or r.stdout or '', err)
  end))
  return proc
end

function M.resolve(root, ref)
  return M.read(root, { 'rev-parse', '--verify', '--end-of-options', ref .. '^{commit}' })
end

function M.repo(dir)
  local root = M.read(dir, { 'rev-parse', '--show-toplevel' })
  local common = M.read(root, { 'rev-parse', '--path-format=absolute', '--git-common-dir' })
  return root, fn.sha256(vim.uv.fs_realpath(common) or common):sub(1, 20)
end

local fmt = '%H%x09%cs%x09%an%x09%s'
function M.log(ref, path, range, skip, count, focused)
  local args = { 'log', '--no-show-signature',
    '--skip=' .. skip, '-n', tostring(count) }
  if focused then
    vim.list_extend(args, { '--format=%x00'..fmt, '-M', '--no-ext-diff', '--no-textconv',
      '--src-prefix=a/', '--dst-prefix=b/', '--no-relative' })
    if not range then vim.list_extend(args, { '--name-status', '-z' }) end
  else
    vim.list_extend(args, { '--no-patch', '--format='..fmt })
  end
  if path and range then
    vim.list_extend(args, { '-L', range .. ':' .. path, ref })
  elseif path then
    vim.list_extend(args, { '--follow', ref, '--', path })
  else
    vim.list_extend(args, { ref, '--' })
  end
  return args
end

function M.commits(data)
  local items = {}
  for line in data:gmatch('[^\n]+') do
    local id, date, author, subject = line:match('^(%x+)\t(.-)\t(.-)\t(.*)$')
    if id then
      local text = id:sub(1, 10) .. '  ' .. date .. '  ' .. subject .. '  · ' .. author
      items[#items+1] = { id = id, date = date, text = text, search = id .. ' ' .. subject .. ' ' .. author }
    end
  end
  return items
end

-- Git quotes special characters in -L and porcelain blame even with quotePath off.
local function unquote(path)
  if not path or path:sub(1,1) ~= '"' then return path end
  local escapes = { a='\a', b='\b', t='\t', n='\n', v='\v', f='\f', r='\r' }
  return (path:sub(2,-2):gsub('\\(.)', function(c) return escapes[c] or c end))
end

-- Incremental blame emits ranges out of order, without repeating the source
-- text. Metadata is per commit, but filenames and original line numbers are
-- per range (including revisions before a rename).
function M.blame(data)
  local rows,commits={},{}
  local group,meta
  for line in data:gmatch('[^\n]+') do
    local id,original,first,count=line:match('^(%x+) (%d+) (%d+) (%d+)$')
    if id then
      meta=commits[id] or {}
      commits[id]=meta
      group={id=id,first=tonumber(first),count=tonumber(count),offset=tonumber(original)-tonumber(first)}
    elseif group then
      local key,value=line:match('^(%S+) (.*)$')
      if key=='author' then meta.author=value:gsub('%c',' ')
      elseif key=='committer-time' then meta.time=tonumber(value)
      elseif key=='committer-tz' then
        local sign,h,m=value:match('^([+-])(%d%d)(%d%d)$')
        -- Match git log %cs even when the reader is in another time zone.
        local offset=(tonumber(h)*60+tonumber(m))*(sign=='-' and -60 or 60)
        meta.date=os.date('!%Y-%m-%d',meta.time+offset)
      elseif key=='filename' then
        group.path=unquote(value)
        group.uncommitted=group.id:match('^0+$')~=nil
        group.text=group.uncommitted and 'Uncommitted' or meta.date..'  '..group.id:sub(1,10)..'  '..meta.author
        for n=group.first,group.first+group.count-1 do rows[n]=group end
        group=nil
      end
    end
  end
  return rows
end

local function line_focus(patch, fallback)
  local header = patch:match('^(.-)\n@@ ') or patch
  local old = unquote(header:match('\n%-%-%- ([^\n]+)'))
  local new = unquote(header:match('\n%+%+%+ ([^\n]+)'))
  old = old and old:match('^a/(.-)\t?$')
  new = new and new:match('^b/(.-)\t?$')
  local focus = { path=new or old or fallback, old=old, ranges={} }
  -- -L can cover several disconnected changes in one range. Use the
  -- first added line of each block, or its first removal for pure deletions.
  local a,b,block
  for line in patch:gmatch('[^\n]+') do
    local mark=line:sub(1,1)
    if line:match('^@@ ') then
      a,b=line:match('^@@ %-(%d+)[^ ]* %+(%d+)')
      a,b,block=tonumber(a),tonumber(b),nil
    elseif a and mark==' ' then
      a,b,block=a+1,b+1,nil
    elseif a and (mark=='-' or mark=='+') then
      if not block then
        block={side='parent',line=a}
        table.insert(focus.ranges,block)
      end
      if mark=='-' then a=a+1
      else
        if block.side=='parent' then block.side,block.line='commit',b end
        b=b+1
      end
    end
  end
  return focus
end

-- Keep each row independent of list order, including after fuzzy filtering.
function M.history(data, path, range)
  if not path then return M.commits(data) end
  local items = {}
  local separator = range and '\0' or '\0\0'
  for _,record in ipairs(vim.split(data:sub(2), separator, {plain=true,trimempty=true})) do
    local header,body = record:match('^([^\n%z]+)[\n%z](.*)$')
    local item = M.commits(header or record)[1]
    if item then
      if range then
        item.focus = line_focus(body or '', path)
      else
        local tokens = vim.split(body or '', '\0', {plain=true})
        local status,old,new = tokens[1]:match('%u'),tokens[2],tokens[3]
        local rename = status=='R' or status=='C'
        item.focus = { path=rename and new or old or path, old=old, deleted=status=='D' }
      end
      table.insert(items,item)
    end
  end
  return items
end

function M.meta(id)
  return { 'show', '-s', '--no-show-signature', '--format=%P%ncommit %H%n%an  ·  %ai%n%n%B', id, '--' }
end

function M.patch(id, parent, paths)
  local args = { 'diff-tree', '-r', '--root', '-M', '--raw', '-z', '--no-commit-id',
    '--no-ext-diff', '--no-textconv', '--no-color', '--no-relative', '--src-prefix=a/', '--dst-prefix=b/' }
  if paths ~= false then args[#args+1] = '-p' end
  if parent then args[#args+1] = parent end
  vim.list_extend(args, { id, '--' })
  return vim.list_extend(args, paths or {})
end

-- Parse -z raw records instead of guessing filenames from quoted diff headers.
local function records(tokens,id,parent,bounded)
  local files = {}
  local i = 1
  while i < #tokens and tokens[i]:sub(1,1)==':' do
    local status = assert(tokens[i]:match(' (%u)%d*$'))
    local old, new = tokens[i+1], tokens[i+1]
    i = i + 2
    if status == 'R' or status == 'C' then new = tokens[i]; i = i + 1 end
    if not new or (bounded and i>#tokens) then break end
    local deleted = status == 'D'
    files[#files+1] = { id = deleted and parent or id, path = deleted and old or new,
      old = old, new = new, status = status, line = 1,
      text = status .. '  ' .. (old ~= new and (old .. ' → ') or '') .. new }
  end
  return files,i
end

function M.files(raw,id,parent)
  local files=records(vim.split(raw,'\0',{plain=true}),id,parent)
  return files
end

local function patch_lines(data,files,id,parent)
  local locations,lines = {},{}
  local file, oldline, newline, n = nil, nil, nil, 0
  for line in data:gmatch('([^\n]*)\n') do
    if line:match('^diff %-%-git ') then
      n = n + 1
      file, oldline, newline = files[n], nil, nil
    end
    lines[#lines+1] = line
    if file then
      local a,b = line:match('^@@ %-(%d+)[^ ]* %+(%d+)')
      if a then oldline, newline = tonumber(a), tonumber(b) end
      local mark = line:sub(1,1)
      if oldline and (mark == '+' or mark == '-' or mark == ' ' or a) then
        local old = mark == '-' or file.status == 'D'
        locations[#lines] = { id = old and parent or id, path = old and file.old or file.new,
          line = math.max(1, old and oldline or newline), side = old and 'parent' or 'commit' }
        if not a then
          if mark ~= '+' then oldline = oldline + 1 end
          if mark ~= '-' then newline = newline + 1 end
        end
      else
        locations[#lines] = file
      end
    end
  end
  return locations,lines
end

function M.parse(data, id, parent)
  if data == '' then return {}, {}, {} end
  local split = assert(data:find('\0\0', 1, true), '无法解析 Git diff-tree')
  local files = M.files(data:sub(1,split-1),id,parent)
  return files,patch_lines(data:sub(split+2),files,id,parent)
end

-- --raw -z, --stat and the patch use the same file order. A displayed
-- diffstat path can be abbreviated, quoted or a compressed rename.
function M.preview(data,id)
  local parents,header,body=data:match('^([^%z]*)%z([^%z]*)%z(.*)$')
  if not parents then return vim.split(data:gsub('%z',' '),'\n',{plain=true}),{} end
  local parent=parents:match('^%x+')
  local lines=vim.split(header,'\n',{plain=true})
  local tokens=vim.split(body:gsub('^%-%-%-\n',''),'\0',{plain=true})
  local files,i=records(tokens,id,parent,true)
  local locations={}
  if #files==0 then return lines,locations end
  lines[#lines+1]='---'
  if not tokens[i+1] then
    -- A bounded preview can end inside the raw file list or diffstat.
    for _,file in ipairs(files) do
      lines[#lines+1]=file.text:gsub('%c',' ')
      locations[#lines]=file
    end
    return lines,locations
  end
  local start=#lines
  vim.list_extend(lines,vim.split(tokens[i],'\n',{plain=true}))
  for n,file in ipairs(files) do
    if not (lines[start+n] or ''):find(' | ',1,true) then break end
    locations[start+n]=file
  end
  local patch=tokens[i+1]:match('^(.*\n)') or ''
  local at,diff=patch_lines(patch,files,id,parent)
  for n,line in ipairs(diff) do
    lines[#lines+1]=line
    locations[#lines]=at[n]
  end
  return lines,locations
end

-- Reverse blame reports the last surviving commit. Its "previous" field in
-- reverse traversal identifies the successor to inspect, not proof of deletion.
function M.successors(data, endpoint)
  local items, seen, missing = {}, {}, {}
  local last, number, nextid, path
  for line in data:gmatch('[^\n]+') do
    if line:match('^%x+ ') then
      last,number = line:match('^(%x+) (%d+) %d+')
      nextid,path = nil,nil
    elseif line:match('^previous ') then
      nextid,path = line:match('^previous (%x+) (.+)')
      path = unquote(path)
    elseif line:match('^filename ') and last and last~=endpoint then
      local old=unquote(line:sub(10))
      local key=nextid or last..':'..old
      if not seen[key] then
        local focus={path=path or old, old=old, parent=last, ranges={}}
        seen[key]=focus
        if nextid then
          items[#items+1]=M.candidate(nextid,focus)
        else
          -- Whole-file deletion leaves no "previous" in reverse blame.
          missing[#missing+1]=focus
        end
      end
      table.insert(seen[key].ranges,{side='parent',line=tonumber(number)})
    end
  end
  return items,missing
end

function M.candidate(id,focus)
  return {id=id, focus=focus, text=id:sub(1,10)..'  修改或删除候选  ·  '..
    focus.path..'  ·  最后保留 '..focus.parent:sub(1,10)}
end

function M.worktree(repo, id, callback)
  local base = M.worktree_dir
  if type(base)=='function' then base=base(repo.root) end
  local suffix = '/' .. repo.key .. '/' .. id
  local default = fn.stdpath('cache') .. '/git-reader'
  local path = (base or default) .. suffix
  -- Continue to validate and reuse existing checkouts after a cache change.
  if base and not vim.uv.fs_stat(path) and vim.uv.fs_stat(default .. suffix) then
    path = default .. suffix
  end
  if vim.uv.fs_stat(path) then
    local head = M.read(path, { 'rev-parse', '--verify', 'HEAD' }, true)
    if head ~= id or not vim.uv.fs_stat(path .. '/.git') or
       M.read(path, { 'symbolic-ref', '-q', 'HEAD' }, true) then
      error('阅读目录版本不匹配，已保留原目录 ' .. path, 0)
    end
    local root, key = M.repo(path)
    assert(key == repo.key and vim.uv.fs_realpath(root) == vim.uv.fs_realpath(path), '阅读目录不属于当前仓库')
    return M.job(path, { 'status', '--porcelain', '--untracked-files=normal' }, function(out, err)
      if out ~= '' then err = '阅读目录有修改，已保留现场 ' .. path end
      callback(path, err)
    end)
  end
  fn.mkdir(vim.fs.dirname(path), 'p', 448)
  return M.job(repo.root, { 'worktree','add','--quiet','--detach',path,id },
    function(_,err) callback(path,err) end)
end

return M
