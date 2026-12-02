--- Server side of permission simulation: a player takes on, for a while, the permissions of a
-- role or of another player, to see the server as its holder does. The simulation is kept in
-- the `bolt_simulation` networked variable of the player, which only that player receives,
-- and `Bolt:get_permission_layer` decides every permission check of the player by it for as
-- long as it is set (see `Bolt:get_simulation`). It is never saved, so it ends when the
-- player leaves.
--
-- A simulation only ever takes permissions away: an action is allowed when the simulated
-- permissions allow it and the player may really perform it as well, and a limit that a role
-- permission callback returns is never above the player's own. Roles are not simulated: the
-- player keeps their own role and its immunity. Root access is: a root player who does not
-- simulate a root player is not `Player:is_root` meanwhile, so the immunity of their role is
-- all they have.
--
-- Whenever a simulation begins, is replaced or ends, the `PlayerSimulationChanged` hook runs,
-- for whatever follows the permissions of a player.
--
-- Ending a simulation must always be possible, whatever has been simulated and whatever else
-- has stopped working, so there are two ways that do not depend on each other:
--
-- - `/simulate stop`, whose permission is never simulated (`Bolt.simulate_permission`);
-- - the `fl_simulate_stop` console command, which a player types into the console of the
--   game. The engine hands it to the server, where it is answered without the command
--   interpreter of Flux, the chat or the permissions.
--
-- Both clear the variable first, so an error in a handler of the hook does not keep the
-- simulation running.
-- @module [Bolt]

local IsValid = IsValid

local variable = 'bolt_simulation'

--- Returns a copy of a table of permissions, or nil for an empty or missing one.
-- @param permissions [Map/Nil]
-- @return [Map/Nil]
local function copy_permissions(permissions)
  if istable(permissions) and next(permissions) != nil then
    return table.Copy(permissions)
  end
end

--- Runs the `PlayerSimulationChanged` hook.
-- @param target [Player]
-- @param simulation [Map what the player simulates, nil for nothing]
-- @param old_simulation [Map what the player has simulated before, nil for nothing]
local function simulation_changed(target, simulation, old_simulation)
  --- Called on the server after a player has begun to simulate the permissions of a role or of
  -- another player, has replaced a simulation that was running or has ended it. Use
  -- `Player:can` to learn what the player may do now.
  -- @param target [Player The player whose simulation has changed]
  -- @param simulation [Map What the player simulates, see `Bolt:get_simulation`; nil when they
  --   simulate nothing]
  -- @param old_simulation [Map What the player has simulated before; nil when they have
  --   simulated nothing]
  hook.Run('PlayerSimulationChanged', target, simulation, old_simulation)
end

--- Makes a player simulate something, in place of a simulation that is running, and runs the
-- `PlayerSimulationChanged` hook.
-- @param actor [Player]
-- @param simulation [Map see `Bolt:get_simulation`]
function Bolt:start_simulation(actor, simulation)
  local old_simulation = self:get_simulation(actor)

  actor:set_private_nv(variable, simulation)

  simulation_changed(actor, simulation, old_simulation)
end

--- Clears the simulation of a player without running the hook.
-- @param actor [Player]
-- @return [Map what the player has simulated, nil for nothing]
function Bolt:clear_simulation(actor)
  local simulation = self:get_simulation(actor)

  if simulation != nil then
    actor:set_nv(variable, nil)
  end

  return simulation
end

--- Checks whether a role is out of the reach of a player who would simulate it: it ranks above
-- the role of the player, who is not root either. Simulating it would give the player
-- nothing, since a simulation never adds permissions, so the Simulate command refuses it. The
-- player is judged by their real standing, whatever they simulate at the moment, and the roles
-- are compared as by `Bolt:check_role_immunity`.
-- @param actor [Player]
-- @param role_id [String role ID]
-- @return [Boolean false for a role that does not exist]
function Bolt:is_role_out_of_reach(actor, role_id)
  return !actor:get_nv('bolt_root') and !self:check_role_immunity(actor, role_id, true)
end

--- Checks whether root access is out of the reach of a player who would simulate it: the
-- player is neither root nor an administrator, that is their own role does not allow
-- anything (`Role:allow_anything`). The player is judged by their real standing.
-- @param actor [Player]
-- @return [Boolean]
function Bolt:is_root_out_of_reach(actor)
  return !actor:get_nv('bolt_root') and !actor:is_root() and actor:get_role_table().can_anything != true
end

--- Checks whether another player is out of the reach of a player who would simulate them: the
-- other has a role that ranks above the role of the player (see
-- `Bolt:is_role_out_of_reach`), or is root while root access is out of the reach of the
-- player (see `Bolt:is_root_out_of_reach`).
-- @param actor [Player]
-- @param target [Player]
-- @return [Boolean]
function Bolt:is_player_out_of_reach(actor, target)
  if target:get_nv('bolt_root') == true and self:is_root_out_of_reach(actor) then
    return true
  end

  return self:is_role_out_of_reach(actor, target:get_role_table().id)
end

--- Makes a player simulate the permissions of a role: until the simulation ends, the player
-- is allowed what the role allows, as far as they are really allowed it themselves, and
-- nothing that the player or their character has been granted individually. Takes the place
-- of a simulation that is running.
-- @param actor [Player]
-- @param role_id [String ID of a registered role]
-- @return [Boolean false if there is no such role]
function Bolt:simulate_role(actor, role_id)
  local role = self:find_group(role_id)

  if !role then return false end

  self:start_simulation(actor, { role = role.id })

  return true
end

--- Makes a player simulate the permissions of another player as they are at this moment: the
-- role, the permissions set on the player and on their loaded character, the temporary ones
-- until they expire, and root access. Changes made to the other player afterward are not
-- followed. Until the simulation ends, the player is allowed what the other was allowed, as
-- far as they are really allowed it themselves. Takes the place of a simulation that is
-- running.
-- @param actor [Player]
-- @param target [Player the player whose permissions are simulated]
-- @return [Boolean false if the target is not a valid player or is the player themselves]
function Bolt:simulate_player(actor, target)
  if !IsValid(target) or !target:IsPlayer() or target == actor then return false end

  self:start_simulation(actor, {
    role = target:get_role_table().id,
    root = target:get_nv('bolt_root') == true,
    permissions = copy_permissions(target:get_permissions()),
    temp_permissions = copy_permissions(target:get_temp_permissions()),
    character_permissions = copy_permissions(target:get_character_permissions()),
    character_temp_permissions = copy_permissions(target:get_character_temp_permissions())
  })

  return true
end

--- Ends the simulation of a player, who has their own permissions again from then on. The
-- networked variable is cleared before the `PlayerSimulationChanged` hook runs, so no handler
-- can keep it from working.
-- @param actor [Player]
-- @return [Boolean whether the player was simulating anything]
function Bolt:stop_simulation(actor)
  local simulation = self:clear_simulation(actor)

  if simulation == nil then return false end

  simulation_changed(actor, nil, simulation)

  return true
end

--- Ends the simulation of the player who runs the command, see the top of this file. The
-- player is told so with a notification and, in case notifications do not arrive, with a
-- line that the engine prints to their console. The simulation is cleared first, then the
-- line is printed, then the notification is sent, and the `PlayerSimulationChanged` hook runs
-- last.
concommand.Add('fl_simulate_stop', function(actor)
  if !IsValid(actor) then return end

  local simulation = Bolt:clear_simulation(actor)
  local stopped = simulation != nil

  actor:PrintMessage(HUD_PRINTCONSOLE, stopped ? 'You have your own permissions back.\n'
    : 'You are not simulating any permissions.\n')

  pcall(actor.notify, actor, stopped ? 'notification.simulate.stopped' : 'error.simulate.not_active')

  if stopped then
    simulation_changed(actor, nil, simulation)
  end
end)
