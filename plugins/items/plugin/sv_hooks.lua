--- Server hooks of the Items plugin: loads the items of the map, has the changes of the
-- items written to the database, checks whether a player may perform a menu action on an
-- item, does what the take, use and drop actions of items are supposed to do, and calls the
-- `on_drop`, `on_destroy`, `on_loadout`, `on_save`, `on_created` and `on_transfer`
-- callbacks of items, keeping equipped items that cannot be unequipped from being dropped or
-- destroyed. It also creates the default inventories of players, loads and unloads
-- the items of characters, enforces the rules of moving items between inventories, takes the
-- equipped items that leave the storage of their player off the hotbar, closes the
-- inventories that players are no longer entitled to. It reloads the weapon items in the
-- hands of players on the reload key, keeps the rounds of the weapon entities of weapon items
-- in step with their items, keeps ammo of their types out of the reserves and off the ground
-- and keeps the rounds that items hold out of the reserve ammo saved with characters. Config
-- keys turn on destroying items on request of their owners, keeping players away from items
-- another of their characters has dropped, and dropping the weapons of players who die.

local pairs = pairs
local IsValid = IsValid

local drop_near_distance_sqr = 80 * 80
local min_aim_dot = math.pi * 0.125
local action_delay = 0.1

Cable.check_networked_string('fl_inventories_clear')
Cable.check_networked_string('fl_weapon_reload_sound')

--- Returns the player who has an equipped item, as `ItemEquipable:can_transfer` finds them: the
-- player whose storage holds an item of the hotbar, the player who carries any other item.
-- @param item_obj [Item]
-- @return [Player, nil if no player has the item]
local function get_holder(item_obj)
  if item_obj.is_hotbar_item and item_obj:is_hotbar_item() then
    return Hotbar.get_storage_owner(item_obj)
  end

  return item_obj:get_player()
end

--- Checks whether an item is equipped and its can_unequip callback does not let go of it. The
-- callback is asked with the player who has the item (see `get_holder`), whoever wants to drop
-- or destroy it.
-- @param item_obj [Item]
-- @return [Boolean]
local function is_locked_equipped(item_obj)
  return item_obj.is_equipped != nil and item_obj:is_equipped() and item_obj.can_unequip != nil
    and item_obj:can_unequip(get_holder(item_obj)) == false
end

--- Loads the items of the current map once both the map entities and the database are
-- there, which can happen in either order. Both come before the data of the server loads, and
-- the load waits for the database, so a failed load keeps the data of the server from loading
-- (see `Flux.abort_data_load`).
function Items:load_map_items()
  if self.map_items_loaded or !self.entities_ready or !Item.is_storage_ready() then return end

  self.map_items_loaded = true

  Item.load_map(nil, function(error_text)
    Flux.abort_data_load('the items of the map could not be loaded: '..tostring(error_text))
  end)
end

--- Checks whether a player has acted on items less than a tenth of a second ago, and starts
-- their wait for the next action when they have not. The move and drop requests of the
-- inventory panels, the menu actions of items and the requests to use an item on another one
-- share the wait.
-- @param actor [Player]
-- @return [Boolean true if the player has to wait]
function Items:is_throttled(actor)
  local cur_time = CurTime()

  if (actor.fl_next_item_action or 0) > cur_time then return true end

  actor.fl_next_item_action = cur_time + action_delay

  return false
end

--- Reserves the first block of item instance ids and loads the items of the map, if the
-- map entities are there already.
function Items:ActiveRecordReady()
  Item.reserve_ids()

  self:load_map_items()
end

--- Loads the items of the map once the map entities have been created, if the database is
-- ready already.
function Items:InitPostEntity()
  self.entities_ready = true

  self:load_map_items()
end

--- Runs the 'PlayerThrewGrenade' hook on the next tick after a frag grenade is created.
-- @param entity [Entity]
function Items:OnEntityCreated(entity)
  if IsValid(entity) and entity:GetClass() == 'npc_grenade_frag' then
    timer.Simple(0, function()
      if IsValid(entity) then
        local owner = entity:GetOwner()

        --- Called on the server when a frag grenade has been thrown.
        -- It runs on the next tick after an `npc_grenade_frag` entity is created. The
        -- Items plugin uses it to take the equipped throwable item away from the
        -- thrower.
        -- @param owner [Entity The owner of the grenade, normally the player who threw it;
        --   it is not checked for validity and is not necessarily a player]
        -- @param entity [Entity The grenade]
        hook.Run('PlayerThrewGrenade', owner, entity)
      end
    end)
  end
end

--- Marks the items lying in the world that have moved, so that they are written with the
-- next save.
function Items:SaveData()
  Item.mark_world_dirty()
end

--- Writes the changes of the items to the database once everything else has been saved.
-- While the server shuts down or changes the map, it waits until the database has run
-- the queries, and reports the items that could not be written.
function Items:PostSaveData()
  if !Flux.shutting_down then
    Item.save()

    return
  end

  local failures = Item.save(nil, true)

  if #failures > 0 then
    local ids = {}

    for index, item_obj in ipairs(failures) do
      ids[index] = item_obj.instance_id
    end

    ErrorNoHalt('These items could not be saved before the shutdown: '..table.concat(ids, ', ')..'\n')
  end
end

--- Sends the item entity the player has used to them, along with its item, and tells their
-- client to open the menu of the item.
-- @param activator [Player]
-- @param entity [Entity the fl_item entity]
-- @param _item_obj [Item]
function Items:PlayerUseItemEntity(activator, entity, _item_obj)
  Item.send_entity(activator, entity)

  Cable.send(activator, 'fl_player_use_item_entity', entity)
end

--- Prevents menu actions of players who are dead or lie on the ground as a ragdoll, on
-- items that the player does not have, and on items in the world that are too far away from
-- the player, obstructed, not being looked at or already on their way out of the world.
-- With the 'items_drop_ownership' config on, it also keeps players away from the items in
-- the world that another of their own characters has dropped.
-- @param actor [Player]
-- @param item_obj [Item]
-- @param _action [String name of the menu action]
-- @param ... [Vararg extra arguments of the action]
-- @return [Boolean false to prevent the action, nil otherwise]
function Items:PlayerCanUseItem(actor, item_obj, _action, ...)
  if !actor:can_handle_items() then
    return false
  end

  local item_entity = item_obj.entity

  if IsValid(item_entity) then
    if item_entity:IsMarkedForDeletion() then
      return false
    end

    if !actor:is_in_reach(item_entity, 100) then
      return false
    end

    local player_pos = actor:EyePos()
    local entity_pos = item_entity:GetPos()

    if util.vector_obstructed(player_pos, entity_pos, { item_entity, actor }) then
      return false
    end

    local entity_vector = entity_pos - actor:GetShootPos()

    if (actor:GetAimVector():Dot(entity_vector) / entity_vector:Length()) < min_aim_dot then
      return false
    end

    if Config.get('items_drop_ownership') and item_entity:is_dropped_by_other_character(actor) then
      actor:notify('error.item.other_character')

      return false
    end
  else
    if !actor:has_item_by_id(item_obj.instance_id) then
      return false
    end
  end
end

--- Sends an item that is lying in the world again to the clients that know it, or
-- synchronizes the inventory of an item that is in one, after a menu action has been
-- performed on it.
-- @param _actor [Player]
-- @param item_obj [Item]
-- @param _act [String name of the menu action]
-- @param ... [Vararg extra arguments of the action]
function Items:PlayerUsedItem(_actor, item_obj, _act, ...)
  if IsValid(item_obj.entity) then
    Item.network_item(nil, item_obj.instance_id)
    Item.network_entity_data(nil, item_obj.entity)
  end

  local inventory = item_obj.inventory_id and Inventories.find(item_obj.inventory_id)

  if inventory then
    inventory:sync()
  end
end

--- Keeps players from dropping equipped items that cannot be unequipped, on the hotbar or in an
-- equipment inventory, asking the can_unequip callback with the player who has the item rather
-- than the one who drops it, and lets the on_drop callback of the item decide whether the
-- player is able to drop any other item.
-- @param actor [Player]
-- @param item_obj [Item]
-- @return [Boolean false to prevent the drop, String error phrase; nothing to allow it]
function Items:PlayerCanDropItem(actor, item_obj)
  if !istable(item_obj) then return end

  if is_locked_equipped(item_obj) then
    return false, 'error.item.drop_equipped'
  end

  if item_obj.on_drop and item_obj:on_drop(actor) == false then
    return false
  end
end

--- Destroys an item that is in an inventory on request of the player: asks the
-- 'PlayerCanDestroyItem' hook and the on_destroy callback of the item, takes the item
-- out of its inventory, removes the instance and runs the 'PlayerDestroyedItem' hook.
-- @param actor [Player]
-- @param item_obj [Item]
-- @return [Boolean false if the item has not been destroyed, nil otherwise]
function Items:PlayerDestroyItem(actor, item_obj)
  if IsValid(item_obj.entity) or !item_obj:is_destroyable() then
    return false
  end

  local inventory = Inventories.find(item_obj.inventory_id)

  if !inventory then
    return false
  end

  if inventory:is_disabled() then
    actor:notify('error.inventory.disabled')

    return false
  end

  --- Called on the server before a player destroys an item from an inventory through
  -- the menu of the item. The Items plugin uses it to refuse equipped items that their
  -- `can_unequip` callback does not let go of, and container items that are not empty.
  -- The `on_destroy` callback of the item is asked afterward, if no handler has refused.
  -- @param actor [Player The player destroying the item]
  -- @param item_obj [Item The item that is about to be destroyed]
  -- @return [Boolean Return false to prevent the destruction, String Error phrase to
  --   notify the player with]
  local can_destroy, error_text = hook.Run('PlayerCanDestroyItem', actor, item_obj)

  if can_destroy != false and item_obj.on_destroy then
    can_destroy, error_text = item_obj:on_destroy(actor)
  end

  if can_destroy == false then
    if isstring(error_text) then
      actor:notify(error_text)
    end

    return false
  end

  if !inventory:destroy_item(item_obj) then
    return false
  end

  --- Called on the server after a player has destroyed an item through its menu. The
  -- item has been taken out of its inventory and its instance has been removed by now,
  -- so `item_obj` is only good for looking at what the item was.
  -- @param actor [Player The player who destroyed the item]
  -- @param item_obj [Item The destroyed item]
  hook.Run('PlayerDestroyedItem', actor, item_obj)
end

--- Keeps players from destroying equipped items that cannot be unequipped, and items that
-- still have something inside, such as a container item that holds items or a loaded weapon
-- (see `ItemBase:has_contents`).
-- @param _actor [Player]
-- @param item_obj [Item]
-- @return [Boolean false to prevent the destruction, String error phrase; nothing to allow it]
function Items:PlayerCanDestroyItem(_actor, item_obj)
  if is_locked_equipped(item_obj) then
    return false, 'error.item.destroy_equipped'
  end

  if item_obj:has_contents() then
    return false, 'error.item.destroy_not_empty'
  end
end

--- Keeps items that still have something inside (see `ItemBase:has_contents`) from being
-- damaged while they lie in the world, so that their contents are not lost along with them.
-- @param _entity [Entity the fl_item entity]
-- @param item_obj [Item]
-- @param _damage_info [CTakeDamageInfo]
-- @return [Boolean false to ignore the damage, nil otherwise]
function Items:CanItemEntityTakeDamage(_entity, item_obj, _damage_info)
  if item_obj:has_contents() then
    return false
  end
end

--- Drops the equipped weapon items of a player into the world at the position of the
-- player. Each item goes through the 'PlayerCanDropWeaponOnDeath' and 'PlayerCanDropItem'
-- hooks first, so that an item that cannot be unequipped stays with the character, and
-- nobody is notified of a refusal; the 'PlayerDroppedWeaponOnDeath' hook is run for every
-- item that drops.
-- @param victim [Player]
-- @return [List<Entity> the item entities that have been spawned]
function Items:drop_weapons(victim)
  local dropped = {}
  local position = victim:GetPos()
  local changed = {}

  for _, entry in pairs(victim:get_items()) do
    local inventory = Inventories.find(entry.inventory_id)

    if entry.weapon_class and entry.is_equipped and entry:is_equipped() and inventory and inventory.owner == victim then
      --- Called on the server before an equipped weapon item of a dying player is dropped
      -- into the world, which happens when the `items_drop_weapons_on_death` config is on. The
      -- `PlayerCanDropItem` hook, and with it the `on_drop` callback of the item, is asked
      -- afterward.
      -- @param victim [Player The player who is dying]
      -- @param item_obj [Item The equipped weapon item]
      -- @return [Boolean Return false to leave the item in the inventory of the player]
      local can_drop = hook.Run('PlayerCanDropWeaponOnDeath', victim, entry) != false

      --- Called on the server before an item is dropped from an inventory into the world.
      -- The Items plugin runs it here for every equipped weapon item of a dying player
      -- that `PlayerCanDropWeaponOnDeath` has let go of, and when a player drops items from
      -- an inventory; the Vendors plugin asks it before a player sells an item. The Items
      -- plugin handles it by refusing an equipped item whose `can_unequip` callback does not
      -- let go of it, then by asking the `on_drop` callback of the item.
      -- @param actor [Player The player dropping the item]
      -- @param item_obj [Item The item that is about to be dropped]
      -- @return [Boolean Return false to prevent the drop, String Error phrase to notify the
      --   player with when they have asked for the drop; nobody is notified on death]
      if can_drop and hook.Run('PlayerCanDropItem', victim, entry) != false then
        if inventory:release_item(entry) then
          local offset = Vector(0, 0, 16 + #dropped * 8)
          local entity = Item.spawn(position + offset, Angle(0, math.random(0, 359), 0), entry, victim)

          dropped[#dropped + 1] = entity

          --- Called on the server after an equipped weapon item of a dying player has
          -- been taken out of their inventory and dropped into the world.
          -- @param victim [Player The player who is dying]
          -- @param item_obj [Item The weapon item]
          -- @param entity [Entity The `fl_item` entity the item lies in the world as]
          hook.Run('PlayerDroppedWeaponOnDeath', victim, entry, entity)
        end

        changed[inventory] = true
      end
    end
  end

  for inventory in pairs(changed) do
    inventory:sync()
  end

  return dropped
end

--- Writes the reserve rounds of the active weapon item of a player who is dying back into
-- the item (see `ItemWeapon:release_reserve`), and drops their equipped weapon items if the
-- 'items_drop_weapons_on_death' config is on. It is done here rather than in PlayerDeath so that
-- the weapons and the reserves are still there for the items to store their rounds, and so that
-- the items are gone from the inventory before the character is saved.
-- @param victim [Player]
-- @param _attacker [Entity]
-- @param _damage_info [CTakeDamageInfo]
function Items:DoPlayerDeath(victim, _attacker, _damage_info)
  self:release_reserve(victim)

  if Config.get('items_drop_weapons_on_death') then
    self:drop_weapons(victim)
  end
end

--- Calls the on_loadout callback of every item that a player has.
-- @param actor [Player]
function Items:give_loadout(actor)
  for _, item_obj in pairs(actor:get_items()) do
    if item_obj.on_loadout then
      item_obj:on_loadout(actor)
    end
  end
end

--- Calls the on_loadout callback of every item that the player has, once per spawn: on
-- the next tick after they spawn with their character loaded, or once the items of the
-- character have been loaded if that takes longer.
-- @param actor [Player]
function Items:PostPlayerSpawn(actor)
  if !actor:is_character_loaded() then return end

  actor.loadout_pending = true

  timer.Simple(0, function()
    if IsValid(actor) and actor.loadout_pending and !actor.loading_items then
      actor.loadout_pending = nil

      self:give_loadout(actor)
    end
  end)
end

--- Calls the on_loadout callback of the items of a character that have just been loaded,
-- if the player has spawned and has not had them yet.
-- @param owner [Player]
-- @param _character [Character]
-- @param _items [List<Item>]
function Items:CharacterItemsLoaded(owner, _character, _items)
  if owner.loadout_pending and owner:Alive() then
    owner.loadout_pending = nil

    self:give_loadout(owner)
  end
end

--- Calls the on_save callback of every item that the player has before their character is
-- saved, and writes the changes of the items, and of the items attached to them, along with
-- the character.
-- @param owner [Player]
-- @param _index [Character the character that is being saved]
function Items:PreSaveCharacter(owner, _index)
  local items = owner:get_items()

  for _, item_obj in ipairs(items) do
    if item_obj.on_save then
      item_obj:on_save(owner)
    end

    Item.mark_dirty(item_obj)

    local attached = item_obj.attached_item

    if attached then
      items[#items + 1] = attached
    end
  end

  Item.save(items, Flux.shutting_down == true)
end

--- Calls the on_created callback of an item instance that has just been created, then
-- marks the instance as not rotated.
-- @param item_obj [Item]
function Items:ItemCreated(item_obj)
  if item_obj.on_created then
    item_obj:on_created()
  end

  item_obj.rotated = false
end

--- Marks a character that has just been created as one that still has to get its
-- starting items, which happens the first time it is loaded.
-- @param _owner [Player]
-- @param char [Character]
-- @param _char_data [Map data the character was created from]
function Items:PostCreateCharacter(_owner, char, _char_data)
  Characters.set_custom_data(char, 'default_items_pending', true)
end

--- Unloads the items of the disconnected player's character and deletes their inventories
-- from the server cache. The items are unloaded on the next tick, once the character has
-- been saved.
-- @param actor [Player]
function Items:PlayerDisconnected(actor)
  actor:unload_items(true)
  actor:delete_inventories()
end

--- Unloads the items of the player's previous character, if they had one, and recreates
-- their inventories for the new character, which loads its items.
-- @param owner [Player]
-- @param _character [Character]
function Items:ActiveCharacterSet(owner, _character)
  owner:unload_items()
  owner:delete_inventories()
  owner:create_inventories()
end

--- Unloads the items of the character that the player drops, takes its inventories away
-- from the player, leaving them without inventories as they were before they loaded a
-- character, and tells their client to forget its copies of them.
-- @param owner [Player]
-- @param _character [Character the character that is being dropped]
function Items:ActiveCharacterCleared(owner, _character)
  owner:unload_items()
  owner:delete_inventories()
  owner.inventories = nil
  owner.default_inventory = nil

  if !owner:IsBot() then
    Cable.send(owner, 'fl_inventories_clear')
  end
end

local equipment_slots = {
  { 'equipment_helmet', 'ui.inventory.equipment.helmet', 'flux/icons/helmet.png', 1 },
  { 'equipment_mask', 'ui.inventory.equipment.mask', 'flux/icons/gas-mask.png', 1 },
  { 'equipment_torso', 'ui.inventory.equipment.torso', 'flux/icons/t-shirt.png', 1 },
  { 'equipment_hands', 'ui.inventory.equipment.hands', 'flux/icons/gloves.png', 1 },
  { 'equipment_legs', 'ui.inventory.equipment.legs', 'flux/icons/trousers.png', 1 },
  { 'equipment_back', 'ui.inventory.equipment.back', 'flux/icons/light-backpack.png', 1 },
  { 'equipment_accessories', 'ui.inventory.equipment.accessories', 'flux/icons/cube.png', 4 }
}

--- Creates an inventory and puts it into the table of the player's inventories.
-- @param inventories [Map the inventories of the player, keyed by inventory type]
-- @param inv_type [String]
-- @param title [String language phrase]
-- @param width [Number]
-- @param height [Number]
-- @param multislot [Boolean]
-- @return [Inventory]
local function add_inventory(inventories, inv_type, title, width, height, multislot)
  local inventory = Inventory.new()
    inventory.title = title
    inventory:set_size(width, height)
    inventory.type = inv_type
    inventory.multislot = multislot
  inventories[inv_type] = inventory

  return inventory
end

--- Creates the default set of the player's inventories:
-- main inventory, pockets and the equipment slots.
-- @param _owner [Player]
-- @param inventories [Map table to put the new inventories into, keyed by inventory type]
function Items:AdjustPlayerInventories(_owner, inventories)
  local main_inventory = add_inventory(inventories, 'main_inventory', 'ui.inventory.main_inventory',
    Config.get('items_inventory_width'), Config.get('items_inventory_height'), true)
  main_inventory.default = true

  for _, slot in ipairs(equipment_slots) do
    local inv_type, title, icon, height = unpack(slot)

    add_inventory(inventories, inv_type, title, 1, height, false).icon = icon
  end

  local pockets = add_inventory(inventories, 'pockets', 'ui.inventory.pockets',
    1, Config.get('items_pockets_height'), false)
  pockets.infinite_width = true
end

--- Deletes the items of a character that is about to be deleted.
-- @param _actor [Player]
-- @param id [Number ID of the character]
-- @param _character [Character]
function Items:PreDeleteCharacter(_actor, id, _character)
  Item.delete_character_items(id)
end

--- Puts the contents of the container items of the map into the inventories of their
-- container items once the items of the map have been loaded. Contents that do not fit
-- are unloaded again.
-- @param items [List<Item>]
function Items:MapItemsLoaded(items)
  Item.unload(Inventories.place_items(items))
end

--- Adds the position of the item in its inventory and its rotation to what a client is sent
-- about the item, and the ID and the custom data of the item attached to it, such as the
-- magazine loaded into a weapon, as `attached_id` and `attached_data`.
-- @param item_obj [Item]
-- @param fields [Map fields of the item that are going to be sent]
function Items:AdjustItemNetworkData(item_obj, fields)
  fields.x = item_obj.x
  fields.y = item_obj.y
  fields.inventory_type = item_obj.inventory_type
  fields.inventory_id = item_obj.inventory_id
  fields.rotated = item_obj.rotated

  local attached = item_obj.attached_item

  if attached then
    fields.attached_id = attached.id
    fields.attached_data = attached.data
  end
end

--- Reloads the weapon item in the hands of a player who presses the reload key, unless holding
-- that key raises and lowers the weapon (see `RaiseGun:toggles_on_reload_key`): then a short
-- press reloads, through the `ReloadKeyTapped` hook.
-- @param actor [Player]
-- @param key [Number IN_ enumerator]
function Items:KeyPress(actor, key)
  if key != IN_RELOAD then return end
  if RaiseGun and RaiseGun:toggles_on_reload_key(actor:GetActiveWeapon()) then return end

  self:reload_active_weapon(actor)
end

--- Reloads the weapon item in the hands of a player who has pressed the reload key too briefly
-- for the Raise Weapon plugin to raise or lower their weapon.
-- @param actor [Player]
function Items:ReloadKeyTapped(actor)
  self:reload_active_weapon(actor)
end

--- Hands the reserves of a player over to the weapon they switch to on the next tick, once the
-- switch has happened (see `Items:update_reserve`).
-- @param actor [Player]
-- @param _old_weapon [Weapon]
-- @param _new_weapon [Weapon]
function Items:PlayerSwitchWeapon(actor, _old_weapon, _new_weapon)
  timer.Simple(0, function()
    if IsValid(actor) then
      self:update_reserve(actor)
    end
  end)
end

--- Hands the reserves of a player over to their active weapon when it has changed without a
-- switch that `Items:PlayerSwitchWeapon` saw, such as when a weapon is given, selected or
-- stripped by the server. The active weapon that was looked at last is remembered in the
-- `fl_reserve_checked` field of the player, so that nothing more is done until it changes.
-- @param actor [Player]
-- @param _cur_time [Number]
function Items:PlayerThink(actor, _cur_time)
  local active = actor:GetActiveWeapon()

  if active == actor.fl_reserve_checked then return end

  actor.fl_reserve_checked = active

  self:update_reserve(actor)
end

--- Keeps a player from picking up an ammo entity of the game whose ammo type a weapon item of
-- theirs keeps its rounds in (see `Items:get_ammo_entity_type` and `Items:get_item_reserve`),
-- so that the entity stays where it is rather than being taken for ammo that the reserve
-- refuses. Asked on every tick while the player touches the entity, and allocates nothing.
-- @param actor [Player]
-- @param entity [Entity]
-- @return [Boolean false to prevent the pickup, nil otherwise]
function Items:PlayerCanPickupItem(actor, entity)
  local ammo_id = self:get_ammo_entity_type(entity:GetClass())

  if ammo_id and self:get_item_reserve(actor, ammo_id) != nil then
    return false
  end
end

--- Keeps the reserve of an ammo type whose rounds a weapon item of the player keeps at what
-- `Items:get_item_reserve` allows: ammo that arrives from elsewhere, such as an ammo pickup or
-- `Player:GiveAmmo`, is taken out again, and a reserve that goes down, as the weapon fires,
-- is remembered. The reserves of a player whose weapons do not come from items are left alone.
-- @param actor [Player]
-- @param ammo_id [Number]
-- @param _old_count [Number]
-- @param new_count [Number]
function Items:PlayerAmmoChanged(actor, ammo_id, _old_count, new_count)
  local allowed = self:get_item_reserve(actor, ammo_id)

  if allowed == nil or new_count == allowed then return end

  if new_count < allowed then
    actor.fl_reserve_ammo[ammo_id] = new_count

    return
  end

  actor:SetAmmo(allowed, ammo_id)
end

--- Loads a weapon that a player is given while they have the weapon item of its class equipped,
-- as when they get up from the ground, with the rounds of that item, on the next tick, once the
-- weapon has its owner. A weapon that an item holds already, and an item whose weapon is out
-- already, are left alone.
-- @param weapon [Weapon]
-- @param owner [Player]
function Items:WeaponEquip(weapon, owner)
  timer.Simple(0, function()
    if !IsValid(weapon) or !IsValid(owner) or weapon:GetOwner() != owner or weapon.fl_weapon_item then return end

    local item_obj = owner:get_item_from_weapon(weapon:GetClass())

    if item_obj and isfunction(item_obj.apply_rounds) and !item_obj:get_weapon() then
      item_obj:apply_rounds(owner, weapon)

      self:update_reserve(owner)
    end
  end)
end

--- Writes the rounds of a weapon entity that a weapon item holds back into the item when the
-- entity is removed without the item being unequipped: on death, when the player falls to the
-- ground or is stripped of their weapons, disconnects or changes character (see
-- `ItemWeapon:release_weapon`).
-- @param entity [Entity]
function Items:EntityRemoved(entity)
  local item_obj = entity.fl_weapon_item

  if item_obj and Item.find_instance_by_id(item_obj.instance_id) == item_obj then
    item_obj:release_weapon(entity.fl_weapon_owner, entity)
  end
end

--- Leaves the ammo types whose rounds the weapon items of a player keep out of the reserve ammo
-- that is saved with their character (see `Items:get_item_reserve`), since the items keep
-- those rounds themselves.
-- @param owner [Player]
-- @param _character [Character]
-- @param ammo [Map amounts by ammo type name]
function Items:AdjustCharacterAmmo(owner, _character, ammo)
  for ammo_name in pairs(ammo) do
    if self:get_item_reserve(owner, game.GetAmmoID(ammo_name)) != nil then
      ammo[ammo_name] = nil
    end
  end
end

--- Puts an item lying in the world into one of the player's inventories
-- and removes its entity. Nothing happens if the player has no inventory of the requested
-- type; the player is notified if the 'CanItemTransfer' hook refuses the inventory or the
-- item does not fit.
-- @param actor [Player]
-- @param item_obj [Item]
-- @param ... [Vararg optional hashes; an inv_type field in one of them sets the inventory type]
function Items:PlayerTakeItem(actor, item_obj, ...)
  local item_entity = item_obj.entity

  if IsValid(item_entity) and !item_entity:IsMarkedForDeletion() then
    local inv_type

    for _, argument in pairs({ ... }) do
      if istable(argument) then
        for key, value in pairs(argument) do
          if key == 'inv_type' then
            inv_type = value
          end
        end
      end
    end

    inv_type = inv_type or item_obj.preferred_inventory or actor.default_inventory

    local player_inventory = actor:get_inventories()[inv_type]

    if !player_inventory then return end

    local can_transfer, transfer_error = hook.Run('CanItemTransfer', item_obj, player_inventory)

    if can_transfer == false then
      if transfer_error then
        actor:notify(transfer_error)
      end

      return
    end

    local w, h = player_inventory:get_item_size(item_obj)

    if !player_inventory:find_position(item_obj, w, h) then
      actor:notify('error.inventory.no_space')

      return
    end

    hook.Run('PreTransferItem', item_obj, player_inventory)

    item_obj:set_entity(nil)

    local success, error_text = actor:add_item(item_obj, inv_type)

    if success then
      actor:sync_inventories()
      item_entity:Remove()

      hook.Run('ItemTransferred', item_obj, player_inventory)
    else
      item_obj:set_entity(item_entity)
      actor:notify(error_text)
    end
  end
end

--- Takes the items out of their inventory and spawns them in front of the player. Does
-- nothing if the first item does not exist or is not in an inventory, and only synchronizes
-- the inventory if it is disabled; stops at the first item that is not in that inventory or
-- that the 'PlayerCanDropItem' hook refuses, notifying the player of the error phrase of a
-- refusal. The inventory of the first item is synchronized whenever it exists, so that the
-- client shows every item where it is. An item that a 'PreTransferItem' handler takes out of
-- the inventory by itself is not spawned.
-- @param actor [Player]
-- @param instance_ids [Number/List<Number> instance id(s) of items from the same inventory]
-- @return [Boolean false if no item has been dropped, nil otherwise]
function Items:PlayerDropItem(actor, instance_ids)
  if isnumber(instance_ids) then
    instance_ids = { instance_ids }
  end

  local trace = actor:GetEyeTraceNoCursor()
  local first_item = Item.find_instance_by_id(table.first(instance_ids))
  local inventory = first_item and Inventories.find(first_item.inventory_id)

  if !inventory then return false end

  if inventory:is_disabled() then
    inventory:sync()

    return false
  end

  local drop_near = trace.HitPos:DistToSqr(actor:GetPos()) < drop_near_distance_sqr
  local has_dropped = false

  for index, instance_id in ipairs(instance_ids) do
    local item_obj = Item.find_instance_by_id(instance_id)

    if !item_obj or item_obj.inventory_id != inventory.id then break end

    --- Called on the server before a player drops an item from an inventory into the
    -- world, once for every item of a dropped stack. The Items plugin uses it to refuse an
    -- equipped item that cannot be unequipped and to ask the `on_drop` callback of the item.
    -- @param actor [Player The player dropping the item]
    -- @param item_obj [Item The item that is about to be dropped]
    -- @return [Boolean Return false to prevent the drop; the items of the stack that
    --   come after this one are not dropped either, String Error phrase to notify the
    --   player with]
    local can_drop, error_text = hook.Run('PlayerCanDropItem', actor, item_obj)

    if can_drop == false then
      if isstring(error_text) then
        actor:notify(error_text)
      end

      break
    end

    if !inventory:release_item(item_obj) then continue end

    has_dropped = true

    if drop_near then
      Item.spawn(trace.HitPos + Vector(0, 0, 5) * index, Angle(0, 0, 0), item_obj, actor)
    else
      local ent = Item.spawn(actor:EyePos() + trace.Normal * 20 + VectorRand() * 5, Angle(0, 0, 0), item_obj, actor)
      local phys_obj = ent:GetPhysicsObject()

      if IsValid(phys_obj) then
        phys_obj:ApplyForceCenter(trace.Normal * 200)
      end
    end
  end

  inventory:sync()

  if !has_dropped then
    return false
  end
end

--- Calls the on_transfer callback of the item before it changes its inventory, and takes an
-- equipped item that is about to leave the storage of its player off their hotbar, which
-- unequips it.
-- @param item_obj [Item]
-- @param new_inventory [Inventory where the item goes, or nil if it is dropped or used up]
-- @param old_inventory [Inventory where the item was, or nil if it is picked up]
function Items:PreTransferItem(item_obj, new_inventory, old_inventory)
  if item_obj.on_transfer then
    item_obj:on_transfer(new_inventory, old_inventory)
  end

  local owner = old_inventory and old_inventory.owner

  if Hotbar.is_storage(old_inventory, owner) and !Hotbar.is_storage(new_inventory, owner) then
    Hotbar.release_item(owner, item_obj)
  end
end

--- Takes an equipped item that has been taken out of the storage of its player off their
-- hotbar, which unequips it.
-- @param item_obj [Item]
-- @param inventory [Inventory the inventory the item was in]
function Items:ItemTaken(item_obj, inventory)
  local owner = inventory.owner

  if Hotbar.is_storage(inventory, owner) then
    Hotbar.release_item(owner, item_obj)
  end
end

--- Takes the entries that lie past the item slots off the hotbars of the players when the
-- `items_hotbar_slots` config is lowered.
-- @param key [String key of the config that has changed]
-- @param old_value [Any]
-- @param new_value [Any]
function Items:ConfigChanged(key, old_value, new_value)
  if key != 'items_hotbar_slots' or !isnumber(old_value) or !isnumber(new_value) then return end
  if new_value >= old_value then return end

  for _, target in player.Iterator() do
    Hotbar.trim(target)
  end
end

--- Closes the inventory of a transferred container item
-- for the players who were viewing it and do not have the container anymore.
-- @param item_obj [Item]
-- @param _new_inventory [Inventory where the item went, or nil if it was dropped or used up]
-- @param _old_inventory [Inventory where the item was, or nil if it was picked up]
function Items:ItemTransferred(item_obj, _new_inventory, _old_inventory)
  local inventory = item_obj.inventory

  if inventory then
    local receivers = inventory.receivers

    for i = #receivers, 1, -1 do
      local receiver = receivers[i]

      if IsValid(receiver) and !receiver:has_item_by_id(item_obj.instance_id) then
        receiver:close_inventory(inventory)
      end
    end
  end
end

--- Closes, once a second, every inventory for the receivers who are no longer entitled to
-- it, so that staying a receiver does not depend on the client reporting that it has closed
-- the window. The inventories that one entity owns are closed for a receiver together, so
-- that the 'InventoryClosed' hook runs once when, for example, a player walks away from
-- another player whose inventories they were viewing.
-- @see [Inventory#can_be_viewed_by]
-- @see [Player#close_inventories]
function Items:OneSecond()
  local stale = {}

  for _id, inventory in pairs(Inventories.all()) do
    local receivers = inventory.receivers

    for i = 1, #receivers do
      local receiver = receivers[i]

      if IsValid(receiver) and !inventory:can_be_viewed_by(receiver) then
        local holder = inventory.owner or inventory
        local holders = stale[receiver] or {}
        local inventories = holders[holder] or {}

        stale[receiver] = holders
        holders[holder] = inventories
        inventories[#inventories + 1] = inventory
      end
    end
  end

  for receiver, holders in pairs(stale) do
    for _holder, inventories in pairs(holders) do
      receiver:close_inventories(inventories)
    end
  end
end

--- Checks whether the item can be moved inside of the inventory: asks the can_move callback
-- of the item and prevents moving items in disabled inventories.
-- @param item_obj [Item]
-- @param inventory [Inventory]
-- @param x [Number target slot]
-- @param y [Number target slot]
-- @return [Boolean false to prevent the move, String text of the error; nothing to allow it]
function Items:CanItemMove(item_obj, inventory, x, y)
  if item_obj.can_move then
    local success, error_text = item_obj:can_move(inventory, x, y)

    if success == false then
      return false, error_text
    end
  end

  if inventory:is_disabled() then
    return false, 'error.inventory.disabled'
  end
end

--- Checks whether the item can be transferred to the inventory: equipment and pockets
-- restrictions, the can_transfer callback of the item, the can_contain callback
-- of the container the inventory belongs to, and whether the inventory is disabled.
-- @param item_obj [Item]
-- @param inventory [Inventory the inventory the item is being transferred to]
-- @param x [Number target slot, or nil if the position is yet to be found]
-- @param y [Number target slot, or nil if the position is yet to be found]
-- @return [Boolean false to prevent the transfer, String text of the error; nothing to allow it]
function Items:CanItemTransfer(item_obj, inventory, x, y)
  local inv_type = inventory.type

  if inv_type:start_with('equipment') and (!item_obj.equip_slot or item_obj.equip_inv != inv_type) then
    return false, 'error.inventory.cant_equip'
  end

  if inv_type == 'pockets' and !item_obj.pocket_size then
    return false, 'error.inventory.too_big'
  end

  if item_obj.can_transfer then
    local success, error_text = item_obj:can_transfer(inventory, x, y)

    if success == false then
      return false, error_text
    end
  end

  if inventory.instance_id then
    local item_container = Item.find_instance_by_id(inventory.instance_id)

    if !item_container then
      return false, 'error.inventory.invalid_item'
    end

    local success, error_text = item_container:can_contain(item_obj)

    if success == false then
      return false, error_text
    end
  end

  if inventory:is_disabled() then
    return false, 'error.inventory.disabled'
  end
end

--- Takes the equipped throwable items away from the player who has thrown a grenade.
-- @param actor [Player]
-- @param _entity [Entity the grenade]
function Items:PlayerThrewGrenade(actor, _entity)
  if !IsValid(actor) or !actor:IsPlayer() then return end

  local items = actor:get_items()

  for i = 1, #items do
    local item_obj = items[i]

    if item_obj:is('throwable') and item_obj:is_equipped() then
      actor:take_item_by_id(item_obj.instance_id)
    end
  end
end

--- Calls the on_use callback of the item, then takes the item out of its inventory and
-- removes it, along with its entity if it lies in the world, unless the callback returned
-- true to keep it or false to cancel the use. The callback cannot be undone, so an item
-- that a `PreTransferItem` handler takes out of its inventory by itself is kept where the
-- handler has put it.
-- @param actor [Player]
-- @param item_obj [Item]
-- @param ... [Vararg extra arguments of the action]
-- @return [Boolean false if the use was canceled, nil otherwise]
function Items:PlayerUseItem(actor, item_obj, ...)
  if item_obj.on_use then
    local result = item_obj:on_use(actor)

    if result == true then
      return
    elseif result == false then
      return false
    end
  end

  local inventory = !IsValid(item_obj.entity) and Inventories.find(item_obj.inventory_id)

  if inventory then
    inventory:destroy_item(item_obj)
  else
    Item.remove(item_obj)
  end
end

--- Tells the client to rebuild the player model preview when a wearable item is equipped.
-- @param owner [Player]
-- @param item_obj [Item]
function Items:ItemEquipped(owner, item_obj)
  if item_obj:is('wearable') then
    Cable.send(owner, 'fl_rebuild_player_panel')
  end
end

--- Tells the client to rebuild the player model preview when a wearable item is unequipped.
-- @param owner [Player]
-- @param item_obj [Item]
function Items:ItemUnequipped(owner, item_obj)
  if item_obj:is('wearable') then
    Cable.send(owner, 'fl_rebuild_player_panel')
  end
end
