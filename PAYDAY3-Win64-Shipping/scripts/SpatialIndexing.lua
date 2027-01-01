local uevrUtils = require("libs/uevr_utils")

local spatialIndex = {}

local activeSpatialIndexes = {}

local spatialIndexObject = {
  CellSize = nil,
  Objects = {},
  Cells = {}
}

--[[
This module attempts its best to be performant when large objects are needed for queries/interactions
Cells would go like this cells = { ["1|1|1"] = {objectA,ObjectB,object,C}
}
Only occupied cells are filled

 spatialIndex.NewSpatialIndex(name, cellSize) 
 (name + cellsize, cellsize can be 1500,1000, test based on preference+necessity)
 Returns a spatialIndexObject

 
]]

function spatialIndex.NewSpatialIndex(name, cellSize)
  local NewSpatialIndex = uevrUtils.deepCopyTable(spatialIndexObject)
  NewSpatialIndex.CellSize = cellSize
  activeSpatialIndexes[name] = NewSpatialIndex

  return NewSpatialIndex
end

-- what if we store to stringed handled keys in a table and then later fetched (only if static) located objects
-- to avoid calling tostring that often? not sure if its worth the performance...
local function handleKey(x,y,z, action)
  if action == "Lookup" then
    return tostring(x) .. "|" .. tostring(y) .. "|" .. tostring(z)
  elseif action == "ToXYZ" then
    local cellString = {["X"] = tonumber(x),["Y"] = tonumber(y),["Z"] = tonumber(z)}
      
    return cellString
  end
end

local function getCellFromPosition(pos, cellSize)
  local relative_X = math.floor(pos.X / cellSize)
  local relative_Y = math.floor(pos.Y / cellSize)
  local relative_Z = math.floor(pos.Z / cellSize)
  return handleKey(relative_X,relative_Y,relative_Z, "Lookup")
end


function spatialIndexObject:InsertObject(InteractionObject, pos)
  local cell = getCellFromPosition(pos, self.CellSize)
  if self.Objects[InteractionObject.Name] or self.Cells[cell] and self.Cells[cell][InteractionObject.Name] then
    warn(InteractionObject.Name .. "Was Already Registered, rejecting insertion")
    --Update?
    return nil
  end

  if not self.Cells[cell] then self.Cells[cell] = {} end



  self.Objects[InteractionObject.Name] = { Cell = cell, Object = InteractionObject, Position = {X= pos.X,Y = pos.Y,Z = pos.Z} }
  self.Cells[cell][InteractionObject.Name] = InteractionObject
end

function spatialIndexObject:UpdateObject(InteractionObject,newPos)
  local previousCell = self.Objects[InteractionObject.Name].Cell
  local newCell = getCellFromPosition(newPos, self.CellSize)

  if previousCell ~= newCell then
   self.Cells[previousCell][InteractionObject.Name] = nil
    if not next(self.Cells[previousCell]) then self.Cells[previousCell] = nil end
    self.Objects[InteractionObject.Name] = nil
   -- Don't call insert object, we've already calculated newCell, would be a waste
    if not self.Cells[newCell] then self.Cells[newCell] = {} end

  self.Objects[InteractionObject.Name] = { Cell = newCell, Object = InteractionObject, Position = {X= newPos.X,Y= newPos.Y,Z = newPos.Z} }
  self.Cells[newCell][InteractionObject.Name] = InteractionObject
    
  end
     -- Always refresh position
    self.Objects[InteractionObject.Name].Position = {
        X = newPos.X,
        Y = newPos.Y,
        Z = newPos.Z
    }
end

function spatialIndexObject:RemoveObject(InteractionObject)
  if not self.Objects[InteractionObject.Name] then return end
  local objectCell = self.Objects[InteractionObject.Name].Cell

  self.Cells[objectCell][InteractionObject.Name] = nil
  self.Objects[InteractionObject.Name] = nil
  if not next(self.Cells[objectCell]) then self.Cells[objectCell] = nil end
end

function spatialIndexObject:QuerySphere(position, radius)
  local cellSize = self.CellSize
  local bounds = {}
  local results = {}

  -- populate all axes with a max/min
  for _,v in pairs({ "X","Y","Z" }) do
    bounds[v] = { min = math.floor((position[v] - radius) / cellSize), max = math.floor((position[v] + radius) / cellSize) }
  end
local radiusSquared = radius * radius

      for x = bounds.X.min, bounds.X.max do
        for y = bounds.Y.min, bounds.Y.max do
            for z = bounds.Z.min, bounds.Z.max do
                 local key = handleKey(x,y,z, "Lookup")

               local cell = self.Cells[key]
                if cell then
                  -- Cell is within range
                  -- Check objects registered within it if they're near
                   for name, object in pairs(cell) do
                     local RegisteredPos = self.Objects[name].Position
                        local DeltaX = RegisteredPos.X - position.X
                        local DeltaY = RegisteredPos.Y - position.Y
                        local DeltaZ = RegisteredPos.Z - position.Z
                        local distanceSQ = DeltaX*DeltaX+DeltaY*DeltaY+DeltaZ*DeltaZ
                        if  distanceSQ <= radiusSquared then 
                          results[name] = object  
                        end
                   end
                end
            end
          end
        end

        return results
end

return spatialIndex
