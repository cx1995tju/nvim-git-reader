local git = require('git-reader.git')
local ui = require('git-reader.ui')
local M = {}

-- Map the coordinates from log -L / reverse blame to ordinary diff hunks.
-- Keep the whole file when Git cannot match a range (e.g. a different parent).
local function hunks(diff, loc, ranges)
  if not ranges then return {},{} end
  local wanted = { parent={}, commit={} }
  for _,r in ipairs(ranges) do wanted[r.side][r.line]=true end
  local starts, keep, first = {}, {}, nil
  for i,line in ipairs(diff) do
    if line:match('^@@ ') then
      starts[#starts+1] = i
    elseif #starts>0 then
      local at = loc[i]
      if at and at.side and wanted[at.side][at.line] then
        keep[#starts] = true
        first = first or i
      end
    end
  end
  return starts,keep,first
end

local function render(model, header, data)
  local changed, loc, diff = git.parse(data,model.id,model.parent)
  local lines, locations = header, {}
  model.lines,model.locations = lines,locations
  model.files = model.files or changed
  local focus = model.focus
  lines[#lines+1] = ''
  if focus then
    lines[#lines+1] = ('本次变更 %d 个文件  ·  %s'):format(#model.files,ui.clean(focus.path))
  end
  for _,file in ipairs(changed) do
    lines[#lines+1] = ui.clean(file.text)
    locations[#lines] = file
  end
  lines[#lines+1] = ''
  model.offset = #lines
  local starts,keep,target = hunks(diff,loc,focus and focus.ranges)
  local h = 0
  for i,line in ipairs(diff) do
    if i==starts[h+1] then h=h+1 end
    if not target or h==0 or keep[h] then
      lines[#lines+1] = line
      locations[#lines] = loc[i]
      if focus then
        if i==target or (not model.row and line:match('^@@ ')) then model.row=#lines end
      end
    end
  end
  if focus then
    if #diff==0 then lines[#lines+1]='此文件相对当前 parent 无差异' end
    model.row=model.row or model.offset+1
  end
  return model
end

-- One cancellable request for both the debounced split and the Commit page.
-- Only ask for patch text for the selected path(s) until Tab requests the rest.
function M.load(root,id,parent,focus,done,preview)
  local req,model = {},{id=id,focus=focus}
  function req:kill()
    self.cancelled=true
    if self.job then self.job:kill(15) end
  end
  local function run(args,cb,limit)
    req.job=git.job(root,args,function(out,err)
      if req.cancelled then return end
      if err then return done(nil,err) end
      local ok,msg=pcall(cb,out)
      if not ok then done(nil,tostring(msg)) end
    end,limit)
  end
  run(git.meta(id),function(data)
    local ids,body=data:match('^([^\n]*)\n(.*)$')
    model.parents=vim.split(ids,' ',{trimempty=true})
    if not parent and focus and focus.parent and vim.tbl_contains(model.parents,focus.parent) then
      parent=focus.parent
    end
    model.parent=parent or model.parents[1]
    local header=vim.split(body:gsub('\n$',''),'\n',{plain=true})
    local function patch(paths)
      -- A late hunk can be far beyond the normal preview limit.
      local limit=preview and focus and not focus.ranges and 32768 or nil
      run(git.patch(id,model.parent,paths),function(out)
        model.truncated=limit and #out==limit
        done(render(model,header,out))
      end,limit)
    end
    if not focus then return patch() end
    run(git.patch(id,model.parent,false),function(raw)
      model.files=git.files(raw,id,model.parent)
      for _,file in ipairs(model.files) do
        if file.new==focus.path or file.old==focus.old then
          return patch(file.old==file.new and {file.path} or {file.old,file.new})
        end
      end
      patch({focus.path})
    end)
  end)
  return req
end

-- The file list and excluded hunks change row offsets between views.
function M.match(full,narrow,row)
  if not narrow.locations[row] then row=narrow.row end
  local at=narrow.locations[row]
  if not at then return 1 end
  local fallback
  for i=full.offset+1,#full.lines do
    local loc=full.locations[i]
    if loc and loc.path==at.path then
      fallback=fallback or i
      if loc.side==at.side and loc.line==at.line and full.lines[i]==narrow.lines[row] then return i end
    end
  end
  return fallback or 1
end

-- Preserve the message and the selected change in long AI excerpts.
function M.excerpt(model,row)
  local lines=model.lines
  row=row or model.row
  if row<=140 then return table.concat(lines,'\n',1,math.min(#lines,150)) end
  local excerpt=vim.list_slice(lines,1,math.min(40,model.offset))
  excerpt[#excerpt+1]='…'
  vim.list_extend(excerpt,vim.list_slice(lines,row-40,row+60))
  return table.concat(excerpt,'\n')
end

return M
