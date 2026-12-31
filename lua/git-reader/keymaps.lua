-- Prefix keys are independent of the original Lua action IDs.
local api=vim.api
local M={}
local dispatch
local actions={
  h={'v','Commit history'}, f={'h','File history'}, l={'l','Line history'},
  b={'blame','Toggle blame'}, H={'j','History'}, a={'a','AI prompt'}, gb={'b','Back'}, gB={'B','Forward'},
  x={'x','Close worktree tab'}, gh={'gh','Help'},
  W={'W','Worktrees'}, gH={'home','Home'}, q={'q','Quit reader'}, s={'s','Open worktree'},
  S={'S','Previous source'}, c={'c','Previous commit'}, o={'o','First commit view'},
}

function M.label()
  local leader=vim.g.mapleader or string.char(92)
  return (M.prefix:gsub('<[Ll]eader>',function()
    return leader==' ' and 'Space ' or leader
  end))
end

local function worktree_help()
  local function group(title,keys)
    local entries={title}
    for key in keys:gmatch('%S+') do
      entries[#entries+1]={key,actions[key][2],true}
    end
    return entries
  end
  require('git-reader.help').shortcuts('Worktree',{
    group('Research','h f l b a'),
    group('Navigation','gb gB H gH S c o'),
    group('Worktrees','W x q'),
  })
end

local function bind(buf,mode,key)
  local action,desc=unpack(actions[key])
  local callback=key=='gh' and worktree_help or function() dispatch(action,mode=='x') end
  vim.keymap.set(mode,M.prefix..key,callback,{buffer=buf,silent=true,desc='Git · '..desc})
  return callback
end

-- A real buffer may be shared by a normal tab and a reader worktree tab.
local installed={}
function M.refresh()
  if vim.b.git_reader then return end
  local buf=api.nvim_get_current_buf()
  local source=vim.t.git_reader_commit and vim.bo.buftype==''
  local keys=vim.bo.buftype=='' and 'h l f b' or ''
  if source then keys=keys..' a gb gB H gH W x q S c o gh' end
  local old=installed[buf]
  if old and old.keys==keys and old.prefix==M.prefix then return end
  for _,map in ipairs(old and old.maps or {}) do
    local current=vim.fn.maparg(map.lhs,map.mode,false,true)
    if current.buffer==1 and current.callback==map.cb then
      vim.keymap.del(map.mode,map.lhs,{buffer=buf})
    end
  end
  local maps={}
  local function add(mode,key)
    local lhs=M.prefix..key
    if vim.fn.maparg(lhs,mode,false,true).buffer~=1 then
      maps[#maps+1]={lhs=lhs,mode=mode,cb=bind(buf,mode,key)}
    end
  end
  for key in keys:gmatch('%S+') do add('n',key) end
  if keys~='' then add('x','l') end
  if source then add('x','a') end
  installed[buf]={keys=keys,prefix=M.prefix,maps=maps}
end

function M.setup(lhs,run)
  M.prefix,dispatch=lhs,run
  local group=api.nvim_create_augroup('GitReaderKeys',{clear=true})
  api.nvim_create_autocmd({'BufEnter','TabEnter','FileType'},{group=group,callback=M.refresh})
  api.nvim_create_autocmd('BufWipeout',{group=group,callback=function(ev) installed[ev.buf]=nil end})
  M.refresh()
end

return M
