--- Server side of the MapScenes plugin: loads the mapscene points of the map, adds and removes
-- them with one row each, the id of the row being the ID a point is removed by, and sends their
-- changes to the clients.

local cable_send = Cable.send

--- Mapscene points whose row has not been inserted yet, with the record that inserts it: its
-- insert is running or has failed, and `MapScenes:save` saves the record again. A point joins
-- `MapScenes.points` and is sent to the clients once its row has been inserted.
-- @return [Map point to MapScenePoint]
MapScenes.pending_inserts = MapScenes.pending_inserts or {}

--- The IDs of the removed mapscene points whose rows could not be deleted, which
-- `MapScenes:save` deletes again.
-- @return [Map ID to true]
MapScenes.failed_deletes = MapScenes.failed_deletes or {}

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

--- Inserts the row of a mapscene point, keeping its record in `MapScenes.pending_inserts` until
-- the row exists; the point then gets its id, joins `MapScenes.points` and is sent to all
-- clients. Saving the kept record while its insert is running does not insert again, and the
-- point joins once.
-- @param point [Map mapscene point without an ID]
function MapScenes:insert_point(point)
  local pending_inserts = self.pending_inserts
  local record = pending_inserts[point]

  if !record then
    local pos, ang = point.pos, point.ang

    record = MapScenePoint.new()
    record.map = game.GetMap()
    record.pos_x = pos.x
    record.pos_y = pos.y
    record.pos_z = pos.z
    record.pitch = ang.p
    record.yaw = ang.y
    record.roll = ang.r

    pending_inserts[point] = record
  end

  record:save(function(success)
    if !success or point.id then return end

    pending_inserts[point] = nil
    point.id = record.id

    table.insert(self.points, point)

    cable_send(nil, 'fl_mapscene_add', point)
  end)
end

--- Deletes the row of a removed mapscene point. A row that could not be deleted is deleted again
-- by `MapScenes:save`.
-- @param id [Number ID of the point]
function MapScenes:delete_row(id)
  local failed_deletes = self.failed_deletes

  MapScenePoint:where('id', id):delete_all(function()
    failed_deletes[id] = nil
  end, function()
    failed_deletes[id] = true
  end)
end

--- Saves again the mapscene points whose row has not been inserted and deletes again the rows
-- that could not be deleted. Serverside only.
function MapScenes:save()
  for _, point in ipairs(table.GetKeys(self.pending_inserts)) do
    self:insert_point(point)
  end

  for _, id in ipairs(table.GetKeys(self.failed_deletes)) do
    self:delete_row(id)
  end
end

--- Adds a mapscene camera point: inserts its row, after which the point gets the ID of the row,
-- joins `MapScenes.points` and is sent to all clients. Serverside only.
-- @param pos [Vector camera position]
-- @param ang [Angle camera angles]
-- @return [Map the point, which has its `id` once its row has been inserted; nil if the position
--   or the angles have a number that is not finite or the data of the server has not loaded]
function MapScenes:add_point(pos, ang)
  if !Flux.data_loaded or !isvector(pos) or !isangle(ang) then return end
  if !math.is_finite(pos.x + pos.y + pos.z + ang.p + ang.y + ang.r) then return end

  local point = {
    pos = Vector(pos.x, pos.y, pos.z),
    ang = Angle(ang.p, ang.y, ang.r)
  }

  self:insert_point(point)

  return point
end

--- Removes the mapscene point with an ID, deletes its row and tells all clients. Does nothing
-- before the data of the server has loaded. Serverside only.
-- @param id [Number ID of the point, the id of its row]
-- @return [Boolean true if there was a point with that ID]
function MapScenes:remove_point(id)
  if !Flux.data_loaded then return false end

  local index = self:find_point_index(id)

  if !index then return false end

  table.remove(self.points, index)

  self:delete_row(id)

  cable_send(nil, 'fl_mapscene_delete', id)

  return true
end
