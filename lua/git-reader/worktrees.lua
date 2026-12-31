local api,fn,uv=vim.api,vim.fn,vim.uv
local git=require('git-reader.git')
local M={}
local active,pending={},{}
local max_active,max_cached,base

function M.configure(opts)
  local limits=opts.worktree or {}
  max_active,max_cached=limits.max_active or 3,limits.max_cached or 5
  for _,v in ipairs({max_active,max_cached}) do
    assert(type(v)=='number' and v>=1 and v%1==0,'Worktree limits must be positive integers')
  end
  base=opts.worktree_dir
end

-- Present a user-facing refusal without a Lua filename or line number.
local function check(ok,message)
  if not ok then error(message,0) end
end

local function token(r,id) return r.key..'/'..id end
local function real(path) return uv.fs_realpath(path) or vim.fs.normalize(path) end

-- Ownership lasts for the lifetime of the tab, even if the user forks
-- the history or another reader session temporarily visits this checkout.
function M.tab(r,id)
  local item=active[token(r,id)]
  if item and api.nvim_tabpage_is_valid(item.tab) then return item.tab end
end

function M.attach(r,id,t,root)
  active[token(r,id)]={id=id,tab=t,root=root,owner=r}
end

function M.for_tab(t)
  for _,item in pairs(active) do
    if item.tab==t and api.nvim_tabpage_is_valid(t) then return item end
  end
end

function M.count()
  local n=0
  for key,item in pairs(active) do
    if api.nvim_tabpage_is_valid(item.tab) then n=n+1 else active[key]=nil end
  end
  return n,max_active
end

-- Only consider linked worktrees in Git Reader's per-repo namespace.
-- Git's NUL-separated inventory preserves spaces, tabs and newlines in paths.
function M.inventory(r)
  local raw=git.read(r.root,{'worktree','list','--porcelain','-z'})
  local primary=raw:match('^worktree ([^%z]+)')
  local default=fn.stdpath('cache')..'/git-reader'
  local dir=base
  if type(dir)=='function' then dir=dir(primary or r.root) end
  local dest=(dir or default)..'/'..r.key
  local allowed={[real(dest)]=true,[real(default..'/'..r.key)]=true}
  local inv={items={},by_id={},dir=dest,active=M.count()}
  for block in raw:gmatch('(.-)%z%z') do
    local path,head=block:match('^worktree ([^%z]+)%zHEAD (%x+)')
    if path and path~=primary and allowed[vim.fs.dirname(path)] and
        vim.fs.basename(path)==head and block:find('%zdetached') and uv.fs_stat(path) then
      local tab=M.tab(r,head)
      local item={id=head,root=path,tab=tab,state=tab and 'Active' or 'Cached',
        locked=block:find('%zlocked')~=nil}
      inv.by_id[head]=item
      table.insert(inv.items,item)
    end
  end
  inv.label=('Active %d/%d  Cached %d/%d'):format(inv.active,max_active,#inv.items,max_cached)
  return inv
end

local function validate(r,item)
  local path=item.root
  local link=uv.fs_lstat(path..'/.git')
  check(link and link.type=='file' and real(path)==path,'Invalid Worktree directory')
  local root,key=git.repo(path)
  check(key==r.key and real(root)==path and git.resolve(path,'HEAD')==item.id
    and not git.read(path,{'symbolic-ref','-q','HEAD'},true),'Worktree revision or repository changed')
end

-- Reserve capacity while Git runs. An Agent uses a checkout but no Source tab.
function M.acquire(r,id,done,source)
  check(id:match('^%x+$') and (#id==40 or #id==64),'Invalid revision')
  local key=token(r,id)
  check(not pending[key],'Worktree is busy')
  local inv=M.inventory(r)
  local item=inv.by_id[id]
  local used,cached=inv.active,#inv.items
  for k,req in pairs(pending) do
    if req.tab and not active[k] then used=used+1 end
    if req.key==r.key and not inv.by_id[req.id] then cached=cached+1 end
  end
  if source and not M.tab(r,id) and used>=max_active then
    error(('Active limit (%d/%d). Use x in History or :GitReaderWorktrees.'):format(used,max_active),0)
  end
  if not item and cached>=max_cached then
    error(('Cache limit (%d/%d). Use X in :GitReaderWorktrees.'):format(cached,max_cached),0)
  end
  local path=item and item.root or inv.dir..'/'..id
  local args,cwd
  if item then
    validate(r,item)
    args,cwd={'status','--porcelain','--untracked-files=normal'},path
  else
    check(not uv.fs_lstat(path),'Unrecognized checkout at '..path)
    fn.mkdir(inv.dir,'p',448)
    args,cwd={'worktree','add','--quiet','--detach',path,id},r.root
  end
  pending[key]={key=r.key,id=id,tab=source}
  local ok,job=pcall(git.job,cwd,args,function(out,err)
    pending[key]=nil
    if item and not err and out~='' then err='Worktree has changes: '..path end
    done(real(path),err)
  end)
  if not ok then pending[key]=nil;error(job,0) end
  return job
end

local function check_buffers(item,remove)
  local tab=item.tab
  for _,buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and (remove or vim.bo[buf].modified) then
      local name=api.nvim_buf_get_name(buf)
      local inside=vim.startswith(name,item.root..'/') or
        (name~='' and vim.bo[buf].buftype=='' and vim.startswith(real(name),item.root..'/'))
      if remove then
        check(vim.b[buf].git_reader_agent_root~=item.root,'An Agent is using this Worktree')
      end
      if inside then
        check(not vim.bo[buf].modified,'Save or discard edits before releasing this Worktree')
        if remove then
          for _,w in ipairs(fn.win_findbuf(buf)) do
            check(api.nvim_win_get_tabpage(w)==tab,'Worktree file open in another tab')
          end
        end
      end
    end
  end
  if tab then
    for _,w in ipairs(api.nvim_tabpage_list_wins(tab)) do
      local bo=vim.bo[api.nvim_win_get_buf(w)]
      check(not bo.modified and bo.buftype~='terminal','Tab has unsaved edits or a terminal')
    end
  end
end

local function close_tab(r,item)
  if not api.nvim_tabpage_is_valid(item.tab) then return end
  check(item.tab~=r.origin.tab,'Cannot close the original editing tab')
  vim.cmd('tabclose '..api.nvim_tabpage_get_number(item.tab))
  check(not api.nvim_tabpage_is_valid(item.tab),'Worktree tab could not be closed')
  active[token(r,item.id)]=nil
end

-- Check every tab before changing the current view or closing the first one.
-- Closing tabs needs no Git operation and does not affect CLI checkouts.
function M.prepare_exit(r)
  local closing={}
  for _,item in pairs(active) do
    if item.owner==r and api.nvim_tabpage_is_valid(item.tab) then
      check_buffers(item,false)
      closing[#closing+1]=item
    end
  end
  return function()
    for _,item in ipairs(closing) do close_tab(r,item) end
  end
end

function M.release(r,id,remove)
  check(not pending[token(r,id)],'Worktree is busy')
  local item=M.inventory(r).by_id[id]
  check(item,'Worktree is already released')
  check(remove or item.tab,'No active tab for this Worktree')
  if remove then
    check(not item.locked,'Worktree is locked')
    validate(r,item)
    check(real(r.root)~=item.root,'Cannot remove the originating checkout')
    local status=git.read(item.root,{'status','--porcelain','--ignored','--untracked-files=normal','--ignore-submodules=none'})
    check(status=='','Worktree has modified, untracked or ignored files')
  end
  check_buffers(item,remove)
  if item.tab then close_tab(r,item) end
  if remove then
    -- Never delete a path recursively or override Git's own safety checks.
    git.read(r.root,{'worktree','remove',item.root})
  end
end

return M
