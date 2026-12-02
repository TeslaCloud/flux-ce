--- Server side of the MapScenes plugin: loads the mapscene points of the map, adds and removes
-- them with one row each, the id of the row being the ID a point is removed by, and sends them
-- and their changes to the clients.

local cable_send = Cable.send

--- Mapscene points whose insert has failed, which `MapScenes:flush` inserts again. A point joins
-- `MapScenes.points` and is sent to the clients once its row has been inserted.
-- @return [Map point to true]
MapScenes.failed_inserts = MapScenes.failed_inserts or {}

--- The IDs of the removed mapscene points whose rows could not be deleted, which
-- `MapScenes:flush` deletes again.
-- @return [Map ID to true]
MapScenes.failed_deletes = MapScenes.failed_deletes or {}

--- Sends all mapscene points to a player who has finished loading.
-- @param actor [Player]
function MapScenes:PlayerInitialized(actor)
  cable_send(actor, 'fl_mapscene_load', self.points)
end

--- Loads the mapscene points of the map when the framework loads its data.
function MapScenes:LoadData()
  self:load()
end

--- Writes again the mapscene points whose write has failed when the framework saves its data.
-- @see [MapScenes:flush]
function MapScenes:SaveData()
  self:flush()
end

--- Reads the mapscene points of the map from the database, replacing the current list. Does not
-- send them to clients. Called from the `LoadData` hook while the adapter is in sync mode; a
-- failed query aborts the data load and leaves the list as it is. Serverside only.
function MapScenes:load()
  MapScenePoint:where('map', game.GetMap()):order('id'):get(function(records)
    local points = {}

    for index, record in ipairs(records) do
      points[index] = {
        id = record.id,
        pos = Vector(record.pos_x, record.pos_y, record.pos_z),
        ang = Angle(record.pitch, record.yaw, record.roll)
      }
    end

    self.points = points
  end):on_error(function(error_text)
    Flux.abort_data_load('the mapscene points could not be loaded: '..error_text)
  end):fetch()
end

--- Inserts the row of a mapscene point. Once it has been inserted, the point gets the id of the
-- row, joins `MapScenes.points` and is sent to all clients; a point whose insert fails is
-- inserted again by `MapScenes:flush`.
-- @param point [Map mapscene point without an ID]
local function insert_point(point)
  local record = MapScenePoint.new()
  local pos, ang = point.pos, point.ang

  record.map = game.GetMap()
  record.pos_x = pos.x
  record.pos_y = pos.y
  record.pos_z = pos.z
  record.pitch = ang.p
  record.yaw = ang.y
  record.roll = ang.r

  record:save(function(success)
    local failed_inserts = MapScenes.failed_inserts

    if !success then
      failed_inserts[point] = true

      return
    end

    failed_inserts[point] = nil
    point.id = record.id

    table.insert(MapScenes.points, point)

    cable_send(nil, 'fl_mapscene_add', point)
  end)
end

--- Deletes the row of a removed mapscene point. A row that could not be deleted is deleted again
-- by `MapScenes:flush`.
-- @param id [Number ID of the point]
local function delete_row(id)
  local failed_deletes = MapScenes.failed_deletes

  MapScenePoint:where('id', id):delete_all(function()
    failed_deletes[id] = nil
  end, function()
    failed_deletes[id] = true
  end)
end

--- Inserts again the mapscene points whose insert has failed and deletes again the rows that
-- could not be deleted. Serverside only.
function MapScenes:flush()
  for _, point in ipairs(table.GetKeys(self.failed_inserts)) do
    insert_point(point)
  end

  for _, id in ipairs(table.GetKeys(self.failed_deletes)) do
    delete_row(id)
  end
end

--- Adds a mapscene camera point: inserts its row, after which the point gets the ID of the row,
-- joins `MapScenes.points` and is sent to all clients. Serverside only.
-- @param pos [Vector camera position]
-- @param ang [Angle camera angles]
-- @return [Map the point, which has its `id` once its row has been inserted]
function MapScenes:add_point(pos, ang)
  local point = {
    pos = Vector(pos.x, pos.y, pos.z),
    ang = Angle(ang.p, ang.y, ang.r)
  }

  insert_point(point)

  return point
end

--- Removes the mapscene point with an ID, deletes its row and tells all clients.
-- Serverside only.
-- @param id [Number ID of the point, the id of its row]
-- @return [Boolean true if there was a point with that ID]
function MapScenes:remove_point(id)
  local index = self:find_point_index(id)

  if !index then return false end

  table.remove(self.points, index)

  delete_row(id)

  cable_send(nil, 'fl_mapscene_delete', id)

  return true
end
