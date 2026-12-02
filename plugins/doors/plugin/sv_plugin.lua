--- Server side of the Doors plugin: locks doors and tells players what they may know about the
-- ownership of a door. How the doors are stored is in lib/sv_persistence.

local IsValid = IsValid
local pairs = pairs

Cable.check_networked_string('fl_door_info')

--- Locks or unlocks the door and plays the latch sound. The door is written by the next flush.
-- @param entity [Entity the door]
-- @param lock [Boolean true to lock, false to unlock]
function Doors:lock_door(entity, lock)
  self.properties['locked'].on_load(entity, lock)
  self:mark_dirty(entity)

  entity:EmitSound('doors/door_latch1.wav', 60)
end

--- Returns how long it takes a player to lock or to unlock a door.
-- @param lock [Boolean true for locking, false for unlocking]
-- @return [Number seconds from the doors_lock_time or the doors_unlock_time config; 0 means
--   that it happens at once]
function Doors:get_lock_time(lock)
  return math.max(tonumber(Config.get(lock ? 'doors_lock_time' : 'doors_unlock_time')) or 0, 0)
end

--- Makes a player lock or unlock a door. It happens at once unless the doors_lock_time or the
-- doors_unlock_time config is above 0: then the player starts a timed action ('lock_door' or
-- 'unlock_door') that lasts as long as they keep looking at the door from nearby, and the
-- door is locked or unlocked when it completes, provided that the player still passes
-- PlayerCanLockDoor. Whether the player may lock the door at all is up to the caller.
-- @param actor [Player]
-- @param entity [Entity the door]
-- @param lock [Boolean true to lock, false to unlock]
-- @param move=false [Boolean also close the door when it is locked and open it when it is
--   unlocked]
-- @return [Boolean true if the door has been locked or unlocked or the timed action has
--   started, false if the player is busy with something else]
function Doors:player_lock_door(actor, entity, lock, move)
  local duration = self:get_lock_time(lock)

  if duration <= 0 then
    self:lock_door(entity, lock)

    if move then
      entity:Fire(lock ? 'Close' : 'Open')
    end

    return true
  end

  return actor:start_timed_action(lock ? 'lock_door' : 'unlock_door', duration, {
    text = lock ? 'ui.hud.bar_text.lock_door' : 'ui.hud.bar_text.unlock_door',
    condition = Flux.TimedAction:looking_at(entity, self.use_distance),
    callback = function(target, success)
      if !success or !IsValid(entity) or !hook.Run('PlayerCanLockDoor', target, entity) then return end

      Doors:lock_door(entity, lock)

      if move then
        entity:Fire(lock ? 'Close' : 'Open')
      end
    end
  })
end

--- Collects what a player is told about the ownership of a door when they open its menu.
-- @param actor [Player]
-- @param entity [Entity the door]
-- @return [Map ownable (Boolean), owned (Boolean), level (Number access level of the
--   player), price (Number) and currency (String, may be nil) of the door, group_size
--   (Number of doors in its group); owner_name (String the name under which the player sees
--   the owner, nil while no player plays it; see `Doors:get_access_name`) for those who manage
--   the door and for staff; text (String) and access (List of Maps with id, level and the name
--   under which the player sees the character, nil while no player plays it, sorted by id) for
--   those who manage the door; refund (Number) and
--   refund_currency (String, may be nil) for the owner]
function Doors:get_menu_info(actor, entity)
  local root = self:get_root(entity)
  local state = self:get_state(root)
  local owner = state.owner
  local level = self:get_access_level(actor, root)
  local price, currency = self:get_price(root)
  local info = {
    ownable = state.ownable or false,
    owned = owner != nil,
    level = level,
    price = price,
    currency = currency,
    group_size = #self:get_group(root)
  }

  if owner and (level >= DOOR_ACCESS_MANAGE or actor:can('manage_doors')) then
    info.owner_name = self:get_access_name(actor, owner.id, root)
  end

  if level >= DOOR_ACCESS_MANAGE then
    local access = {}

    for character_id, entry in pairs(state.access or {}) do
      access[#access + 1] = {
        id = character_id,
        name = self:get_access_name(actor, character_id, root),
        level = entry.level
      }
    end

    table.sort(access, |a, b| -> a.id < b.id)

    info.text = state.text or ''
    info.access = access
  end

  if level >= DOOR_ACCESS_OWNER then
    info.refund, info.refund_currency = self:get_refund(root)
  end

  return info
end

--- Sends a player what `Doors:get_menu_info` returns for a door, so that their door
-- management menu shows the current state.
-- @param actor [Player]
-- @param entity [Entity the door]
function Doors:send_info(actor, entity)
  if !IsValid(actor) then return end

  Cable.send(actor, 'fl_door_info', entity, self:get_menu_info(actor, entity))
end
