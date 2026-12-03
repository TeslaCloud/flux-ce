--- Core of the Bolt library: the registries of roles and permissions, the permission and
-- immunity checks and the parsing of human-readable ban durations. Also defines the `role`
-- pipeline that loads role files; the `can` global is defined for each realm in
-- `cl_bolt.lua` and `sv_bolt.lua`, and the ban records in `sv_bans.lua`.
-- Permissions are decided in layers, see `Bolt:get_permission_layer`: the player's and the
-- active character's own permissions, where a denial wins, then the role. A player who
-- simulates the permissions of a role or of another player (`Bolt:get_simulation`, the
-- Simulate command) is decided by those instead, and never allowed more than they really are.
-- The immunity checks come in two kinds: `Bolt:check_immunity` compares two players who are on
-- the server, and `Bolt:check_role_immunity` together with the server's `Bolt:is_root_steam_id`
-- does the same for somebody who is not, going by the role that is stored for them.

local IsValid = IsValid
local isstring = isstring
local isnumber = isnumber
local pairs = pairs
local os_time = os.time
local negative_huge = -math.huge

local roles = Bolt.roles or {}
local permissions = Bolt.permissions or {}
local players = Bolt.players or {}
local bans = Bolt.bans or {}
Bolt.roles = roles
Bolt.permissions = permissions
Bolt.players = players
Bolt.bans = bans

--- Returns every registered permission, grouped by category.
-- @return [Map permission data tables keyed by category, then by permission ID]
function Bolt:get_permissions()
  return permissions
end

--- Returns every registered permission in one flat table, ignoring categories.
-- @return [Map permission data tables keyed by permission ID]
function Bolt:get_all_permissions()
  local perm_table = {}

  for _, category in pairs(permissions) do
    for id, permission in pairs(category) do
      perm_table[id] = permission
    end
  end

  return perm_table
end

--- Returns a registered permission by its exact ID.
-- @param id [String permission ID]
-- @return [Map permission data (id, name, description, category), or nil if there is no such
--   permission]
function Bolt:get_permission(id)
  for _, category in pairs(permissions) do
    local found = category[id]

    if found then
      return found
    end
  end
end

--- Removes a permission from every category it is registered under. The roles keep what
-- they allow or deny for it.
-- @param id [String permission ID]
function Bolt:remove_permission(id)
  for _, category in pairs(permissions) do
    category[id] = nil
  end
end

--- Returns every registered role.
-- @return [Map Role objects keyed by role ID]
function Bolt:get_roles()
  return roles
end

--- Returns the admin system's player table. Nothing in Bolt writes to it.
-- @return [Map]
function Bolt:get_players()
  return players
end

--- Returns the ban cache. It is only filled on the server, once the database is ready.
-- @return [Map Ban records keyed by SteamID]
function Bolt:get_bans()
  return bans
end

--- Builds the own_permissions table of a role given as a plain table, which counts every entry
-- it has as decided by the role itself.
-- @param perms [Map permission entries keyed by object name, then by action]
-- @return [Map true keyed by object name, then by action]
local function own_entries(perms)
  local own = {}

  for object, actions in pairs(perms) do
    local entries = {}

    for action in pairs(actions) do
      entries[action] = true
    end

    own[object] = entries
  end

  return own
end

--- Stores a role under the given ID, inheriting the permissions and unset fields of the role
-- named in data.base if that role is already registered. A field counts as unset while it is
-- nil and, for a role from a role file, also while it holds the default of the Role class
-- (such as the immunity of 0 and the name 'Undefined') because the file never assigned it,
-- see `own_fields` and the `role` pipeline; a value the file assigns is kept, even if it is
-- the default. Roles registered earlier that are based on the new role get its permissions
-- too, except for the actions they set themselves.
-- A role file whose ID is already registered adds its permissions to that role instead: the
-- allowed and denied actions of data, with their callbacks, replace what the registered role
-- had for the same actions and count as its own, `allow_anything` carries over, and the
-- entries are copied into every role based on it, recursively, except where a role decided
-- the same action itself. The other fields of data are ignored then, and an existing role is
-- never replaced. A role that is stored is also registered as a usergroup of CAMI, see
-- `Bolt:register_cami_usergroup`. Does nothing unless id is a string.
-- ```
-- -- A project plugin's roles/sh_user.lua: lets every player run the plugin's Report command.
-- function ROLE:define_permissions()
--   can 'report'
-- end
-- ```
-- @param id [String role ID]
-- @param data [Role role object (a plain table of role fields also works), modified in place]
-- @see [Role#register]
function Bolt:create_role(id, data)
  if !isstring(id) then return end

  local existing = roles[id]

  if existing then
    if data.can_anything then
      existing.can_anything = true
    end

    self:merge_permissions(existing, data.permissions or {}, true)

    return
  end

  data.id = id
  data.permissions = data.permissions or {}
  data.own_permissions = data.own_permissions or own_entries(data.permissions)

  if data.base then
    local parent = roles[data.base]

    if parent then
      local copy = table.Copy(parent)

      table.safe_merge(copy.permissions, data.permissions)

      data.permissions = copy.permissions

      local own_fields = data.own_fields

      for key, value in pairs(copy) do
        if key == 'permissions' or key == 'own_permissions' or key == 'own_fields' then continue end

        if data[key] == nil or (own_fields and !own_fields[key] and Role[key] != nil) then
          data[key] = value
        end
      end
    end
  end

  roles[id] = data

  for _, child_role in pairs(roles) do
    if child_role.base == id and child_role != data then
      self:merge_permissions(child_role, data.permissions)
    end
  end

  self:register_cami_usergroup(data)
end

--- Copies permission entries (allowed or denied actions, with their callbacks) into a role
-- and, through it, into every registered role based on it. An entry is skipped for a role
-- whose own role files decided the same action (see `Role:set_own`), and is then not passed
-- on to the roles based on that role either, since they take after it.
-- @param role [Role]
-- @param perms [Map permission entries (allowed, callback) keyed by object name, then by
--   action, as in Role#get_permissions]
-- @param as_own=false [Boolean take the entries as decided by the role itself: they replace
--   what it had for the same actions and are recorded in its own_permissions]
function Bolt:merge_permissions(role, perms, as_own)
  role.permissions = role.permissions or {}
  role.own_permissions = role.own_permissions or own_entries(role.permissions)

  local applied = {}

  for object, actions in pairs(perms) do
    local target = role.permissions[object] or {}
    local own = role.own_permissions[object] or {}
    local copied = {}

    for action, entry in pairs(actions) do
      if as_own or !own[action] then
        target[action] = entry
        copied[action] = entry
      end

      if as_own then
        own[action] = true
      end
    end

    role.permissions[object] = target
    role.own_permissions[object] = own
    applied[object] = copied
  end

  local role_id = role.role_id or role.id

  for _, child_role in pairs(roles) do
    if child_role.base == role_id and child_role != role then
      self:merge_permissions(child_role, applied)
    end
  end
end

--- Allows a command that names a role in its `permission` field to that role, and does the
-- same for its subcommands, see `Bolt:allow_command_roles`. When Bolt defers to another admin
-- mod, the privilege of the command is registered again, so that its minimum access follows
-- the role.
-- @param cmd [Command]
function Bolt:allow_command_role(cmd)
  local role_id = cmd.permission

  if isstring(role_id) and cmd:has_own_permission() then
    local role = roles[role_id]

    if role then
      local perm_id = cmd:get_permission()

      self:merge_permissions(role, { anything = { [perm_id] = { allowed = true } } })

      if self:uses_external_admin() then
        self:register_cami_privilege(self:get_permission(perm_id))
      end
    else
      ErrorNoHalt("The '"..cmd:get_full_id().."' command names the '"..role_id.."' role, which does not exist!\n")
    end
  end

  for _, subcommand in ipairs(cmd:get_subcommands()) do
    self:allow_command_role(subcommand)
  end
end

--- Allows every command that names a role in its `permission` field to that role and to the
-- roles based on it, except where a role file decided the command itself: a `cannot` for
-- the command in a role file keeps it from that role and the roles based on it. The same goes
-- for a subcommand with a permission of its own (`permission_id`), which is allowed under
-- that permission; the `permission` field of a subcommand without one is ignored. A command
-- whose role is not registered is reported in the console and stays unallowed.
-- @see [Bolt#merge_permissions]
function Bolt:allow_command_roles()
  for _, cmd in pairs(Flux.Command.stored) do
    self:allow_command_role(cmd)
  end
end

--- Stores a permission data table under a category. A permission that already exists there
-- is kept unless force is set.
-- @param id [String permission ID; nothing happens without one]
-- @param category='general' [String category name or language phrase]
-- @param data [Map permission data (name, description, category); id is written into it]
-- @param force=false [Boolean replace an existing permission with the same ID]
-- @see [Bolt#register_permission]
function Bolt:add_permission(id, category, data, force)
  if !id then return end

  category = category or 'general'
  data.id = id
  permissions[category] = permissions[category] or {}

  if !permissions[category][id] or force then
    permissions[category][id] = data

    if self:uses_external_admin() then
      self:register_cami_privilege(data)
    end
  end
end

--- Registers a permission that can then be checked with actor:can(id), and that the
-- permission editor lists under its category. Registering a permission does not allow it for
-- anybody: the role files allow it to roles with `can`, and roles based on those inherit it.
-- The name and the description are language phrases or text. Without a name the permission
-- is shown with the `permission.<id>.name` phrase, and without a description with the
-- `permission.<id>.description` phrase, or with 'permission.no_description' when it has a
-- name.
-- ```
-- function Doors:RegisterPermissions()
--   Bolt:register_permission('manage_doors', nil, nil, 'permission.categories.level_design')
-- end
--
-- -- roles/sh_assistant.lua
-- function ROLE:define_permissions()
--   can 'manage_doors'
-- end
-- ```
-- @param id [String permission ID; nothing happens if it is empty or not a string]
-- @param name=nil [String display name or language phrase; `permission.<id>.name` if nil]
-- @param description=nil [String description or language phrase; if nil,
--   `permission.<id>.description` when name is nil too and 'permission.no_description'
--   otherwise]
-- @param category='general' [String category name or language phrase]
function Bolt:register_permission(id, name, description, category)
  if !isstring(id) or id == '' then return end

  local data = {}
    data.id = id:to_id()
    data.description = description or (name ? 'permission.no_description' : 'permission.'..data.id..'.description')
    data.category = category or 'general'
    data.name = name or 'permission.'..data.id..'.name'
  self:add_permission(id, category, data, true)
end

local function register_permission_ids(cmd, category)
  local perm_id = cmd.permission_id

  category = cmd.category or category

  if isstring(perm_id) and perm_id != '' and !Bolt:get_permission(perm_id) then
    Bolt:add_permission(perm_id, category, {
      name = cmd:get_full_name(),
      description = cmd.description or 'permission.no_description',
      category = category or 'general'
    })
  end

  for _, subcommand in ipairs(cmd:get_subcommands()) do
    register_permission_ids(subcommand, category)
  end
end

--- Registers the permissions of a command: one named after the command's ID, or after its
-- `permission_id` if it sets one, built from the command's name, description and category,
-- and one for every subcommand that names its own `permission_id`, built from the subcommand's
-- full name and description. A `permission_id` that is registered already is kept as it is.
-- Role files allow these permissions under their IDs.
-- @param cmd [Command command table; nothing happens if it is nil]
function Bolt:permission_from_command(cmd)
  if !cmd then return end

  if !cmd.permission_id then
    self:register_permission(cmd.id, cmd.name, cmd.description, cmd.category)
  end

  register_permission_ids(cmd)
end

--- Reads the value that one layer of a player's own permissions (the player's, or their
-- active character's) sets for an action: an unexpired temporary value comes first, then the
-- lasting one. Only `PERM_ALLOW` and `PERM_NEVER` decide anything; `PERM_NO`, a missing value
-- and an expired temporary value leave the action to the next layer.
-- @param temp_entry [Map temporary permission with value and expires (unix timestamp) fields,
--   or nil]
-- @param value [Number lasting PERM_ value, or nil]
-- @param now=os.time() [Number unix timestamp to compare the expiry with]
-- @return [Number PERM_ALLOW or PERM_NEVER, nil if the layer does not decide the action,
--   Boolean true if the temporary value decides it]
function Bolt:get_layer_value(temp_entry, value, now)
  if istable(temp_entry) and (tonumber(temp_entry.expires) or 0) > (now or os_time()) then
    local temp_value = temp_entry.value

    if temp_value == PERM_ALLOW or temp_value == PERM_NEVER then
      return temp_value, true
    end
  end

  if value == PERM_ALLOW or value == PERM_NEVER then
    return value, false
  end
end

--- The permission that is never simulated: it is always decided by what the player really may
-- do, so that the Simulate command, and with it `/simulate stop`, keeps working while its
-- player simulates permissions that do not include it.
Bolt.simulate_permission = 'simulate'

--- Returns what a player simulates, if anything (see `Bolt:simulate_role` and
-- `Bolt:simulate_player` on the server). The client only knows the simulation of the local
-- player.
-- @param actor [Player]
-- @return [Map role (String the ID of the simulated role, nil for a simulated player without a
--   registered one) and, when a player is simulated, root (Boolean) and the permissions,
--   temp_permissions, character_permissions and character_temp_permissions the player had when
--   the simulation began; nil for a player who simulates nothing]
function Bolt:get_simulation(actor)
  return actor:get_nv('bolt_simulation')
end

--- Checks whether a player is root, as far as the permission checks are concerned: a root
-- player who simulates the permissions of a role, or of a player who is not root, is not.
-- This is what the `PlayerIsRoot` hook, and with it `Player:is_root`, answers with.
-- @param target [Player]
-- @return [Boolean true for root players, nil otherwise]
function Bolt:is_root(target)
  local root = target:get_nv('bolt_root')

  if root then
    local simulation = self:get_simulation(target)

    if simulation and !simulation.root then return end
  end

  return root
end

--- Decides an action by what a player really may do, whatever they simulate, and names the
-- layer that decides it, see `Bolt:get_permission_layer`. The root access of a player who
-- simulates permissions is also read from the player, since `Player:is_root` answers for the
-- simulation.
-- @param actor [Player a valid player]
-- @param action [String permission ID]
-- @param object=nil [String object name the permission was allowed for, passed on to Role#can]
-- @return [Boolean whether the action is allowed (a role permission callback's return value
--   is passed through as is), String the deciding layer]
function Bolt:get_real_permission_layer(actor, action, object)
  if actor:is_root() or (self:get_simulation(actor) and actor:get_nv('bolt_root')) then
    return true, 'root'
  end

  local now = os_time()
  local char_value, char_temporary = self:get_layer_value(actor:get_character_temp_permission(action),
    actor:get_character_permission(action), now)
  local user_value, user_temporary = self:get_layer_value(actor:get_temp_permission(action),
    actor:get_permission(action), now)
  local char_layer = char_temporary ? 'character_temporary' : 'character'
  local user_layer = user_temporary ? 'user_temporary' : 'user'

  if char_value == PERM_NEVER then
    return false, char_layer
  elseif user_value == PERM_NEVER then
    return false, user_layer
  elseif char_value == PERM_ALLOW then
    return true, char_layer
  elseif user_value == PERM_ALLOW then
    return true, user_layer
  end

  if self:uses_external_admin() then
    local answer = self:ask_cami(actor, action, object)

    if answer != nil then
      return answer, 'cami'
    end
  end

  local role = actor:get_role_table()

  if isfunction(role.can) then
    return role:can(actor, action, object), 'role'
  end

  return false, 'role'
end

--- Decides an action by what a player simulates: the root access and the own permissions
-- that were copied from a simulated player, where a denial wins, then the simulated role.
-- Another admin mod is not asked.
-- @param actor [Player the player who simulates, passed to the callbacks of the role]
-- @param simulation [Map see `Bolt:get_simulation`]
-- @param action [String permission ID]
-- @param object [String object name]
-- @return [Boolean whether the simulated permissions allow the action (a role permission
--   callback's return value is passed through as is)]
function Bolt:get_simulated_permission(actor, simulation, action, object)
  if simulation.root then
    return true
  end

  local now = os_time()
  local user_permissions, user_temp_permissions = simulation.permissions, simulation.temp_permissions
  local char_permissions, char_temp_permissions = simulation.character_permissions,
    simulation.character_temp_permissions
  local char_value = self:get_layer_value(char_temp_permissions and char_temp_permissions[action],
    char_permissions and char_permissions[action], now)
  local user_value = self:get_layer_value(user_temp_permissions and user_temp_permissions[action],
    user_permissions and user_permissions[action], now)

  if char_value == PERM_NEVER or user_value == PERM_NEVER then
    return false
  elseif char_value == PERM_ALLOW or user_value == PERM_ALLOW then
    return true
  end

  local role = self:find_group(simulation.role)

  if role and isfunction(role.can) then
    return role:can(actor, action, object)
  end

  return false
end

--- Limits what a simulation answers to what the player really has, when both allow an action:
-- the simulated answer when the real one is true, the lower of two numbers, and otherwise the
-- real answer. Limits are compared as plain numbers; having no limit is expressed as true.
-- @param simulated [Any what the simulated permissions answer, neither false nor nil]
-- @param real [Any what the player really has, neither false nor nil]
-- @return [Any]
local function limit_simulated(simulated, real)
  if real == true then
    return simulated
  end

  if isnumber(simulated) and isnumber(real) and simulated < real then
    return simulated
  end

  return real
end

--- Decides whether a player may perform an action and names the layer that decides it.
-- A player's own permissions come in two layers, those of the player (`'user'`) and those of
-- the active character (`'character'`), and in each of them an unexpired temporary value
-- comes before the lasting one (`'user_temporary'`, `'character_temporary'`). They are
-- consulted in this order:
--
-- 1. `'root'`: root players are always allowed.
-- 2. If either layer says `PERM_NEVER`, the action is denied, the character's denial being
--    named first. A character cannot undo what the player is denied.
-- 3. Otherwise, if either layer says `PERM_ALLOW`, the action is allowed, the character's
--    permission being named first. A character can be allowed what the role does not allow.
-- 4. `'cami'`: when Bolt defers to another admin mod (`bolt_external_admin`), that admin mod
--    decides a permission that is registered as a privilege, if it answers right away, see
--    `Bolt:ask_cami`.
-- 5. `'role'`: the player's role, together with the roles it is based on; when another admin
--    mod gives the usergroups, the role that stands for the usergroup, see
--    `Bolt:get_group_role`.
--
-- The character layer only applies while the character is loaded. Invalid players (such as
-- the server console) and an empty action are always allowed, with no layer. Immunity is not
-- a permission: `Bolt:check_immunity` only compares roles, so character permissions never
-- change whom a player may act on.
--
-- A player who simulates permissions (see `Bolt:get_simulation`) is decided by the
-- `'simulation'` layer instead: the action is allowed when the simulated permissions allow it
-- and the player may really perform it as well, so a simulation takes permissions away and
-- never adds any. The same goes for the return values of role permission callbacks, such as
-- limits: of two numbers the lower one is returned, the simulated value is returned as is when
-- the player is really answered true, and otherwise the player's real value is returned.
-- `Bolt.simulate_permission` is the exception: it is always decided by the layers above, which
-- is what lets the player end the simulation.
-- ```
-- local allowed, layer = Bolt:get_permission_layer(target, 'physgun')
-- -- true, 'character' when the active character was granted the physgun
-- ```
-- @param actor [Player]
-- @param action [String permission ID]
-- @param object=nil [String object name the permission was allowed for, passed on to Role#can]
-- @return [Boolean whether the action is allowed (a role permission callback's return value
--   is passed through as is, within the player's real value for the `'simulation'` layer),
--   String the deciding layer, nil when no layer applies]
function Bolt:get_permission_layer(actor, action, object)
  if !IsValid(actor) or action == '' then
    return true
  end

  local simulation = actor:get_nv('bolt_simulation')

  if !simulation or action == self.simulate_permission then
    return self:get_real_permission_layer(actor, action, object)
  end

  local allowed = self:get_simulated_permission(actor, simulation, action, object)

  if !allowed then
    return false, 'simulation'
  end

  local really_allowed = self:get_real_permission_layer(actor, action, object)

  if !really_allowed then
    return false, 'simulation'
  end

  return limit_simulated(allowed, really_allowed), 'simulation'
end

--- Checks whether a player may perform an action. This is what `Player:can` answers with, on
-- both realms; see `Bolt:get_permission_layer` for how it is decided. When Bolt defers to
-- another admin mod (`bolt_external_admin`), root access and the permissions set on the
-- player and their character still come first, and CAMI is asked in place of the role.
-- @param actor [Player]
-- @param action [String permission ID; an empty string is always allowed]
-- @param object=nil [String object name the permission was allowed for, passed on to Role#can]
-- @return [Boolean whether the action is allowed (a role permission callback's return value is
--   passed through as is, or limited to the player's real value while they simulate
--   permissions)]
function Bolt:can(actor, action, object)
  return (self:get_permission_layer(actor, action, object))
end

--- The longest duration of a temporary character permission, in seconds: ten years.
Bolt.max_temp_duration = 60 * 60 * 24 * 365 * 10

--- Checks whether a value can be the duration of a temporary character permission: a number
-- of seconds above 0 and at most `Bolt.max_temp_duration`.
-- @param duration [Any]
-- @return [Boolean]
function Bolt:is_temp_duration(duration)
  return isnumber(duration) and duration > 0 and duration <= self.max_temp_duration
end

--- Returns when a temporary permission ends once it is given again with the value it has:
-- the duration is added to the time it has left, and it never lasts longer than
-- `Bolt.max_temp_duration` from now.
-- @param expires [Number unix timestamp at which it ends now, nil if it cannot be read]
-- @param duration [Number seconds to add]
-- @param now=os.time() [Number unix timestamp of now]
-- @return [Number unix timestamp at which it ends]
function Bolt:extend_expiry(expires, duration, now)
  now = now or os_time()

  return math.min(math.max(expires or 0, now) + duration, now + self.max_temp_duration)
end

--- Returns the role registered under the given ID.
-- @param id [String role ID]
-- @return [Role the role, or nil if there is none]
function Bolt:find_group(id)
  return roles[id]
end

--- Finds a role by what a person would type for it: its ID or its name, matched exactly but
-- in any case.
-- ```
-- Bolt:find_role('Admin')         -- the 'admin' role
-- Bolt:find_role('Administrator') -- the 'admin' role, by its name
-- ```
-- @param text [String role ID or role name]
-- @return [Role the role, or nil if no role has this ID or name]
function Bolt:find_role(text)
  if !isstring(text) or text == '' then return end

  if roles[text] then return roles[text] end

  local lower = text:utf8lower()

  for id, role in pairs(roles) do
    if id:utf8lower() == lower then
      return role
    end
  end

  for _, role in pairs(roles) do
    if isstring(role.name) and role.name:utf8lower() == lower then
      return role
    end
  end
end

--- Checks whether a role with the given ID is registered. The role itself is returned rather
-- than a strict boolean.
-- @param id [String role ID]
-- @return [Role the role (truthy), or nil if it does not exist]
function Bolt:group_exists(id)
  return self:find_group(id)
end

--- Compares the immunity of two roles, either of which may be missing. A missing role counts
-- as lower than every registered role, and a role without a numeric immunity always passes.
-- @param actor_role [Role the role of the player performing the action, or nil]
-- @param target_role [Role the role of whoever is acted on, or nil]
-- @param can_equal [Boolean also pass when both roles have the same immunity]
-- @return [Boolean]
local function compare_immunity(actor_role, target_role, can_equal)
  local immunity1 = !actor_role and negative_huge or actor_role.immunity
  local immunity2 = !target_role and negative_huge or target_role.immunity

  if !isnumber(immunity1) or !isnumber(immunity2) then
    return true
  end

  if immunity1 > immunity2 then
    return true
  end

  if can_equal and immunity1 == immunity2 then
    return true
  end

  return false
end

--- Checks whether a player's role has enough immunity to act on another player. A player may
-- always act on themselves, and a root player on anyone. Also passes when either player is
-- invalid or a registered role has no numeric immunity. A role ID that is not registered
-- counts as lower than every registered role. When another admin mod gives the usergroups
-- (`bolt_external_admin`), the roles that stand for the usergroups are compared, see
-- `Bolt:get_group_role`: two usergroups that are no Bolt roles rank by the usergroup of CAMI
-- they inherit from at the root, 'user' below 'admin' below 'superadmin'.
-- @param actor [Player the player performing the action]
-- @param target [Player the player being acted on]
-- @param can_equal=false [Boolean also pass when both roles have the same immunity]
-- @return [Boolean true if the player may act on the target]
function Bolt:check_immunity(actor, target, can_equal)
  if !IsValid(actor) or !IsValid(target) then
    return true
  end

  if actor == target or actor:is_root() then
    return true
  end

  return compare_immunity(self:get_group_role(actor:get_role()), self:get_group_role(target:get_role()), can_equal)
end

--- Checks whether a player's role has enough immunity to act on the holder of a role. This
-- is `Bolt:check_immunity` for a target who is not on the server and is only known by the
-- role stored for them. An invalid player (the server console) and a root player always
-- pass, and so does everybody when a registered role has no numeric immunity. A role ID that
-- is not registered counts as lower than every registered role. The ID is a Bolt role in both
-- modes, so that deferring to another admin mod, `admin` still ranks above `gamemaster`.
-- @param actor [Player the player performing the action]
-- @param role_id [String ID of the role of whoever is acted on]
-- @param can_equal=false [Boolean also pass when both roles have the same immunity]
-- @return [Boolean true if the player may act on the holder of that role]
-- @see [Bolt#check_immunity]
function Bolt:check_role_immunity(actor, role_id, can_equal)
  if !IsValid(actor) or actor:is_root() then
    return true
  end

  return compare_immunity(self:get_group_role(actor:get_role()), self:find_group(role_id), can_equal)
end

local function lookup_permission(id)
  local found = Bolt:get_permission(id)

  if found then
    return found
  end

  local lower = id:utf8lower()

  for _, category in pairs(permissions) do
    for perm_id, perm in pairs(category) do
      if perm_id:utf8lower() == lower then
        return perm
      end
    end
  end
end

--- Finds a registered permission by what a person would type for it: its ID, or the ID or
-- an alias of the command the permission belongs to, matched exactly but in any case.
-- ```
-- Bolt:find_permission('spawn_props') -- the 'spawn_props' permission
-- Bolt:find_permission('perms')       -- the permission of the Permission command
-- ```
-- @param id [String permission ID, command ID or command alias]
-- @return [Map permission data (id, name, description, category), or nil if there is no such
--   permission]
function Bolt:find_permission(id)
  if !isstring(id) or id == '' then return end

  local found = lookup_permission(id)

  if found then
    return found
  end

  local cmd = Flux.Command:find_by_id(id)

  if cmd then
    return lookup_permission(cmd:get_permission())
  end
end

--- Loads every role file in a folder through the 'role' pipeline. Each file fills in the ROLE
-- global and is registered under its file name without the sh_/cl_/sv_ prefix. A role file
-- whose ID is already registered adds its permissions to that role, see `Bolt:create_role`.
-- @param directory [String folder path, as taken by Pipeline.include_folder]
-- @see [Role#register]
function Bolt:include_roles(directory)
  Pipeline.include_folder('role', directory)
end

do
  local tokens = {
    second = 1,
    sec = 1,
    minute = 60,
    min = 60,
    hour = 60 * 60,
    day = 60 * 60 * 24,
    week = 60 * 60 * 24 * 7,
    month = 60 * 60 * 24 * 30,
    mon = 60 * 60 * 24 * 30,
    year = 60 * 60 * 24 * 365,
    yr = 60 * 60 * 24 * 365,
    permanently = 0,
    perma = 0,
    perm = 0,
    pb = 0,
    forever = 0,
    moment = 1
  }

  local num_tokens = {
    one = 1,
    two = 2,
    three = 3,
    four = 4,
    five = 5,
    six = 6,
    seven = 7,
    eight = 8,
    nine = 9,
    ten = 10,
    few = 5,
    couple = 2,
    bunch = 120,
    lot = 1_000_000,
    dozen = 12,
    noscope = 420
  }

  --- Checks whether a duration is one of the words that stand for a permanent one, such as
  -- 'perma', 'permanently' or 'forever'.
  -- @param str [String duration text]
  -- @return [Boolean]
  function Bolt:is_permanent_time(str)
    if !isstring(str) then return false end

    local word = str:Trim():lower()

    return tokens[word] == 0 or tokens[word:trim_end('s')] == 0
  end

  --- Converts a human-readable duration into seconds. Bare numbers are taken as minutes, and
  -- words such as 'perma' or 'forever' (as well as text with no recognizable duration) give 0,
  -- which bans treat as permanent.
  -- ```
  -- Bolt:interpret_ban_time(30)                  -- 1800
  -- Bolt:interpret_ban_time('15')                -- 900
  -- Bolt:interpret_ban_time('2 hours')           -- 7200
  -- Bolt:interpret_ban_time('1 week 3 days')     -- 864000
  -- Bolt:interpret_ban_time('couple of minutes') -- 120
  -- Bolt:interpret_ban_time('perma')             -- 0
  -- ```
  -- @param str [String/Number duration text, or a number of minutes]
  -- @return [Number/Boolean duration in seconds, or false if str is neither a string nor a number]
  function Bolt:interpret_ban_time(str)
    if isnumber(str) then return str * 60 end
    if !isstring(str) then return false end

    str = str:trim_end(' ')
    str = str:trim_start(' ')
    str = str:Replace("'", '')
    str = str:lower()

    local number = tonumber(str)

    if number then
      return number * 60
    end

    str = str:Replace('-', '')

    local result = 0
    local num = 0

    for _, piece in ipairs(str:split(' ')) do
      local n = tonumber(piece)

      piece = piece:trim_end('s')

      if n then
        num = n
      elseif num_tokens[piece] then
        num = num_tokens[piece]
      elseif tokens[piece] then
        local tok = tokens[piece]

        if tok == 0 then
          return 0
        end

        result += tok * num
        num = 0
      end
    end

    return result
  end
end

--- Runs a role file with the `ROLE` global standing for a new Role of the file's ID, and
-- registers the role. While the file runs, `ROLE` is a stand-in that passes every read and
-- assignment on to the role and records the fields the file assigns in the role's
-- `own_fields`, so that `Bolt:create_role` inherits the others from the base role. The
-- stand-in stays in place while the role registers.
Pipeline.register('role', function(id, file_name, _pipe)
  local role = Role.new(id)
  local own_fields = {}

  role.own_fields = own_fields

  ROLE = setmetatable({}, {
    __index = role,
    __newindex = function(_proxy, key, value)
      own_fields[key] = true
      role[key] = value
    end
  })

  require_relative(file_name)

  role:register()

  ROLE = nil
end)
