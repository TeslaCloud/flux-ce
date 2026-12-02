--- Server side of the Areas library: loads the areas of the map from the database, writes the row
-- of an area when it is registered or removed, and keeps track of the areas each player is in. A
-- player is inside of an area or not; the callback of the area's type runs, and the player's
-- client is told, only when that changes.

--- The ids of the areas whose last write to the database has failed, which `Areas.flush` writes
-- again.
-- @return [Map area id to true]
Areas.failed_ids = Areas.failed_ids or {}

--- The fields of an area that have columns of their own, and the vertices of a polygon that a
-- builder has not finished, which are not stored.
local own_fields = { id = true, type = true, height = true, minh = true, maxh = true, polys = true, verts = true }

--- Builds an area from its row.
-- @param record [MapArea]
-- @return [Map the area]
local function area_from_record(record)
  local area = istable(record.data) ? record.data : {}

  area.id = record.area_id
  area.type = record.kind
  area.height = record.height or 0
  area.minh = record.min_height or 0
  area.maxh = record.max_height or 0
  area.polys = record.polys

  return area
end

--- Builds the row of an area.
-- @param map [String]
-- @param id [String id the area is stored under]
-- @param area [Map]
-- @return [Map column values]
local function area_row(map, id, area)
  local data = {}

  for field, value in pairs(area) do
    if !own_fields[field] then
      data[field] = value
    end
  end

  return {
    map = map,
    area_id = id,
    kind = area.type or 'area',
    height = area.height or 0,
    min_height = area.minh or 0,
    max_height = area.maxh or 0,
    polys = area.polys,
    data = data
  }
end

--- Loads the areas of the map from the database, replacing the registered ones without
-- networking anything. Called from the `LoadData` hook while the adapter is in sync mode; a
-- failed query aborts the data load and leaves the areas as they are.
function Areas.load()
  MapArea:where('map', game.GetMap()):get(function(records)
    local loaded = {}

    for _, record in ipairs(records) do
      loaded[record.area_id] = area_from_record(record)
    end

    Areas.set_stored(loaded)
  end):on_error(function(error_text)
    Flux.abort_data_load('the areas could not be loaded: '..error_text)
  end):fetch()
end

--- Writes the row of an area as the memory holds it, with an upsert on the map and the area id,
-- or deletes the row when no area is registered under the id. A write that fails is done again
-- by `Areas.flush`.
-- @param id [String id the area is stored under]
function Areas.write(id)
  local failed_ids = Areas.failed_ids
  local map = game.GetMap()
  local area = Areas.all()[id]

  local function written()
    failed_ids[id] = nil
  end

  local function failed()
    failed_ids[id] = true
  end

  if !area then
    MapArea:where({ map = map, area_id = id }):delete_all(written, failed)

    return
  end

  MapArea:upsert(area_row(map, id, area), { unique_by = { 'map', 'area_id' }, returning = false }, written, failed)
end

--- Writes again the areas whose last write has failed. Called from the `SaveData` hook.
function Areas.flush()
  for _, id in ipairs(table.GetKeys(Areas.failed_ids)) do
    Areas.write(id)
  end
end

--- Sets whether a player is inside of an area. When that changes, runs the callback of the
-- area's type and tells the player's client.
-- @param actor [Player]
-- @param id [String id the area is stored under]
-- @param area [Map the area]
-- @param inside [Boolean whether the player is inside of the area]
-- @param pos [Vector position of the player]
-- @param cur_time [Number CurTime() of the check]
function Areas.set_inside(actor, id, area, inside, pos, cur_time)
  local inside_areas = actor.fl_areas_inside

  if !inside_areas then
    inside_areas = {}
    actor.fl_areas_inside = inside_areas
  end

  if (inside_areas[id] == true) == inside then return end

  inside_areas[id] = inside or nil

  try(Areas.get_callback(area.type), actor, area, inside, pos, cur_time)

  Cable.send(actor, inside ? 'fl_player_entered_area' : 'fl_player_left_area', id, pos)
end

--- Checks a player against every area and runs the enter and leave callbacks of the areas
-- the player has entered or left. A player who has not moved since the previous check is
-- skipped unless an area has been registered since.
-- @param actor [Player]
-- @param cur_time [Number CurTime() of the check]
function Areas.update_player(actor, cur_time)
  local pos = actor:GetPos()
  local revision = Areas.get_count()

  if pos == actor.fl_area_pos and actor.fl_area_revision == revision then return end

  actor.fl_area_pos = pos
  actor.fl_area_revision = revision

  for id, area in pairs(Areas.all()) do
    if istable(area) and isstring(area.type) then
      Areas.set_inside(actor, id, area, Areas.contains(area, pos), pos, cur_time)
    end
  end
end

--- Makes every player who is inside of an area leave it.
-- @param id [String id the area is stored under]
-- @param area [Map the area]
function Areas.leave_area(id, area)
  local cur_time = CurTime()

  for _, actor in player.Iterator() do
    local inside_areas = actor.fl_areas_inside

    if inside_areas and inside_areas[id] then
      Areas.set_inside(actor, id, area, false, actor:GetPos(), cur_time)
    end
  end
end

--- Makes a player leave every area they are inside of.
-- @param actor [Player]
function Areas.leave_all(actor)
  local inside_areas = actor.fl_areas_inside

  if !inside_areas then return end

  local all_areas = Areas.all()
  local pos = actor:GetPos()
  local cur_time = CurTime()

  for id in pairs(inside_areas) do
    local area = all_areas[id]

    if istable(area) then
      Areas.set_inside(actor, id, area, false, pos, cur_time)
    else
      inside_areas[id] = nil
    end
  end
end
