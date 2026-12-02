--- The removed static entities as staff see them. A player who may make entities static turns the
-- overlay on with `static removed` or with the reload key of the Static tool; the server then
-- sends them the removed entities of the map and sends the list again whenever an entity is
-- removed, restored or deleted. Nobody else is sent anything. The client tells the server which
-- removed entity the player aims at, and `static restore`, `static delete` and the buttons of the
-- Static tool act on that one through the checked entry points of this file.

if !StaticEnts then
  PLUGIN:set_global('StaticEnts')
end

local viewers = StaticEnts.removed_viewers or {}
StaticEnts.removed_viewers = viewers

--- Checks whether a player may see and restore removed static entities: that takes what making
-- an entity static takes, the 'static' or the 'static_tool' permission.
-- @param actor [Player]
-- @return [Boolean]
function StaticEnts:can_see_removed(actor)
  return actor:can('static') or actor:can('static_tool')
end

--- Checks whether a player has the overlay of the removed static entities turned on.
-- @param actor [Player]
-- @return [Boolean]
function StaticEnts:is_viewing_removed(actor)
  return viewers[actor] == true
end

--- Returns the name of a player by SteamID if they are on the server, the SteamID otherwise.
-- @param steam_id [String]
-- @return [String]
local function name_of(steam_id)
  local target = player.GetBySteamID(steam_id)

  return IsValid(target) and target:steam_name() or steam_id
end

--- Returns what the overlay shows of the removed static entities of the map.
-- @return [List<Map> id, entity_class, model, pos, ang, removed_for (the seconds since the entity
--   was removed) and deleted_by (the name of the player who removed the entity, nil if that is
--   not known) of every removed entity]
function StaticEnts:get_removed_list()
  local list = {}
  local now = os.time()

  for id, record in pairs(self.records) do
    if record.deleted_at != nil then
      list[#list + 1] = {
        id = id,
        entity_class = record.entity_class,
        model = record.model,
        pos = Vector(record.pos_x, record.pos_y, record.pos_z),
        ang = Angle(record.pitch, record.yaw, record.roll),
        removed_for = now - (time_from_timestamp(record.deleted_at) or now),
        deleted_by = record.deleted_by and name_of(record.deleted_by) or nil
      }
    end
  end

  return list
end

--- Turns the overlay of the removed static entities on or off for a player and sends them the
-- list, or an empty one.
-- @param actor [Player]
-- @param visible [Boolean]
-- @return [Boolean false if the player may not see removed static entities]
function StaticEnts:set_removed_visible(actor, visible)
  if visible and !self:can_see_removed(actor) then return false end

  viewers[actor] = visible or nil
  actor.static_aimed_id = nil

  Cable.send(actor, 'fl_static_removed', visible and self:get_removed_list() or {})

  if table.IsEmpty(viewers) then
    timer.Remove('fl_static_removed_check')
  elseif !timer.Exists('fl_static_removed_check') then
    timer.Create('fl_static_removed_check', 1, 0, function()
      self:check_removed_viewers()
    end)
  end

  return true
end

--- Turns the overlay of the removed static entities off for every player who has it on and has
-- lost the permission to see it, and forgets those who have left. Runs every second while
-- anyone has the overlay on.
function StaticEnts:check_removed_viewers()
  for actor in pairs(viewers) do
    if !IsValid(actor) then
      viewers[actor] = nil
    elseif !self:can_see_removed(actor) then
      self:set_removed_visible(actor, false)
    end
  end

  if table.IsEmpty(viewers) then
    timer.Remove('fl_static_removed_check')
  end
end

--- Turns the overlay of the removed static entities on or off for a player, if they may see
-- removed static entities, and tells them the outcome.
-- @param actor [Player]
function StaticEnts:request_toggle_removed(actor)
  local visible = !viewers[actor]

  if self:set_removed_visible(actor, visible) then
    actor:notify(visible ? 'notification.static.overlay_on' : 'notification.static.overlay_off')
  else
    actor:notify('error.no_permission')
  end
end

--- Sends the removed static entities again to every player who has the overlay on, on the next
-- tick, so that the changes of one tick are sent together. A player who has lost the permission
-- has the overlay turned off.
function StaticEnts:sync_removed()
  if table.IsEmpty(viewers) then return end

  timer.Create('fl_static_removed_sync', 0, 1, function()
    local list = self:get_removed_list()

    for actor in pairs(viewers) do
      if !IsValid(actor) then
        viewers[actor] = nil
      elseif !self:can_see_removed(actor) then
        self:set_removed_visible(actor, false)
      else
        Cable.send(actor, 'fl_static_removed', list)
      end
    end
  end)
end

--- Remembers which removed static entity a player aims at in the overlay, as their client says.
-- @param actor [Player]
-- @param id [Number row id, 0 for none]
function StaticEnts:set_aimed_removed(actor, id)
  if !viewers[actor] then return end

  actor.static_aimed_id = id != 0 ? id : nil
end

--- Returns the removed static entity a player aims at in the overlay, after checking that the
-- overlay is on and that the row is a removed one of the map, and tells the player if there is
-- none.
-- @param actor [Player]
-- @return [Number row id, nil if there is none]
function StaticEnts:find_aimed_removed(actor)
  local id = viewers[actor] and actor.static_aimed_id

  if id and self.records[id]?.deleted_at != nil then
    return id
  end

  actor:notify('error.static.no_removed_aimed')
end

--- Restores the removed static entity a player aims at in the overlay, if the player may see
-- removed static entities, and tells them the outcome.
-- @param actor [Player]
function StaticEnts:request_restore(actor)
  if !self:can_see_removed(actor) then
    actor:notify('error.no_permission')

    return
  end

  if !Flux.check_data_loaded(actor) then return end

  local id = self:find_aimed_removed(actor)

  if id and self:restore(id) then
    actor:notify('notification.static.restored')
  end
end

--- Deletes for good the removed static entity a player aims at in the overlay, if the player has
-- the 'manage_static_entities' permission, and tells them the outcome.
-- @param actor [Player]
function StaticEnts:request_delete(actor)
  if !actor:can('manage_static_entities') then
    actor:notify('error.no_permission')

    return
  end

  if !Flux.check_data_loaded(actor) then return end

  local id = self:find_aimed_removed(actor)

  if !id then return end

  actor.static_aimed_id = nil

  self:delete(id, function(success)
    if IsValid(actor) then
      actor:notify(success ? 'notification.static.deleted' : 'error.static.not_deleted')
    end
  end)
end

--- Asks a player who has the 'manage_static_entities' permission to confirm, and then deletes
-- every removed static entity of the map for good and tells them the outcome.
-- @param actor [Player]
function StaticEnts:request_purge(actor)
  if !actor:can('manage_static_entities') then
    actor:notify('error.no_permission')

    return
  end

  if !Flux.check_data_loaded(actor) then return end

  local count = #self:get_removed_ids()

  if count == 0 then
    actor:notify('error.static.none_removed')

    return
  end

  actor:request_confirmation('ui.static.purge.title', 'ui.static.purge.message', function(target, confirmed)
    if !confirmed or !IsValid(target) or !target:can('manage_static_entities') then return end

    local purged = self:purge(function(success, deleted)
      if !IsValid(target) then return end

      if success then
        target:notify('notification.static.purged', { count = deleted })
      else
        target:notify('error.static.not_deleted')
      end
    end)

    if purged == 0 then
      target:notify('error.static.none_removed')
    end
  end, { arguments = { count = count } })
end
