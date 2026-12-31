local M = {}
local fn = vim.fn

-- Use argv throughout: paths, subjects and ref names are never shell programs.
local function command(root, args)
  local argv = { 'git', '--no-pager', '--literal-pathspecs', '-C', root, '-c', 'color.ui=false' }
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

function M.job(root, args, callback, limit)
  local opts, proc, prefix, truncated = {}, nil, '', false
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

local fmt = '--format=%H%x09%cs%x09%an%x09%s'
function M.log(ref, path, range, skip, count)
  local args = { 'log', '--no-show-signature', '--no-patch', fmt,
    '--skip=' .. skip, '-n', tostring(count) }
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
      items[#items+1] = { id = id, text = text, search = id .. ' ' .. subject .. ' ' .. author }
    end
  end
  return items
end

function M.meta(id)
  return { 'show', '-s', '--no-show-signature', '--format=%P%ncommit %H%n%an  ·  %ai%n%n%B', id, '--' }
end

function M.patch(id, parent)
  local args = { 'diff-tree', '-r', '--root', '-M', '--raw', '-z', '-p', '--no-commit-id',
    '--no-ext-diff', '--no-textconv', '--no-color', '--no-relative', '--src-prefix=a/', '--dst-prefix=b/' }
  if parent then args[#args+1] = parent end
  return vim.list_extend(args, { id, '--' })
end

-- Parse -z raw records instead of guessing filenames from quoted diff headers.
function M.parse(data, id, parent)
  local files, locations, lines = {}, {}, {}
  if data == '' then return files, locations, lines end
  local split = assert(data:find('\0\0', 1, true), '无法解析 Git diff-tree')
  local tokens = vim.split(data:sub(1, split-1), '\0', { plain=true })
  local i = 1
  while i <= #tokens do
    local status = assert(tokens[i]:match(' (%u)%d*$'))
    local old, new = tokens[i+1], tokens[i+1]
    i = i + 2
    if status == 'R' or status == 'C' then new = tokens[i]; i = i + 1 end
    local deleted = status == 'D'
    files[#files+1] = { id = deleted and parent or id, path = deleted and old or new,
      old = old, new = new, status = status, line = 1,
      text = status .. '  ' .. (old ~= new and (old .. ' → ') or '') .. new }
  end
  local file, oldline, newline, n = nil, nil, nil, 0
  for line in data:sub(split+2):gmatch('([^\n]*)\n') do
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
  return files, locations, lines
end

-- Reverse blame reports the last surviving commit. Its "previous" field in
-- reverse traversal identifies the successor to inspect, not proof of deletion.
function M.successors(data, endpoint)
  local items, seen, last = {}, {}, nil
  for line in data:gmatch('[^\n]+') do
    local hash = line:match('^(%x+) %d+ %d+')
    if hash then last = hash end
    local nextid, path = line:match('^previous (%x+) (.+)')
    if nextid and last and last ~= endpoint and not seen[nextid] then
      seen[nextid] = true
      items[#items+1] = { id=nextid, text=nextid:sub(1,10) .. '  修改或删除候选  ·  ' ..
        path .. '  ·  最后保留 ' .. last:sub(1,10) }
    end
  end
  return items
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
