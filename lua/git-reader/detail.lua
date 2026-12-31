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

-- git.meta returns the full SHA, author/date, a blank line, then the raw message.
local function summary(model,raw)
  local count=#model.files
  local byline=raw[2]:gsub(':%d%d [+-]%d%d%d%d$','')
  local last=#raw
  while last>=5 and (raw[last]:match('^%s*$') or raw[last]:lower():match('^signed%-off%-by:%s')) do
    last=last-1
  end
  local title=raw[4] or ''
  local lines={title~='' and title or '(no subject)',
    byline..'  ·  '..count..(count==1 and ' file changed' or ' files changed'),''}
  local first=5
  while first<=last and raw[first]:match('^%s*$') do first=first+1 end
  if first<=last then
    vim.list_extend(lines,raw,first,last)
    lines[#lines+1]=''
  end
  -- Old Markdown notes used absolute rows in the unabridged layout.
  model.legacy_first_file=#raw+2+(model.focus and 1 or 0)
  model.first_file=#lines+1
  model.body_start=first
  model.raw=raw
  return lines
end

local function render(model, header, data)
  local changed, loc, diff = git.parse(data,model.id,model.parent)
  model.files = model.files or changed
  local lines, locations = summary(model,header), {}
  model.lines,model.locations = lines,locations
  local focus = model.focus
  for _,file in ipairs(changed) do
    lines[#lines+1] = ui.clean(file.text)
    locations[#lines] = file
  end
  if #changed>0 then lines[#lines+1] = '' end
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
    if #diff==0 then lines[#lines+1]='No changes against this parent' end
    model.row=model.row or model.offset+1
  end
  return model
end

function M.info(model)
  local lines={model.raw[1]}
  for _,id in ipairs(model.parents) do
    lines[#lines+1]=(id==model.parent and 'parent  ' or '        ')..id
  end
  vim.list_extend(lines,model.raw,2)
  return lines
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
  local early=row<=140 and #model.raw+row-model.first_file<150
  local excerpt=vim.list_slice(model.raw,1,early and 150 or 40)
  if early then
    vim.list_extend(excerpt,lines,model.first_file,math.min(#lines,model.first_file+149-#excerpt))
  else
    excerpt[#excerpt+1]='…'
    vim.list_extend(excerpt,lines,math.max(1,row-40),math.min(#lines,row+60))
  end
  return table.concat(excerpt,'\n')
end

return M
