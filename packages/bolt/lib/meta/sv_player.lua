--- Server-side player extensions of Bolt: setting and saving the player's role and their
-- individual and temporary permissions and those of their active character, running commands
-- as the player and teleporting.

local player_meta = FindMetaTable('Player')

player_meta.engine_set_user_group = player_meta.engine_set_user_group or player_meta.SetUserGroup

--- Gives the player a usergroup and, while Bolt is the admin mod, the role behind it. The
-- engine's usergroup becomes group. While Bolt is the admin mod, the role is networked,
-- on_role_taken / on_role_set are called on the roles involved and the role is saved to the
-- database unless one of them returns a value; while Bolt defers to another admin mod, the
-- usergroup is all that changes. The PlayerUserGroupChanged hook runs in both modes. While
-- Bolt is the admin mod that CAMI hears from, the change is signaled to CAMI as coming from
-- 'Bolt' unless it is silent. `Player:set_role_id` and `Player:SetUserGroup` change roles
-- through it.
-- @param group [String the usergroup of CAMI]
-- @param role_id [String the ID of the role while Bolt is the admin mod, nil otherwise]
-- @param silent [Boolean keep CAMI from hearing of the change]
function player_meta:change_usergroup(group, role_id, silent)
  local external = Bolt:uses_external_admin()
  local old_group = self:GetUserGroup()
  local old_role = Bolt:get_group_role(self:get_role())
  local role = Bolt:get_group_role(external and group or role_id)

  self:engine_set_user_group(group)

  if !external then
    self:set_nv('role', role_id)

    if (!old_role or old_role:on_role_taken(self, role) == nil)
      and (!role or role:on_role_set(self, old_role) == nil) then
      self:save_usergroup()
    end
  end

  --- Called on the server after a player's role has been set with `Player:set_role_id` or
  -- their usergroup with `Player:SetUserGroup`. Either role is nil when no registered role
  -- stands for its usergroup.
  -- @param target [Player The player whose role has changed]
  -- @param group [Role The player's new role]
  -- @param old_group [Role The role the player had before]
  hook.Run('PlayerUserGroupChanged', self, role, old_role)

  if !silent and old_group != group and Bolt:is_cami_provider() then
    CAMI.SignalUserGroupChanged(self, old_group, group, 'Bolt')
  end
end

--- Sets the player's role. The engine's usergroup becomes the usergroup of CAMI that the role
-- is (see `Bolt:get_cami_name`), so 'superadmin' for `admin`. While Bolt is the admin mod, the
-- role is also networked, on_role_taken / on_role_set are called on the roles involved and
-- the role is saved unless one of them returns a value; while Bolt defers to another admin
-- mod the usergroup is all that changes. The PlayerUserGroupChanged hook runs in both modes.
-- A change that is not silent is signaled to CAMI while Bolt is the admin mod. This is how
-- Bolt changes roles; `Bolt:set_role` also signals the change while Bolt defers to another
-- admin mod.
-- @param role_id='user' [String role ID]
-- @param silent=false [Boolean keep CAMI from hearing of the change]
function player_meta:set_role_id(role_id, silent)
  role_id = role_id or 'user'

  self:change_usergroup(Bolt:get_cami_name(role_id), role_id, silent)
end

--- Overrides the engine method, which takes a usergroup of CAMI in both modes, never a role ID.
-- While Bolt is the admin mod, the player gets the role that `Bolt:role_for_cami_group`
-- finds for the usergroup, so 'admin' gives `assistant`, 'superadmin' gives `admin` and a
-- usergroup that another admin mod has registered gives the role it has become, see
-- `Player:set_role_id`; a usergroup that stands for no role is kept as the role ID. While Bolt
-- defers to another admin mod, the usergroup is set as it is and that admin mod keeps its own
-- groups. A change that is not silent is signaled to CAMI as coming from 'Bolt' while Bolt is
-- the admin mod.
-- @param group='user' [String usergroup name]
-- @param silent=false [Boolean keep CAMI from hearing of the change]
function player_meta:SetUserGroup(group, silent)
  group = group or 'user'

  if Bolt:uses_external_admin() then
    self:change_usergroup(group, nil, silent)
  else
    self:set_role_id(Bolt:role_for_cami_group(group) or group, silent)
  end
end

--- Writes the player's current name and role to their database record, if they have one
-- and either has changed. The blank record of a bot is never saved. `Player:set_role_id`
-- calls it only while Bolt is the admin mod; another admin mod that Bolt defers to saves its
-- own groups.
function player_meta:save_usergroup()
  local record = self.record

  if !record or self:IsBot() then return end

  local name, role_id = self:name(), self:get_role()

  if record.fetched and record.name == name and record.role == role_id then return end

  record.name = name
  record.role = role_id
  record:save()
end

--- Returns the list of permission records of a relation of the player's user record, for
-- setting one of them. Reports an error in the console while the record has not loaded.
-- @param relation [String 'permissions' or 'temp_permissions']
-- @return [List<Permission/TempPermission> the records, nil while the user record has not
--   loaded]
function player_meta:get_permission_rows(relation)
  local record = self.record

  if !record then
    ErrorNoHalt('The permissions of '..tostring(self)..' cannot be set before their user record has loaded!\n')

    return
  end

  local rows = record:is_relation_loaded(relation) and record[relation]

  if !rows then
    rows = {}
    record[relation] = rows
  end

  return rows
end

--- Replaces the player's networked table of individual permissions. Does not touch the
-- database.
-- @param perm_table [Map PERM_ values keyed by permission ID]
function player_meta:set_permissions(perm_table)
  self:set_nv('permissions', perm_table)
end

--- Sets one of the player's individual permissions: updates the Permission records on the
-- player's database record and writes the change to the database right away (PERM_NO
-- destroys the record and takes it off the list), updates the networked table, then runs the
-- PlayerPermissionChanged hook. Does nothing but report an error while the player's record
-- has not loaded.
-- @param perm_id [String permission ID]
-- @param value [Number PERM_ALLOW or PERM_NEVER, or PERM_NO to remove the permission]
function player_meta:set_permission(perm_id, value)
  local rows = self:get_permission_rows('permissions')

  if !rows then return end

  local create = true

  for index, perm_row in ipairs(rows) do
    if perm_row.permission_id == perm_id then
      create = false

      if value != PERM_NO then
        if value != perm_row.object then
          perm_row.object = value

          Bolt:save_user_permission(self, perm_row)
        end
      else
        Bolt:destroy_permission_record(perm_row)
        table.remove(rows, index)
      end

      break
    end
  end

  if create and value != PERM_NO then
    local perm = Permission.new()
      perm.permission_id = perm_id
      perm.object = value
    table.insert(rows, perm)

    Bolt:save_user_permission(self, perm)
  end

  local perm_table = self:get_permissions()

  perm_table[perm_id] = value != PERM_NO and value or nil

  self:set_permissions(perm_table)

  --- Called on the server after a permission of a player has changed in one of the layers
  -- that `Bolt:get_permission_layer` consults: when one of the player's individual
  -- permissions has been set with `Player:set_permission`, and when the value that the
  -- player's active character sets for a permission has changed, which happens when a
  -- character is loaded, switched or dropped, when a lasting or temporary permission of the
  -- loaded character is set or removed, and when a temporary one expires. The temporary
  -- permissions of the player themselves run PlayerTempPermissionChanged instead. Use
  -- `Player:can` to learn what the player may do now.
  -- @param target [Player The player whose permission has changed]
  -- @param perm_id [String Permission ID]
  -- @param value [Number New value in the layer that has changed: PERM_ALLOW, PERM_NEVER, or
  --   PERM_NO when it was unset]
  hook.Run('PlayerPermissionChanged', self, perm_id, value)
end

--- Replaces the player's networked table of temporary permissions. Does not touch the
-- database.
-- @param perm_table [Map tables with value and expires (unix timestamp) fields, keyed by
--   permission ID]
function player_meta:set_temp_permissions(perm_table)
  self:set_nv('temp_permissions', perm_table)
end

--- Gives the player a temporary permission value that takes precedence over their regular
-- permissions until it expires. Updates the TempPermission records and the networked table.
-- Giving the value the player already has temporarily adds the duration to the time that is
-- left, up to `Bolt.max_temp_duration` from now; any other value starts counting from now.
-- The change is written to the database right away. The config is sent to the player again
-- if that has changed their right to edit configs, and the PlayerTempPermissionChanged hook
-- runs. Does nothing but report an error while the player's record has not loaded.
-- @param perm_id [String permission ID]
-- @param value [Number PERM_ value, normally PERM_ALLOW or PERM_NEVER]
-- @param duration [Number seconds until the permission expires]
function player_meta:set_temp_permission(perm_id, value, duration)
  local rows = self:get_permission_rows('temp_permissions')

  if !rows then return end

  local now = os.time()
  local expires = now + duration
  local changed

  for _, perm_row in ipairs(rows) do
    if perm_row.permission_id == perm_id then
      if perm_row.object == value then
        expires = Bolt:extend_expiry(time_from_timestamp(perm_row.expires), duration, now)
      else
        perm_row.object = value
      end

      perm_row.expires = to_datetime(expires)
      changed = perm_row

      break
    end
  end

  if !changed then
    changed = TempPermission.new()
      changed.permission_id = perm_id
      changed.object = value
      changed.expires = to_datetime(expires)
    table.insert(rows, changed)
  end

  Bolt:save_user_permission(self, changed)

  local perm_table = self:get_temp_permissions()

  perm_table[perm_id] = {
    value = value,
    expires = expires
  }

  self:set_temp_permissions(perm_table)

  Bolt:update_config_access(self)

  --- Called on the server after a temporary permission of a player has been given with
  -- `Player:set_temp_permission` or removed with `Bolt:delete_temp_permission`, which also
  -- happens when it expires. Use `Player:can` to learn what the player may do now.
  -- @param target [Player The player whose temporary permission has changed]
  -- @param perm_id [String Permission ID]
  -- @param value [Number The temporary value: PERM_ALLOW or PERM_NEVER, or PERM_NO when it
  --   was removed]
  hook.Run('PlayerTempPermissionChanged', self, perm_id, value)
end

--- Sets one of the permissions of the player's active character, which apply together with
-- the player's own permissions while that character is loaded, see
-- `Bolt:get_permission_layer`. Writes it to the database and runs the PlayerPermissionChanged
-- hook if the character's value has changed.
-- @param perm_id [String permission ID]
-- @param value [Number PERM_ALLOW or PERM_NEVER, or PERM_NO to remove the permission]
-- @return [Boolean false if no character is loaded or an argument is not valid]
-- @see [Bolt#set_character_permission]
function player_meta:set_character_permission(perm_id, value)
  return Bolt:set_character_permission(Bolt:get_active_character(self), perm_id, value)
end

--- Gives the player's active character a temporary permission value that takes precedence
-- over its lasting permissions until it expires.
-- @param perm_id [String permission ID]
-- @param value [Number PERM_ALLOW or PERM_NEVER]
-- @param duration [Number seconds until the permission expires]
-- @return [Boolean false if no character is loaded or an argument is not valid]
-- @see [Bolt#set_character_temp_permission]
function player_meta:set_character_temp_permission(perm_id, value, duration)
  return Bolt:set_character_temp_permission(Bolt:get_active_character(self), perm_id, value, duration)
end

--- Runs a command as this player, with the usual permission checks.
-- @param cmd [String command name and arguments without the leading slash, e.g. 'getup 5']
function player_meta:run_command(cmd)
  Flux.Command:interpret(self, cmd)
end

--- Moves the player to a position and unsticks them. The previous position is kept in
-- prev_pos, which the Return command uses.
-- @param pos [Vector]
function player_meta:teleport(pos)
  self.prev_pos = self:GetPos()
  self:SetPos(pos)
  self:unstuck()
end
