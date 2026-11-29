--- The Simulate command lets a member of staff take on the permissions of a role or of
-- another player for a while, to see what its holder can and cannot do. All of its
-- subcommands need the `simulate` permission.
--
-- `/simulate role <role>` simulates a role, named by its ID or its name. `/simulate player
-- <target>` simulates one player: their role and what is set on them and on their loaded
-- character at that moment. `/simulate stop` ends the simulation. While it runs, the caller
-- is allowed what the simulated permissions allow and they are really allowed as well, so it
-- never gives anybody more than they have (see `Bolt:get_permission_layer`).
--
-- The `simulate` permission itself is never simulated, so `/simulate stop` works whatever is
-- being simulated, and so do the other subcommands, which replace the running simulation.
-- Should the command not be reachable at all, `fl_simulate_stop` in the console of the game
-- ends the simulation without it (see `lib/sv_simulation.lua`).
--
-- Whoever reaches for more than they have is told to dream on, whether they have the
-- `simulate` permission or not, and simulates nothing: a player who names a role that ranks
-- above their own, or a player with such a role, and a player who is neither root nor an
-- administrator and names the word `root` or a root player. Somebody without the permission
-- has to name the other player by their SteamID or their exact name, and is not told who is
-- root.

CMD.name = 'Simulate'
CMD.description = 'command.simulate.description'
CMD.category = 'permission.categories.player_management'
CMD.aliases = { 'viewas' }
CMD.no_console = true

--- Tells a player that what they wanted to simulate is beyond them.
-- @param actor [Player]
local function dream_on(actor)
  actor:notify('error.simulate.dreams')
end

--- Checks whether a player has named a role that is beyond them: one that ranks above their
-- own, or `root`, which is no role at all, while root access is out of their reach.
-- @param actor [Player]
-- @param role_name [String/Nil the word as it was typed]
-- @return [Boolean]
local function wants_role_beyond(actor, role_name)
  if !isstring(role_name) then return false end

  if role_name:lower() == 'root' then
    return Bolt:is_root_out_of_reach(actor)
  end

  local role_table = Bolt:find_role(role_name)

  return role_table != nil and Bolt:is_role_out_of_reach(actor, role_table.id)
end

local role = CMD:subcommand('role')
role.description = 'command.simulate.role.description'
role.syntax = 'command.simulate.role.syntax'
role.arguments = 1
role.arg_types = { 'role' }
role.aliases = { 'group' }

--- Makes the caller simulate the permissions of a role and tells them how to get their own
-- back, or tells them that there is no such role.
-- @param actor [Player the caller]
-- @param role_name [String role ID or role name]
function role:on_run(actor, role_name)
  if wants_role_beyond(actor, role_name) then
    dream_on(actor)

    return
  end

  local role_table = Bolt:find_role(role_name)

  if !role_table or !Bolt:simulate_role(actor, role_table.id) then
    actor:notify('error.group_not_valid', { group = tostring(role_name) })

    return
  end

  actor:notify('notification.simulate.role', { group = role_table.id })

  self:notify_staff('command.simulate.role.message', {
    player = get_player_name(actor),
    group = role_table.id
  })
end

--- Answers a player who may not simulate anything and names a role that is beyond them.
-- @param actor [Player]
-- @param args [List<String> the arguments as they were typed]
-- @return [Boolean true if the player has been answered]
function role:on_denied(actor, args)
  if wants_role_beyond(actor, args[1]) then
    dream_on(actor)

    return true
  end
end

local target_player = CMD:subcommand('player')
target_player.description = 'command.simulate.player.description'
target_player.syntax = 'command.simulate.player.syntax'
target_player.arguments = 1
target_player.arg_types = { 'player' }

--- Makes the caller simulate the permissions of one other player and tells them how to get
-- their own back, or tells them to name exactly one player who is not themselves.
-- @param actor [Player the caller]
-- @param targets [List<Player> the players that the argument names]
function target_player:on_run(actor, targets)
  local target = targets[1]

  if #targets != 1 then
    actor:notify('error.simulate.one_player')

    return
  end

  if Bolt:is_player_out_of_reach(actor, target) then
    dream_on(actor)

    return
  end

  if !Bolt:simulate_player(actor, target) then
    actor:notify('error.simulate.yourself')

    return
  end

  actor:notify('notification.simulate.player', { target = target:name() })

  self:notify_staff('command.simulate.player.message', {
    player = get_player_name(actor),
    target = target:name()
  })
end

--- Answers a player who may not simulate anything and names a player whose role is beyond
-- them. Target selectors are not resolved and root access, which only its owner knows of, is
-- not judged.
-- @param actor [Player]
-- @param args [List<String> the arguments as they were typed]
-- @return [Boolean true if the player has been answered]
function target_player:on_denied(actor, args)
  for _, target in ipairs(player.find_exact(args[1])) do
    if target != actor and Bolt:is_role_out_of_reach(actor, target:get_role_table().id) then
      dream_on(actor)

      return true
    end
  end
end

local stop = CMD:subcommand('stop')
stop.description = 'command.simulate.stop.description'
stop.aliases = { 'off', 'back', 'end' }

--- Ends the simulation of the caller, or tells them that they are not simulating anything.
-- @param actor [Player the caller]
function stop:on_run(actor)
  if !Bolt:stop_simulation(actor) then
    actor:notify('error.simulate.not_active')

    return
  end

  actor:notify('notification.simulate.stopped')

  self:notify_staff('command.simulate.stop.message', {
    player = get_player_name(actor)
  })
end
