--- Server side of the gamemode hooks: the `GM` handlers that set players up when they join
-- and spawn, decide their model, fall damage and respawn time, check the sandbox spawn
-- menu and physics gun against the Flux permissions, load the data once the map and the
-- database are ready, save it periodically, when the last player leaves and when the server
-- shuts down, pass chat commands to the command interpreter and write the files
-- that are sent to clients, and the `fl_save_pers` console command.
-- Most of Flux's server-side hooks are run from here, including `PostPlayerSpawn`,
-- `PlayerThink`, `PlayerOneSecond`, `GetPlayerFallDamage`, `PlayerCanTakeDamage` and the
-- `PlayerCanSpawn...` checks.

local IsValid = IsValid
local CurTime = CurTime
local config_get = Config.get
local player_iterator = player.Iterator

DEFINE_BASECLASS('gamemode_base')

--- Returns the crouched walk speed of a player as the engine takes it: a fraction of the
-- walk speed, which is treated as at least 1.
-- @param crouch_speed [Number crouched walk speed in units per second]
-- @param walk_speed [Number walk speed in units per second]
-- @return [Number]
local function crouch_fraction(crouch_speed, walk_speed)
  return crouch_speed / math.max(walk_speed, 1)
end

--- Does nothing, which disables the default handling of a player's death.
-- @param _victim [Player the player who died]
-- @param _attacker [Entity]
-- @param _damage_info [CTakeDamageInfo]
function GM:DoPlayerDeath(_victim, _attacker, _damage_info)
end

--- Mutes the default death sound.
-- @param _victim [Player]
-- @return [Boolean always true]
function GM:PlayerDeathSound(_victim)
  return true
end

--- Prevents players from killing themselves through the console.
-- @param _actor [Player]
-- @return [Boolean always false]
function GM:CanPlayerSuicide(_actor)
  return false
end

--- Registers the Flux tools with the tool gun, loads the data of the server if the database
-- has started up already (see `Flux.load_data`) and runs the PostInitPostEntity hook.
function GM:InitPostEntity()
  self:SynchronizeTools()

  Flux.entities_created = true
  Flux.load_data()

  --- Called at the end of the gamemode's `InitPostEntity` handler, on both realms. The Flux
  -- tools have been registered with the tool gun by then, and on the client the `PLAYER`
  -- global has been set. On the client it follows `LoadData`; on the server `LoadData` waits
  -- for the database as well, so the data may not have loaded yet (see `Flux.data_loaded`).
  -- Gamemode (`GM`) handlers are not called.
  Plugin.call('PostInitPostEntity')
end

--- Loads the data of the server once the database has started up, if the map's entities have
-- been created already (see `Flux.load_data`). Runs after the handlers of the plugins, so that
-- the load handlers can rely on what those have done.
function GM:DatabaseConnected()
  Flux.database_started = true
  Flux.load_data()
end

--- Reloads the map 10 seconds after the database has turned out to have restarted (see
-- `ActiveRecord::Adapters::Abstract#database_restarted`), so that the data in memory, which may not
-- match the database anymore, is read from it afresh; until then nothing is saved. Tells the
-- players first, and says in the console what happens. Does nothing while the server shuts down or
-- changes the map already.
-- @param _reason [String the error that the queries fail with until then]
function GM:DatabaseRestarted(_reason)
  if Flux.shutting_down then return end

  local delay = 10

  print('Flux - The database has restarted: reloading the map in '..delay..' seconds to read it again.')

  Flux.Player:broadcast('notification.database_restarted', { delay = delay })

  timer.Simple(delay, function()
    RunConsoleCommand('changelevel', game.GetMap())
  end)
end

--- Sets up a newly connected player: assigns the flux_player class, restores their saved
-- data and announces the spawn to all clients. Bots are marked as initialized right away
-- instead.
-- @param actor [Player]
function GM:PlayerInitialSpawn(actor)
  player_manager.SetPlayerClass(actor, 'flux_player')
  player_manager.RunClass(actor, 'Spawn')

  actor:restore_player()

  if actor:IsBot() then
    actor:set_initialized(true)
    return
  end

  Cable.send(nil, 'fl_player_initial_spawn', actor:EntIndex())
end

--- Resets the state of a spawning player (whether they may use the flashlight, which the
-- `CanUseFlashlight` field of the flux_player class decides, model, collisions, visibility
-- and the movement speeds from the config), runs the PostPlayerSpawn hook and creates their
-- hands model.
-- @param actor [Player]
function GM:PlayerSpawn(actor)
  player_manager.SetPlayerClass(actor, 'flux_player')
  actor:AllowFlashlight(baseclass.Get('flux_player').CanUseFlashlight)

  --- GMod's `PlayerSetModel` hook, run by Flux on the server every time a player spawns,
  -- before the rest of their state is reset. The gamemode's handler applies the model
  -- (see `GetPlayerModel` for changing it). A plugin or project handler that returns a
  -- value replaces the gamemode's handler and has to set the model itself.
  -- @param actor [Player The player who is spawning]
  hook.Run('PlayerSetModel', actor)

  actor:SetCollisionGroup(COLLISION_GROUP_PLAYER)
  actor:SetMaterial('')
  actor:SetMoveType(MOVETYPE_WALK)
  actor:Extinguish()
  actor:UnSpectate()
  actor:GodDisable()

  local walk_speed = config_get('flow_walk_speed')

  actor:SetCrouchedWalkSpeed(crouch_fraction(config_get('flow_crouch_speed'), walk_speed))
  actor:SetWalkSpeed(walk_speed)
  actor:SetJumpPower(config_get('flow_jump_power'))
  actor:SetRunSpeed(config_get('flow_run_speed'))

  actor:SetNoDraw(false)
  actor:UnLock()
  actor:SetNotSolid(false)
  actor:SetCanZoom(false)

  --- Called on the server every time a player spawns, after their flashlight permission,
  -- model, collisions, visibility and movement speeds have been reset and before their hands
  -- model is created. This is the place to set up whatever the player should spawn with,
  -- `AllowFlashlight(false)` for a player who may not use the flashlight included.
  -- The gamemode's handler gives the loadout, plus the tool gun and the physics gun to
  -- players with the permissions for them, then runs the hook on the player's own client,
  -- where it is called without arguments.
  -- @param actor [Player The player who has spawned; nil on the client]
  hook.Run('PostPlayerSpawn', actor)

  local old_hands = actor:GetHands()

  if IsValid(old_hands) then
    old_hands:Remove()
  end

  local hands_entity = ents.Create('gmod_hands')

  if IsValid(hands_entity) then
    actor:SetHands(hands_entity)
    hands_entity:SetOwner(actor)

    local info = player_manager.RunClass(actor, 'GetHandsModel')

    if info then
      hands_entity:SetModel(info.model)
      hands_entity:SetSkin(info.skin)
      hands_entity:SetBodyGroups(info.body)
    end

    local view_model = actor:GetViewModel(0)
    hands_entity:AttachToViewmodel(view_model)

    view_model:DeleteOnRemove(hands_entity)
    actor:DeleteOnRemove(hands_entity)

    hands_entity:Spawn()
  end
end

--- Gives the player their loadout, plus the tool gun and the physics gun if they have the
-- toolgun and physgun permissions, then runs PostPlayerSpawn on their client.
-- @param actor [Player]
function GM:PostPlayerSpawn(actor)
  player_manager.RunClass(actor, 'Loadout')

  if actor:can('toolgun') then
    actor:Give('gmod_tool')
  end

  if actor:can('physgun') then
    actor:Give('weapon_physgun')
  end

  hook.run_client(actor, 'PostPlayerSpawn')
end

--- Sets the model of a player. A string returned by the GetPlayerModel hook is used as
-- the model, and false defers to the base gamemode. Otherwise bots and initialized players
-- get the model from their 'model' networked variable (a citizen model if it is not set),
-- and anyone else is left to the base gamemode.
-- @param actor [Player]
function GM:PlayerSetModel(actor)
  --- Lets plugins choose the model a player gets when the gamemode sets it, which happens
  -- on the server every time the player spawns.
  -- @param actor [Player The player whose model is being set]
  -- @return [String/Boolean Path of the model to use, or false to let the base gamemode
  --   pick the model. When nothing is returned, bots and initialized players get the model
  --   from their `model` networked variable and everyone else is left to the base gamemode]
  local override = hook.Run('GetPlayerModel', actor)

  if isstring(override) then
    actor:SetModel(override)
  elseif override == false and self.BaseClass.PlayerSetModel then
    self.BaseClass:PlayerSetModel(actor)
  elseif actor:IsBot() then
    actor:SetModel(actor:get_nv('model', 'models/humans/group01/male_0'..math.random(1, 9)..'.mdl'))
  elseif actor:has_initialized() then
    actor:SetModel(actor:get_nv('model', 'models/humans/group01/male_02.mdl'))
  elseif self.BaseClass.PlayerSetModel then
    self.BaseClass:PlayerSetModel(actor)
  end
end

--- Runs PlayerInitialized on the client of the player, shortly after the server has
-- initialized them.
-- @param actor [Player]
function GM:PlayerInitialized(actor)
  timer.Simple(0.25, function()
    hook.run_client(actor, 'PlayerInitialized')
  end)
end

--- Stores the time at which the player may respawn, based on the flow_respawn_delay config.
-- @param victim [Player the player who died]
-- @param _inflictor [Entity]
-- @param _attacker [Entity]
function GM:PlayerDeath(victim, _inflictor, _attacker)
  victim:set_nv('respawn_time', CurTime() + config_get('flow_respawn_delay'))
end

--- Respawns a dead player once their respawn time has passed.
-- @param actor [Player]
-- @return [Boolean always false]
function GM:PlayerDeathThink(actor)
  local respawn_time = actor:get_nv('respawn_time', 0)

  if respawn_time <= CurTime() then
    actor:Spawn()
  end

  return false
end

--- Saves the data of the player unless their should_save_data field is false, tells all
-- clients about the disconnect and logs it, naming the player by their Steam name. When the
-- last player leaves, saves the data with Flux.save_data and waits until the database has
-- written it, since an empty server stops running its timers and the callbacks of its queries;
-- not while the server shuts down, which saves the data itself.
-- @param actor [Player]
function GM:PlayerDisconnected(actor)
  if actor.should_save_data != false then
    actor:save_player()
  end

  Cable.send(nil, 'fl_player_disconnected', actor:EntIndex())

  Log:notify('notification.player_disconnected', { player = actor:steam_name(), action = 'player_events' })

  if player.GetCount() <= 1 and !Flux.shutting_down then
    Flux.save_data('empty')
    ActiveRecord.drain()
  end
end

--- Clears the networked variables of the removed entity before passing the event on to the
-- base gamemode.
-- @param entity [Entity]
function GM:EntityRemoved(entity)
  entity:clear_net_vars()

  self.BaseClass:EntityRemoved(entity)
end

--- Returns the fall damage of a player: the result of the GetPlayerFallDamage hook if it
-- returns one, otherwise a value calculated from the fall speed.
-- @param actor [Player]
-- @param speed [Number fall speed]
-- @return [Number damage to deal]
function GM:GetFallDamage(actor, speed)
  --- Lets plugins set the damage a player takes from a fall in place of the gamemode's formula.
  -- Called on the server from the gamemode's `GetFallDamage` handler, before the formula.
  -- @param actor [Player The player who has hit the ground]
  -- @param speed [Number Speed at which the player hit the ground]
  -- @return [Number Damage to deal; when nothing or false is returned, the damage is
  --   calculated from the speed]
  local fall_damage = hook.Run('GetPlayerFallDamage', actor, speed)

  if fall_damage then return fall_damage end

  if speed < 660 then
    speed -= 250
  end

  return 100 * speed / 850 * 0.75
end

--- Asks the PlayerCanTakeDamage hook whether a player can be damaged. The damage is
-- only blocked when the hook returns false.
-- @param victim [Player]
-- @param attacker [Entity]
-- @return [Boolean false if the hook has returned false, true otherwise]
function GM:PlayerShouldTakeDamage(victim, attacker)
  --- Called on the server from the gamemode's `PlayerShouldTakeDamage` handler, when a
  -- player is about to take damage from an attacker.
  -- @param victim [Player The player about to take damage]
  -- @param attacker [Entity The entity dealing the damage]
  -- @return [Boolean Return false to prevent the damage. The player takes the damage when
  --   anything else or nothing is returned]
  return hook.Run('PlayerCanTakeDamage', victim, attacker) != false
end

--- Decides whether a player may spawn a prop.
-- Requires the spawn_props permission and that the PlayerCanSpawnProp hook does not
-- return false. Invalid players are always allowed.
-- @param actor [Player]
-- @param model [String model of the prop]
-- @return [Boolean whether spawning is allowed]
function GM:PlayerSpawnProp(actor, model)
  if !IsValid(actor) then return true end
  if !actor:can('spawn_props') then return false end

  --- Called on the server when a player tries to spawn a prop, after the gamemode has
  -- checked that they have the `spawn_props` permission.
  -- @param actor [Player The player spawning the prop]
  -- @param model [String Model of the prop]
  -- @return [Boolean Return false to prevent the prop from being spawned]
  return hook.Run('PlayerCanSpawnProp', actor, model) != false
end

--- Decides whether a player may spawn a prop, ragdoll or effect.
-- Requires the spawn_entities permission and that the PlayerCanSpawnObject hook does not
-- return false. Invalid players are always allowed.
-- @param actor [Player]
-- @param model [String model of the object]
-- @param skin [Number skin of the object]
-- @return [Boolean whether spawning is allowed]
function GM:PlayerSpawnObject(actor, model, skin)
  if !IsValid(actor) then return true end
  if !actor:can('spawn_entities') then return false end

  --- Called on the server when a player tries to spawn a prop, a ragdoll or an effect,
  -- after the gamemode has checked that they have the `spawn_entities` permission.
  -- @param actor [Player The player spawning the object]
  -- @param model [String Model of the object]
  -- @param skin [Number Skin of the object]
  -- @return [Boolean Return false to prevent the object from being spawned]
  return hook.Run('PlayerCanSpawnObject', actor, model, skin) != false
end

--- Decides whether a player may spawn an NPC.
-- Requires the spawn_npcs permission and that the PlayerCanSpawnNPC hook does not
-- return false. Invalid players are always allowed.
-- @param actor [Player]
-- @param npc [String type of the NPC]
-- @param weapon [String class of the weapon given to the NPC]
-- @return [Boolean whether spawning is allowed]
function GM:PlayerSpawnNPC(actor, npc, weapon)
  if !IsValid(actor) then return true end
  if !actor:can('spawn_npcs') then return false end

  --- Called on the server when a player tries to spawn an NPC, after the gamemode has
  -- checked that they have the `spawn_npcs` permission.
  -- @param actor [Player The player spawning the NPC]
  -- @param npc [String Type of the NPC]
  -- @param weapon [String Class of the weapon given to the NPC]
  -- @return [Boolean Return false to prevent the NPC from being spawned]
  return hook.Run('PlayerCanSpawnNPC', actor, npc, weapon) != false
end

--- Decides whether a player may spawn an effect.
-- Requires the spawn_entities permission and that the PlayerCanSpawnEffect hook does not
-- return false. Invalid players are always allowed.
-- @param actor [Player]
-- @param model [String model of the effect]
-- @return [Boolean whether spawning is allowed]
function GM:PlayerSpawnEffect(actor, model)
  if !IsValid(actor) then return true end
  if !actor:can('spawn_entities') then return false end

  --- Called on the server when a player tries to spawn an effect, after the gamemode has
  -- checked that they have the `spawn_entities` permission.
  -- @param actor [Player The player spawning the effect]
  -- @param model [String Model of the effect]
  -- @return [Boolean Return false to prevent the effect from being spawned]
  return hook.Run('PlayerCanSpawnEffect', actor, model) != false
end

--- Decides whether a player may spawn a vehicle.
-- Requires the spawn_vehicles permission and that the PlayerCanSpawnVehicle hook does not
-- return false. Invalid players are always allowed.
-- @param actor [Player]
-- @param model [String model of the vehicle]
-- @param name [String name of the vehicle in the vehicle list]
-- @param tab [Map vehicle table from the vehicle list]
-- @return [Boolean whether spawning is allowed]
function GM:PlayerSpawnVehicle(actor, model, name, tab)
  if !IsValid(actor) then return true end
  if !actor:can('spawn_vehicles') then return false end

  --- Called on the server when a player tries to spawn a vehicle, after the gamemode has
  -- checked that they have the `spawn_vehicles` permission.
  -- @param actor [Player The player spawning the vehicle]
  -- @param model [String Model of the vehicle]
  -- @param name [String Name of the vehicle in the vehicle list]
  -- @param tab [Map Vehicle table from the vehicle list]
  -- @return [Boolean Return false to prevent the vehicle from being spawned]
  return hook.Run('PlayerCanSpawnVehicle', actor, model, name, tab) != false
end

--- Decides whether a player may spawn a weapon.
-- Requires the spawn_sweps permission and that the PlayerCanSpawnSWEP hook does not
-- return false. Invalid players are always allowed.
-- @param actor [Player]
-- @param weapon [String class of the weapon]
-- @param swep [Map information about the weapon from the weapon list]
-- @return [Boolean whether spawning is allowed]
function GM:PlayerSpawnSWEP(actor, weapon, swep)
  if !IsValid(actor) then return true end
  if !actor:can('spawn_sweps') then return false end

  --- Called on the server when a player tries to spawn a weapon, after the gamemode has
  -- checked that they have the `spawn_sweps` permission.
  -- @param actor [Player The player spawning the weapon]
  -- @param weapon [String Class of the weapon]
  -- @param swep [Map Information about the weapon from the weapon list]
  -- @return [Boolean Return false to prevent the weapon from being spawned]
  return hook.Run('PlayerCanSpawnSWEP', actor, weapon, swep) != false
end

--- Decides whether a player may spawn a scripted entity.
-- Requires the spawn_entities permission and that the PlayerCanSpawnSENT hook does not
-- return false. Invalid players are always allowed.
-- @param actor [Player]
-- @param class [String class of the entity]
-- @return [Boolean whether spawning is allowed]
function GM:PlayerSpawnSENT(actor, class)
  if !IsValid(actor) then return true end
  if !actor:can('spawn_entities') then return false end

  --- Called on the server when a player tries to spawn a scripted entity, after the
  -- gamemode has checked that they have the `spawn_entities` permission.
  -- @param actor [Player The player spawning the entity]
  -- @param class [String Class of the entity]
  -- @return [Boolean Return false to prevent the entity from being spawned]
  return hook.Run('PlayerCanSpawnSENT', actor, class) != false
end

--- Decides whether a player may spawn a ragdoll.
-- Requires the spawn_ragdolls permission and that the PlayerCanSpawnRagdoll hook does not
-- return false. Invalid players are always allowed.
-- @param actor [Player]
-- @param model [String model of the ragdoll]
-- @return [Boolean whether spawning is allowed]
function GM:PlayerSpawnRagdoll(actor, model)
  if !IsValid(actor) then return true end
  if !actor:can('spawn_ragdolls') then return false end

  --- Called on the server when a player tries to spawn a ragdoll, after the gamemode has
  -- checked that they have the `spawn_ragdolls` permission.
  -- @param actor [Player The player spawning the ragdoll]
  -- @param model [String Model of the ragdoll]
  -- @return [Boolean Return false to prevent the ragdoll from being spawned]
  return hook.Run('PlayerCanSpawnRagdoll', actor, model) != false
end

--- Decides whether a player may give themselves a weapon.
-- Requires the spawn_sweps permission and that the PlayerCanGiveSWEP hook does not
-- return false. Invalid players are always allowed.
-- @param actor [Player]
-- @param weapon [String class of the weapon]
-- @param swep [Map information about the weapon from the weapon list]
-- @return [Boolean whether giving the weapon is allowed]
function GM:PlayerGiveSWEP(actor, weapon, swep)
  if !IsValid(actor) then return true end
  if !actor:can('spawn_sweps') then return false end

  --- Called on the server when a player tries to give themselves a weapon from the spawn
  -- menu, after the gamemode has checked that they have the `spawn_sweps` permission.
  -- @param actor [Player The player taking the weapon]
  -- @param weapon [String Class of the weapon]
  -- @param swep [Map Information about the weapon from the weapon list]
  -- @return [Boolean Return false to prevent the weapon from being given]
  return hook.Run('PlayerCanGiveSWEP', actor, weapon, swep) != false
end

--- Lets the base gamemode freeze the entity if the player has the physgun_freeze permission
-- or a PlayerCanPhysgunFreeze handler allows it. Plugins that want to refuse a freeze return
-- false from OnPhysgunFreeze before this handler runs.
-- @param weapon [Weapon the physics gun]
-- @param phys_obj [PhysObj the physics object being frozen]
-- @param entity [Entity the entity the physics object belongs to]
-- @param actor [Player the player trying to freeze it]
-- @return [Boolean false if the entity has been frozen, nil otherwise]
function GM:OnPhysgunFreeze(weapon, phys_obj, entity, actor)
  --- Asks whether a player who lacks the physgun_freeze permission may freeze an entity
  -- with the physics gun all the same, for instance because they own it. Called on the
  -- server after every OnPhysgunFreeze handler has had the chance to refuse.
  -- @param actor [Player The player holding the physics gun]
  -- @param entity [Entity The entity being frozen]
  -- @return [Boolean Return true to allow the freeze]
  if actor:can('physgun_freeze') or hook.Run('PlayerCanPhysgunFreeze', actor, entity) == true then
    BaseClass.OnPhysgunFreeze(self, weapon, phys_obj, entity, actor)

    return false
  end
end

--- Runs the PlayerTakeDamage hook when the damaged entity is a player.
-- @param ent [Entity the entity taking damage]
-- @param damage_info [CTakeDamageInfo]
function GM:EntityTakeDamage(ent, damage_info)
  if IsValid(ent) and ent:IsPlayer() then
    --- Called on the server whenever a player takes damage, from the gamemode's
    -- `EntityTakeDamage` handler. The return value is ignored, so the damage cannot be
    -- blocked from here. The gamemode's handler tells the victim's client to show the
    -- damage flash.
    -- @param victim [Player The player taking the damage]
    -- @param damage_info [CTakeDamageInfo The damage being dealt]
    hook.Run('PlayerTakeDamage', ent, damage_info)
  end
end

--- Notifies the client of the damaged player, which shows the damage flash on their HUD.
-- @param victim [Player]
-- @param _damage_info [CTakeDamageInfo]
function GM:PlayerTakeDamage(victim, _damage_info)
  Cable.send(victim, 'fl_player_take_damage')
end

--- Saves the data with Flux.save_data every flow_data_save_interval seconds, for the first time
-- about ten seconds after the server has started. Also checks every
-- flow_empty_restart_interval seconds whether the server is empty and reloads the map if it is,
-- unless that config is 0 or ShouldServerAutoRestart returns false.
function GM:OneSecond()
  local cur_time = CurTime()
  local sys_time = SysTime()

  if !Flux.next_save_data then
    Flux.next_save_data = cur_time + 10
  elseif Flux.next_save_data <= cur_time then
    Flux.save_data('periodic')

    Flux.next_save_data = cur_time + config_get('flow_data_save_interval', 360)
  end

  local restart_interval = config_get('flow_empty_restart_interval', 1800)

  if restart_interval <= 0 then
    Flux.next_player_count_check = nil
  elseif !Flux.next_player_count_check then
    Flux.next_player_count_check = sys_time + restart_interval
  elseif Flux.next_player_count_check <= sys_time then
    Flux.next_player_count_check = sys_time + restart_interval

    if player.GetCount() == 0 then
      --- Asks whether the empty server may reload the current map. Called on the server every
      -- flow_empty_restart_interval seconds (half an hour by default, never when the config is
      -- 0), if no players are connected at that moment.
      -- @return [Boolean Return false to prevent the map from being reloaded]
      if hook.Run('ShouldServerAutoRestart') != false then
        Flux.dev_print('Server is empty, restarting...')
        RunConsoleCommand('changelevel', game.GetMap())
      end
    end
  end
end

--- Writes the files that get sent to clients (shared data, settings, language phrases and
-- whatever the WriteClientFiles handlers add) into lua/_flux/client.
function GM:FluxPackageLoaded()
  Flux.write_client_files()
end

--- Writes the files that get sent to clients again after a Lua refresh.
hook.Add('OnReloaded', 'WriteClientFiles', Flux.write_client_files)

--- Saves everything when the server shuts down or changes the map: waits for the queries
-- that are still running, then runs Flux.save_data and saves the data of every player with
-- the database adapter in sync mode, so that the queries are done before the map unloads.
-- Flux.shutting_down is true from the start, so that the save handlers and the code which
-- runs while the map unloads (an entity's OnRemove, for example) can tell.
function GM:ShutDown()
  Flux.shutting_down = true

  if ActiveRecord.adapter then
    ActiveRecord.drain()
    ActiveRecord.adapter:sync(true)
  end

  Flux.save_data('shutdown')

  for _, client in player_iterator() do
    client:save_player()
  end
end

--- Runs the PlayerPositionChanged hook if the player has moved since the previous check.
-- @param actor [Player]
-- @param cur_time [Number current CurTime()]
function GM:PlayerOneSecond(actor, cur_time)
  local pos = actor:GetPos()
  local last_pos = actor.last_pos

  if last_pos != pos then
    --- Called on the server when a player is not where they were a second ago. The gamemode
    -- checks this once a second for every player, from its `PlayerOneSecond` handler.
    -- @param actor [Player The player who has moved]
    -- @param old_pos [Vector Position at the previous check; nil at the player's first check]
    -- @param new_pos [Vector Current position]
    -- @param cur_time [Number CurTime() of the check]
    hook.Run('PlayerPositionChanged', actor, last_pos, pos, cur_time)
  end

  actor.last_pos = pos
end

--- Runs the current action of the player, unless it is 'idle' or 'spawning'.
-- @param actor [Player]
-- @param _cur_time [Number current CurTime()]
function GM:PlayerThink(actor, _cur_time)
  local act = actor:get_action()

  if act != 'idle' and act != 'spawning' then
    actor:do_action()
  end
end

--- Passes chat messages that start with a command prefix to the command interpreter, unless
-- the player runs commands too fast (see `Flux.Command:is_throttled`), and hides them from
-- the chat.
-- @param actor [Player]
-- @param text [String the chat message]
-- @param _team_chat [Boolean whether the message was sent to the team chat]
-- @return [String an empty string if the message was a command, nil otherwise]
function GM:PlayerSay(actor, text, _team_chat)
  local is_command, length = Flux.Command:is_command(tostring(text))

  if is_command then
    if !Flux.Command:is_throttled(actor) then
      Flux.Command:interpret(actor, text:utf8sub(1 + length, utf8.len(text)))
    end

    return ''
  end
end

--- Does nothing, which disables the default help menu.
-- @param _actor [Player]
function GM:ShowHelp(_actor)
end

--- Prevents players from picking entities up with the use key.
-- @param _actor [Player]
-- @param _entity [Entity]
-- @return [Boolean always false]
function GM:AllowPlayerPickup(_actor, _entity)
  return false
end

--- Lets the PlayerCanSwitchFlashlight hook decide whether a player may toggle their flashlight,
-- and leaves the decision to the base gamemode when no handler returns anything. Plugin and
-- project handlers of PlayerSwitchFlashlight run before this one and replace it when they
-- return a value.
-- @param actor [Player]
-- @param on [Boolean whether the flashlight is being turned on]
-- @return [Boolean whether the flashlight may be toggled]
function GM:PlayerSwitchFlashlight(actor, on)
  --- Asks whether a player may toggle their flashlight. Called on the server before the
  -- engine toggles it. The Shared Flashlight plugin handles it by toggling a light that other players can
  -- see and returning false.
  -- @param actor [Player The player who toggles the flashlight]
  -- @param on [Boolean Whether the flashlight is being turned on]
  -- @return [Boolean Return false to keep the engine flashlight from toggling, true to allow
  --   it; the base gamemode decides when nothing is returned]
  local result = hook.Run('PlayerCanSwitchFlashlight', actor, on)

  if result != nil then
    return result
  end

  return BaseClass.PlayerSwitchFlashlight(self, actor, on)
end

--- Applies changes of the flow_walk_speed, flow_run_speed, flow_crouch_speed and flow_jump_power
-- configs to every player. The crouched walk speed, which the engine takes as a fraction of
-- the walk speed, is recomputed when either of them changes.
-- @param key [String key of the config that has changed]
-- @param _old_value [Any]
-- @param new_value [Any]
function GM:ConfigChanged(key, _old_value, new_value)
  if key == 'flow_walk_speed' then
    local crouched_speed = crouch_fraction(config_get('flow_crouch_speed'), new_value)

    for _, client in player_iterator() do
      client:SetWalkSpeed(new_value)
      client:SetCrouchedWalkSpeed(crouched_speed)
    end
  elseif key == 'flow_run_speed' then
    for _, client in player_iterator() do
      client:SetRunSpeed(new_value)
    end
  elseif key == 'flow_crouch_speed' then
    local crouched_speed = crouch_fraction(new_value, config_get('flow_walk_speed'))

    for _, client in player_iterator() do
      client:SetCrouchedWalkSpeed(crouched_speed)
    end
  elseif key == 'flow_jump_power' then
    for _, client in player_iterator() do
      client:SetJumpPower(new_value)
    end
  end
end

--- Tells the client of the player to open the interaction menu for the player or entity
-- they pressed the use key on, at most once a second.
-- @param activator [Player]
-- @param target [Entity the entity being used]
function GM:PlayerUse(activator, target)
  if IsValid(target) then
    local cur_time = CurTime()

    if !activator.next_use or activator.next_use < cur_time then
      if target:IsPlayer() then
        Cable.send(activator, 'fl_player_interact', target)
      else
        Cable.send(activator, 'fl_entity_interact', target)
      end

      activator.next_use = cur_time + 1
    end
  end
end

do
  local think_delay = 0.125
  local next_think = 0
  local next_second = 0

  --- Runs the PlayerThink hook for every player eight times a second and the PlayerOneSecond
  -- hook once a second.
  function GM:Tick()
    local cur_time = CurTime()

    if cur_time >= next_think then
      local one_second_tick = (cur_time >= next_second)

      for _, client in player_iterator() do
        --- Called on the server eight times a second for every player, including players who
        -- are dead or not initialized yet. Prefer `PlayerOneSecond` when once a second is
        -- often enough. The gamemode's handler runs the player's current action.
        -- @param actor [Player The player to process]
        -- @param cur_time [Number CurTime() of the call]
        hook.Call('PlayerThink', self, client, cur_time)

        if one_second_tick then
          --- Called on the server once a second for every player, right after that player's
          -- `PlayerThink`. The gamemode's handler uses it to detect movement (see
          -- `PlayerPositionChanged`).
          -- @param actor [Player The player to process]
          -- @param cur_time [Number CurTime() of the call]
          hook.Call('PlayerOneSecond', self, client, cur_time)
        end
      end

      next_think = cur_time + think_delay

      if one_second_tick then
        next_second = cur_time + 1
      end
    end
  end
end

concommand.Add('fl_save_pers', function(actor)
  if !Flux.data_loaded or (IsValid(actor) and !actor:is_root()) then return end

  if Flux.development then
    --- Sandbox's `PersistenceSave` hook, which saves the persistent entities. Flux runs it
    -- on demand from the `fl_save_pers` console command, in development only, when the
    -- server console or a root player runs it once the data of the server has loaded.
    hook.Run('PersistenceSave')
  end
end)
