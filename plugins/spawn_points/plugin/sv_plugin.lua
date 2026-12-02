--- Server side of the Spawn Points plugin: loads the spawn points of the map, adds and removes
-- them with one row each, sends them to the staff who edit them and picks the point a player
-- spawns at.

--- Spawn points whose insert has failed, which `SpawnPoints:flush` inserts again. A point joins
-- `SpawnPoints.points` once its row has been inserted.
-- @return [Map point to true]
SpawnPoints.failed_inserts = SpawnPoints.failed_inserts or {}

--- The ids of the removed spawn points whose rows could not be deleted, which
-- `SpawnPoints:flush` deletes again.
-- @return [Map id to true]
SpawnPoints.failed_deletes = SpawnPoints.failed_deletes or {}

--- Reads the spawn points of the map from the database, replacing the current list. Does not
-- send them to clients. Called from the `LoadData` hook while the adapter is in sync mode; a
-- failed query aborts the data load and leaves the list as it is.
function SpawnPoints:load()
  SpawnPoint:where('map', game.GetMap()):order('id'):get(function(records)
    local points = {}

    for index, record in ipairs(records) do
      points[index] = {
        id = record.id,
        pos = Vector(record.pos_x, record.pos_y, record.pos_z),
        ang = Angle(0, record.yaw, 0),
        group = record.spawn_group
      }
    end

    self.points = points
  end):on_error(function(error_text)
    Flux.abort_data_load('the spawn points could not be loaded: '..error_text)
  end):fetch()
end

--- Inserts the row of a spawn point. Once it has been inserted, the point gets the id of the row
-- and joins `SpawnPoints.points`, which is sent to the staff who edit spawn points; a point whose
-- insert fails is inserted again by `SpawnPoints:flush`.
-- @param point [Map spawn point without an id]
local function insert_point(point)
  local record = SpawnPoint.new()
  local pos = point.pos

  record.map = game.GetMap()
  record.spawn_group = point.group
  record.pos_x = pos.x
  record.pos_y = pos.y
  record.pos_z = pos.z
  record.yaw = point.ang.y

  record:save(function(success)
    local failed_inserts = SpawnPoints.failed_inserts

    if !success then
      failed_inserts[point] = true

      return
    end

    local points = SpawnPoints.points

    failed_inserts[point] = nil
    point.id = record.id
    points[#points + 1] = point

    SpawnPoints:sync()
  end)
end

--- Deletes the row of a removed spawn point. A row that could not be deleted is deleted again by
-- `SpawnPoints:flush`.
-- @param id [Number id of the row]
local function delete_row(id)
  local failed_deletes = SpawnPoints.failed_deletes

  SpawnPoint:where('id', id):delete_all(function()
    failed_deletes[id] = nil
  end, function()
    failed_deletes[id] = true
  end)
end

--- Inserts again the spawn points whose insert has failed and deletes again the rows that could
-- not be deleted. Called from the `SaveData` hook.
function SpawnPoints:flush()
  for _, point in ipairs(table.GetKeys(self.failed_inserts)) do
    insert_point(point)
  end

  for _, id in ipairs(table.GetKeys(self.failed_deletes)) do
    delete_row(id)
  end
end

--- Sends the whole list of spawn points to the clients that draw them. Only players with the
-- 'manage_spawn_points' permission are ever sent the points.
-- @param target=nil [Player who to send the points to; every player with the 'manage_spawn_points'
--   permission if nil]
function SpawnPoints:sync(target)
  local receivers = {}

  if target != nil then
    if IsValid(target) and target:IsPlayer() then
      receivers[1] = target
    end
  else
    for _, receiver in player.Iterator() do
      if !receiver:IsBot() and receiver:can('manage_spawn_points') then
        receivers[#receivers + 1] = receiver
      end
    end
  end

  if #receivers == 0 then return end

  Cable.send(receivers, 'fl_spawn_points_load', self.points)
end

--- Adds a spawn point: inserts its row, after which the point gets the id of the row, joins
-- `SpawnPoints.points` and is sent to the staff who edit spawn points.
-- The group is stored as it is given, so that points can be placed for a faction or species
-- before it is registered; see `SpawnPoints:is_valid_group` for checking it first.
-- ```
-- SpawnPoints:add_point(actor:GetPos(), actor:EyeAngles(), SpawnPoints:make_group('faction', 'police'))
-- ```
-- @param pos [Vector where the feet of a spawning player are put]
-- @param ang=nil [Angle the direction a spawning player faces; only the yaw is kept]
-- @param group='default' [String group the point is for, see `SpawnPoints:make_group`]
-- @return [Map the new point with its pos, ang and group, and its id once its row has been
--   inserted; nil if the position is not a vector]
function SpawnPoints:add_point(pos, ang, group)
  if !isvector(pos) then return end

  local point = {
    pos = Vector(pos.x, pos.y, pos.z),
    ang = Angle(0, isangle(ang) and ang.y or 0, 0),
    group = isstring(group) and group != '' and group or 'default'
  }

  insert_point(point)

  return point
end

--- Removes the spawn point with an id, deletes its row and sends the list to the staff who edit
-- spawn points.
-- @param id [Number id of the point, the id of its row]
-- @return [Map the removed point, or nil if there is no point with that id]
function SpawnPoints:remove_point(id)
  local points = self.points

  for index = 1, #points do
    local point = points[index]

    if point.id == id then
      table.remove(points, index)

      delete_row(id)
      self:sync()

      return point
    end
  end
end

--- Finds the spot on the ground where a player stands, or the spot they would land on when
-- they are in the air or noclipping. This is where the Spawn Point Tool puts a new point.
-- @param actor [Player]
-- @return [Vector position for the feet of a player; nil if the player is inside of something
--   solid or there is no ground below them]
function SpawnPoints:get_floor_position(actor)
  local pos = actor:GetPos()

  if actor:IsOnGround() then
    return pos
  end

  local trace = util.TraceHull({
    start = pos,
    endpos = pos - Vector(0, 0, 8192),
    mins = self.hull_mins,
    maxs = self.hull_maxs,
    mask = MASK_PLAYERSOLID,
    filter = player.GetAll()
  })

  if trace.StartSolid or !trace.Hit then return end

  return trace.HitPos
end

--- Checks whether a player can be put on a spawn point without getting stuck in another
-- player. Only living, solid players count as being in the way.
-- @param point [Map spawn point]
-- @param ignore=nil [Player a player who is not in the way, usually the one who is spawning]
-- @return [Boolean]
function SpawnPoints:is_point_free(point, ignore)
  local pos = point.pos
  local found = ents.FindInBox(pos + self.hull_mins, pos + self.hull_maxs)

  for i = 1, #found do
    local v = found[i]

    if v:IsPlayer() and v != ignore and v:Alive() and v:IsSolid() then
      return false
    end
  end

  return true
end

--- Picks a random point of a list, preferring the points that nobody stands on. When all of
-- them are taken, any of them may be picked.
-- @param points [List<Map> spawn points to pick from]
-- @param ignore=nil [Player a player who is not in the way, usually the one who is spawning]
-- @return [Map the picked point, or nil if the list is empty]
function SpawnPoints:pick_point(points, ignore)
  if #points == 0 then return end

  local free = {}
  local free_count = 0

  for _, point in ipairs(points) do
    if self:is_point_free(point, ignore) then
      free_count += 1
      free[free_count] = point
    end
  end

  if free_count > 0 then
    return free[math.random(free_count)]
  end

  return points[math.random(#points)]
end

--- Returns the spawn point groups a player belongs to, the most specific one first: their
-- faction, the species of their character, then `default`. The faction is the one their
-- membership has been resolved to, which is already in place when the player is spawned for
-- a character that is being loaded.
-- @param actor [Player]
-- @return [List<String> groups; always ends with 'default']
function SpawnPoints:get_player_groups(actor)
  local groups = {}

  if Characters and actor:is_character_loaded() then
    local faction_id = Factions and actor:get_faction_id()
    local species_id = actor:get_species_id()

    if isstring(faction_id) then
      groups[#groups + 1] = self:make_group('faction', faction_id)
    end

    if isstring(species_id) then
      groups[#groups + 1] = self:make_group('species', species_id)
    end
  end

  if groups[#groups] != 'default' then
    groups[#groups + 1] = 'default'
  end

  return groups
end

--- Chooses the spawn point for a player: a random free point of the first of the player's
-- groups that has any points. The `GetPlayerSpawnPoint` hook can replace the choice.
-- @param actor [Player]
-- @return [Map the point to spawn the player at, with a pos and possibly an ang; nil to
--   leave the player to the spawn of the map]
-- @see [SpawnPoints:get_player_groups]
function SpawnPoints:choose_point(actor)
  local points = {}

  for _, group in ipairs(self:get_player_groups(actor)) do
    points = self:get_points(group)

    if #points > 0 then break end
  end

  local point = self:pick_point(points, actor)

  --- Lets plugins decide where a player spawns. Called on the server every time a player
  -- spawns, after the Spawn Points plugin has made its own choice and before the game
  -- places the player. With the Characters plugin loaded it is only called for players who
  -- have an active character that is not banned; it is never called for level transitions.
  -- @param actor [Player the player who is spawning]
  -- @param point [Map the spawn point that has been picked, with its pos, ang and group; nil
  --   when the player's groups have no points]
  -- @param points [List<Map> all the points of the group the point was picked from; empty
  --   when the player's groups have no points]
  -- @return [Map/Boolean A table with a `pos` vector and optionally an `ang` angle to spawn
  --   the player there instead, or false to use the spawn of the map; return nothing to
  --   keep the picked point]
  local override = hook.Run('GetPlayerSpawnPoint', actor, point, points)

  if override == false then
    return
  elseif istable(override) and isvector(override.pos) then
    return override
  end

  return point
end

--- Returns the entity that stands in for the chosen spawn point. The game only spawns
-- players at entities, so the plugin keeps one invisible point entity and moves it to the
-- point a player is about to spawn at. It is created again if something has removed it.
-- @warning [Internal]
-- @return [Entity the stand-in entity; nil if it could not be created]
function SpawnPoints:get_anchor()
  if !IsValid(self.anchor) then
    local anchor = ents.Create('info_target')

    if !IsValid(anchor) then return end

    anchor:Spawn()

    self.anchor = anchor
  end

  return self.anchor
end
