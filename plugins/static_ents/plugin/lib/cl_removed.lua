--- The overlay of the removed static entities on the client. The server sends the removed static
-- entities of the map to a player who has turned the overlay on; each one is shown where it stood
-- as a see-through model, kept in `StaticEnts.ghosts`, or as a box if its row has no model, with
-- a label that says how long ago it was removed and is written again every ten seconds. Ten
-- times a second the client finds the one the local player aims at and tells the server when
-- that changes, so that the commands and the Static tool act on it.

if !StaticEnts then
  PLUGIN:set_global('StaticEnts')
end

StaticEnts.removed = StaticEnts.removed or {}
StaticEnts.ghosts = StaticEnts.ghosts or {}

const aim_distance = 4096
const aim_interval = 0.1
const box_mins = Vector(-8, -8, -8)
const box_maxs = Vector(8, 8, 8)

--- Returns the label of a removed static entity: what it is, who removed it and how long ago.
-- @param entry [Map the removed entity as the server sends it]
-- @return [String]
function StaticEnts:make_removed_label(entry)
  local time = Time:format_nice(Time:nice_from_now(entry.removed_at))
  local arguments = { class = entry.entity_class, name = entry.deleted_by, time = time }

  if entry.deleted_by then
    return t('ui.static.removed_by', arguments)
  end

  return t('ui.static.removed', arguments)
end

--- Finds the removed static entity the local player aims at and tells the server when it is
-- another one than before.
local function update_aim()
  local client = LocalPlayer()

  if !IsValid(client) then return end

  local start = client:EyePos()
  local delta = client:GetAimVector() * aim_distance
  local found, found_fraction

  for _, entry in ipairs(StaticEnts.removed) do
    local hit_pos, _hit_normal, fraction = util.IntersectRayWithOBB(start, delta, entry.pos, entry.ang, entry.mins,
      entry.maxs)

    if hit_pos and (!found_fraction or (fraction or 0) < found_fraction) then
      found = entry.id
      found_fraction = fraction or 0
    end
  end

  if found != StaticEnts.aimed_id then
    StaticEnts.aimed_id = found

    Cable.send('fl_static_removed_aim', found or 0)
  end
end

--- Shows the removed static entities that the server has sent, replacing those shown before;
-- an empty list turns the overlay off.
-- @param list [List<Map> id, entity_class, model, pos, ang, removed_for and deleted_by of every
--   removed entity]
function StaticEnts:set_removed(list)
  local ghosts = self.ghosts
  local kept = {}

  for _, entry in ipairs(list) do
    local model = entry.model
    local ghost = ghosts[entry.id]

    if !IsValid(ghost) and isstring(model) and util.IsValidModel(model) then
      ghost = ClientsideModel(model, RENDERGROUP_TRANSLUCENT)
      ghost:SetNoDraw(true)
    end

    if IsValid(ghost) then
      ghost:SetPos(entry.pos)
      ghost:SetAngles(entry.ang)

      entry.mins, entry.maxs = ghost:GetModelBounds()
      entry.ghost = ghost
      kept[entry.id] = ghost
    else
      entry.mins, entry.maxs = box_mins, box_maxs
    end

    entry.removed_at = os.time() - (tonumber(entry.removed_for) or 0)
    entry.label_until = 0
  end

  for id, ghost in pairs(ghosts) do
    if kept[id] != ghost and IsValid(ghost) then
      ghost:Remove()
    end
  end

  self.ghosts = kept
  self.removed = list
  self.aimed_id = nil

  if #list > 0 then
    timer.Create('fl_static_removed_aim', aim_interval, 0, update_aim)
  else
    timer.Remove('fl_static_removed_aim')
  end
end
