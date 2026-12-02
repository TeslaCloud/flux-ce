--- Server-side hooks of the Doors plugin: loads the doors when the framework loads its data,
-- writes the doors that have changed when it saves and applies the doors again after a map
-- cleanup, opens the door menu, toggles the lock of a door that is used while sprinting, checks
-- the conditions and the access lists of doors and releases the doors of deleted characters.

--- Loads the doors of the map when the framework loads its data.
function Doors:LoadData()
  self:load()
end

--- Writes the doors that are marked dirty, and the writes that have failed, when the framework
-- saves its data.
function Doors:SaveData()
  self:flush()
end

--- Writes the doors that are marked dirty before a map cleanup creates the doors of the map
-- again.
function Doors:PreCleanupMap()
  self:flush()
end

--- Applies the doors in memory to the doors that a map cleanup has created again.
function Doors:PostCleanupMap()
  self:apply_records()
end

--- Opens the door menu for the player if they are looking at a door within
-- `Doors.use_distance`. The client is sent what the player may know about the ownership of
-- the door (see `Doors:get_menu_info`) and, for staff with the 'manage_doors' permission,
-- the conditions of the door.
-- @param actor [Player]
function Doors:ShowSpare1(actor)
  local trace = actor:GetEyeTraceNoCursor()
  local entity = trace.Entity

  if IsValid(entity) and entity:is_door() and actor:is_in_reach(entity, self.use_distance) then
    --- Asks whether a player may lock and unlock a door. Called on the server when the player
    -- opens the menu of the door, when they use the door, when they ask to lock or unlock it
    -- from the menu and when a timed locking or unlocking of theirs completes. The Doors
    -- plugin itself allows it to those who pass the conditions of the door and to the
    -- characters that own the door or have access to it.
    -- @param actor [Player]
    -- @param entity [Entity the door]
    -- @return [Boolean return true to allow it; the player may not lock the door when nothing
    --   is returned]
    local can_lock = hook.Run('PlayerCanLockDoor', actor, entity) or false
    local conditions

    if actor:can('manage_doors') then
      conditions = entity.conditions
    end

    Cable.send(actor, 'fl_door_menu', entity, can_lock, conditions, self:get_menu_info(actor, entity))
  end
end

--- Throttles the use of doors and toggles the lock of a door when a player who is
-- allowed to lock it uses it while sprinting. If locking or unlocking takes time (the
-- doors_lock_time and doors_unlock_time configs), the use starts the timed action instead and
-- is blocked. Runs the PlayerUseDoor hook for every use of a door that is not blocked.
-- @param activator [Player]
-- @param entity [Entity the entity that is being used]
-- @return [Boolean false if the door is on cooldown, has just been locked or is about to
--   be locked or unlocked by a timed action, nil otherwise]
function Doors:PlayerUse(activator, entity)
  local cur_time = CurTime()

  if IsValid(entity) and entity:is_door() and activator:is_in_reach(entity, self.use_distance) then
    if !entity.next_use or entity.next_use <= cur_time then
      if hook.Run('PlayerCanLockDoor', activator, entity) and activator:IsSprinting() then
        local locked = entity:get_nv('fl_locked')

        if self:get_lock_time(!locked) > 0 then
          entity.next_use = cur_time + 1

          self:player_lock_door(activator, entity, !locked, true)

          return false
        end

        self:lock_door(entity, !locked)
        entity:Fire(locked ? 'Open' : 'Close')

        if !locked then
          entity.next_use = cur_time + 2

          return false
        end
      end

      entity.next_use = cur_time + 0.5

      --- Called on the server when a player uses a door that is within reach and not on its
      -- use cooldown, except for the use that has just locked the door.
      -- @param activator [Player]
      -- @param entity [Entity the door]
      hook.Run('PlayerUseDoor', activator, entity)
    else
      return false
    end
  end
end

--- Allows the player to lock and unlock the door if they satisfy its conditions, or if
-- their character owns the door or has been given access to it.
-- @param actor [Player]
-- @param entity [Entity the door]
-- @return [Boolean true if the player passes the door's conditions or has access to the
--   door, nil otherwise]
function Doors:PlayerCanLockDoor(actor, entity)
  local conditions = entity.conditions

  if conditions and Conditions:check(actor, conditions) then
    return true
  end

  if self:has_access(actor, entity) then
    return true
  end
end

--- Releases the doors of a character that is about to be deleted and takes away the access
-- it had to the doors of others.
-- @param _actor [Player the player who deletes the character]
-- @param id [Number ID of the character]
-- @param _character [Character the character that is about to be deleted]
function Doors:PreDeleteCharacter(_actor, id, _character)
  self:release_character(id)
end
