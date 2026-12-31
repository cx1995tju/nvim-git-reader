-- Future queries share the ordinary history rows, previews and hunk anchors.
local git=require('git-reader.git')
local M={}
local fmt='%H%x09%P%x09%ct%x09%cs%x09%an%x09%s'

local function metadata(header)
  local id,parents,time,body=header:match('^(%x+)\t([%x ]*)\t(%d+)\t(.+)$')
  local row=git.commits(id..'\t'..body)[1]
  row.time=tonumber(time)
  row.parents=vim.split(parents,' ',{trimempty=true})
  row.future=true
  return row
end

-- A path-limited log sees a rename as a deletion. Inspect the full change
-- only there, and follow the destination until deletion or the endpoint.
-- Combined status omits merges which simply take a parent's file.
local function file_history(run,ctx,tip)
  local start,path=ctx.id,ctx.path
  local rows={}
  while start~=tip do
    -- Include commits from branches forked before start but merged after it.
    local data=run({'log','--full-history','--topo-order','--reverse',
      '--no-show-signature','--format=%x00'..fmt,'-c','--name-status','--no-renames','-z',
      start..'..'..tip,'--',path})
    local renamed=false
    for header,status in data:gmatch('%z([^%z]+)%z\n(%u+)%z') do
      local row=metadata(header)
      local parent=row.parents[1]
      local focus={path=path,old=path,parent=parent}
      row.focus=focus
      rows[#rows+1]=row
      if status:sub(1,1)=='D' then
        focus.deleted=true
        local raw=run(git.patch(row.id,parent,false))
        for _,file in ipairs(git.files(raw,row.id,parent)) do
          if file.old==path and file.status=='R' then
            start,path=row.id,file.new
            focus.path,focus.deleted,renamed=path,false,true
            break
          end
        end
        break  -- a new file at the old path is not the original file
      end
    end
    if not renamed then break end
  end
  for i=1,math.floor(#rows/2) do
    local j=#rows-i+1
    rows[i],rows[j]=rows[j],rows[i]
  end
  return rows
end

-- Compare the replacement at each removed line against the same parent.
-- Changes elsewhere in the file do not make the merge an extra candidate.
local function replacements(run,change,target)
  local patch=run({'diff','--no-ext-diff','--no-textconv','--no-color','-M','-U0',
    change.parent,target,'--',change.old,change.path})
  local result,old,block={},nil,nil
  for line in patch:gmatch('[^\n]+') do
    if line:match('^diff %-%-git ') then
      old=nil
    elseif line:match('^@@ ') then
      old=tonumber(line:match('^@@ %-(%d+)'))
      block={}
    elseif old and line:sub(1,1)=='-' then
      result[old]=block
      old=old+1
    elseif old and line:sub(1,1)=='+' then
      block[#block+1]=line
    end
  end
  return result
end

-- Resolve per input line, so a selection split across commits can be
-- regrouped after traversing a merge. Reverse blame's "previous" can be
-- the integration commit even when the actual edit was on a side branch.
local function line_history(run,ctx,range,tip)
  local info,cache={},{}
  local trace
  local function branch(start,path,lines,parent)
    local base=vim.trim(run({'merge-base',start,parent}))
    if base==start then return trace(start,path,lines,parent) end
    -- The branch forked before the selected revision. Only follow lines
    -- which already existed at that fork, in its path and coordinates.
    local inherited=git.blame(run({'blame','--incremental','-L',lines,base..'..'..start,'--',path}))
    local mapped={}
    for n,group in pairs(inherited) do
      if group.id==base and n==group.first then
        local first=n+group.offset
        local span=first..','..(first+group.count-1)
        for source,hits in pairs(trace(base,group.path,span,parent)) do
          mapped[source-group.offset]=hits
        end
      end
    end
    return mapped
  end

  trace=function(start,path,lines,endpoint)
    local key=table.concat({start,path,lines,endpoint},'\0')
    if cache[key] then return cache[key] end
    local found={}
    cache[key]=found
    if endpoint==start then return found end
    local data=run({'blame','--reverse','--line-porcelain','-L',lines,
      start..'..'..endpoint,'--',path})
    local changes=git.successors(data,endpoint)
    local ids,seen={},{}
    for _,change in ipairs(changes) do
      if not change.id then
        -- Git omits the successor for a whole-file deletion.
        local deleted=run({'log','--ancestry-path','--full-history','--reverse','--topo-order',
          '-m','--format=%H','--diff-filter=D',change.parent..'..'..endpoint,'--',change.old})
        change.id=deleted:match('^(%x+)')
        change.deleted=true
      end
      if change.id and not info[change.id] and not seen[change.id] then
        ids[#ids+1]=change.id
        seen[change.id]=true
      end
    end
    if #ids>0 then
      local args={'log','--no-walk','--no-show-signature','--format='..fmt}
      vim.list_extend(args,ids)
      args[#args+1]='--'
      for header in run(args):gmatch('[^\n]+') do
        local row=metadata(header)
        info[row.id]=row
      end
    end
    for _,change in ipairs(changes) do
      local row=info[change.id]
      if row then
        local sides,merged={},nil
        if #row.parents>1 then
          for _,parent in ipairs(row.parents) do
            if parent~=change.parent then
              local side=branch(start,path,lines,parent)
              if next(side) then
                local inherited=replacements(run,change,parent)
                merged=merged or replacements(run,change,row.id)
                sides[#sides+1]={hits=side,edits=inherited}
              end
            end
          end
        end
        for _,point in ipairs(change.ranges) do
          local candidates,matched={},false
          for _,side in ipairs(sides) do
            local hits=side.hits[point.source]
            if hits then
              vim.list_extend(candidates,hits)
              if merged[point.line] and vim.deep_equal(merged[point.line],side.edits[point.line]) then
                matched=true
              end
            end
          end
          if not matched then
            candidates[#candidates+1]={change=change,line=point.line}
          end
          found[point.source]=candidates
        end
      end
    end
    return found
  end

  local found=trace(ctx.id,ctx.path,range,tip)
  local rows,groups={},{}
  for _,hits in pairs(found) do
    for _,hit in ipairs(hits) do
      local change=hit.change
      local key=change.id..':'..change.parent..':'..change.old
      local row=groups[key]
      if not row then
        row=vim.tbl_extend('force',{},info[change.id])
        row.focus={parent=change.parent,old=change.old,path=change.path,
          deleted=change.deleted,ranges={}}
        local kind=change.deleted and 'File deleted' or 'Change candidate'
        if #row.parents>1 then kind='Merge candidate' end
        row.text=row.text..'  ·  '..kind
        groups[key]=row
        rows[#rows+1]=row
      end
      local ranges=row.focus.ranges
      ranges[#ranges+1]={side='parent',line=hit.line}
    end
  end
  table.sort(rows,function(a,b)
    if a.time==b.time then return a.id>b.id end
    return a.time>b.time
  end)
  return rows
end

-- Each yield is one cancellable Git job. No synchronous history walk on
-- the editor thread. A failed query leaves the previous timeline untouched.
function M.load(root,ctx,range,tip,done)
  local request={}
  function request:kill()
    self.cancelled=true
    if self.job then self.job:kill(15) end
  end
  local co=coroutine.create(function()
    local run=coroutine.yield
    if tip==ctx.id then return {} end
    local base=run({'merge-base',ctx.id,tip})
    if vim.trim(base)~=ctx.id then error('Endpoint must descend from the current revision',0) end
    if range then return line_history(run,ctx,range,tip) end
    return file_history(run,ctx,tip)
  end)
  local function step(out,err)
    if request.cancelled then return end
    if err then return done(nil,err) end
    local ok,result=coroutine.resume(co,out)
    if not ok then return done(nil,tostring(result)) end
    if coroutine.status(co)=='dead' then return done(result) end
    request.job=git.job(root,result,step)
  end
  vim.schedule(step)
  return request
end

return M
