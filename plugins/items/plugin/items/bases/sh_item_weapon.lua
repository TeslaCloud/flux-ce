--- ItemWeapon is the base class for items that give the player a weapon while equipped.
-- A derived item sets `weapon_class`, the class of the weapon (`'weapon_pistol'` by
-- default), and usually `equip_slot`, which is `'item.slot.primary'` by default.
-- A weapon is an item of the hotbar: putting it on the hotbar equips it, which gives the
-- weapon to the player and selects it; taking it off unequips it, which strips the weapon and
-- puts the hands up if the weapon was in them.
--
-- The rounds of the weapon belong to the item, not to the player, in one of these ways:
--
-- - `magazine`, a list of the IDs of the magazine items it takes (see `ItemMagazine`): the
--   weapon fires the rounds of the magazine loaded into it. The magazine instance is attached
--   to the weapon item (see `Item.attach`): it leaves its inventory and goes wherever the weapon
--   goes, into the world, containers, other inventories and the database, and is removed along
--   with the weapon. A magazine should hold no more rounds than the clip of the weapon entity;
-- - `ammo`, the ID of an ammunition item (see `ItemAmmo`), which names the kind of rounds it
--   takes, and `capacity`: the weapon has an integral magazine, such as a shotgun tube or a
--   revolver cylinder, loaded with loose rounds of that kind from ammunition items and loaders
--   (see `ItemLoader`) and kept in the `rounds` custom data of the weapon item;
-- - neither, for a weapon without ammunition such as a melee weapon.
--
-- `secondary_ammo`, the ID of an ammunition item, and `secondary_capacity` (1 by default) give
-- the secondary fire rounds of its own, such as the grenades of an underbarrel launcher, kept
-- in the `secondary_rounds` custom data. `ItemWeapon:get_ammo_slot` decides what the weapon
-- takes.
--
-- While the weapon is out, the engine fires what the item holds. The clip of the weapon holds
-- the rounds of the item. A weapon without a clip, such as the rocket launcher, and the
-- secondary fire draw on the reserve of their ammo type, which holds the rounds of the item
-- only while the weapon is the active one (see `Items:update_reserve`); the reserves of the
-- ammo types of the weapon items that are out hold nothing else, so that the engine never
-- reloads by itself and ammo that reaches the player from elsewhere is taken out again (see
-- `Items:PlayerAmmoChanged`). What has been fired is written back into the item when the
-- weapon stops being the active one, when it is unequipped, when the character is saved, on
-- death and whenever the weapon entity is removed in another way, such as on a fall to the
-- ground, when the player is stripped of their weapons, disconnects or changes character. A
-- weapon that the player is given again while the item is equipped, as when they get up, is
-- loaded from the item again.
--
-- Dragging a magazine, an ammunition item or a loader that the weapon takes onto it, or the
-- weapon onto them, loads it (see `Item.combine`): a magazine takes the place of the loaded
-- one, which goes back with its rounds where the new one was, an ammunition item loads one
-- round into an integral magazine and fills the secondary fire up, and a loader moves as many
-- rounds as fit. The reload key (see `ItemWeapon:find_reload_source`) swaps in the fullest
-- magazine in the storage of the player that the weapon takes and that has more rounds than
-- the loaded one, or loads an integral magazine from the fullest loader there, or from an
-- ammunition item when it holds a single round, with the reload animation and `reload_sound`;
-- with the Raise Weapon plugin it does so on a short press, as a long one raises or lowers the
-- weapon.
-- The unload button of the menu gives everything back: the magazine with its rounds, and loose
-- rounds into ammunition items of their kind that have room or into an extra one, never into a
-- loader; with no room left, the player is told and the rest stays loaded.
-- What the weapon holds, read from the weapon itself while it is out, is shown after the name
-- of the item and on its slot. A loaded weapon counts as an item with contents (see
-- `ItemBase:has_contents`), which cannot be sold or destroyed until it is unloaded.
-- @module [ItemWeapon]

if !ItemEquipable then
  require_relative 'sh_item_equipable'
end

local IsValid = IsValid

class 'ItemWeapon' extends 'ItemEquipable'

ItemWeapon.name = 'Weapon Base'
ItemWeapon.description = 'A weapon that can be equipped.'
ItemWeapon.category = 'item.category.weapon'
ItemWeapon.equip_slot = 'item.slot.primary'
ItemWeapon.weapon_class = 'weapon_pistol'
ItemWeapon.background_color = Color(150, 100, 50)
ItemWeapon.secondary_capacity = 1
ItemWeapon:add_button('unload', {
  name = 'item.option.unload',
  icon = 'icon16/add.png',
  callback = 'on_unload',
  on_show = item_obj -> !IsValid(item_obj.entity) and item_obj:is_loaded()
})

--- Tells how the weapon takes an item: a magazine whose ID its `magazine` list holds, or the
-- loose rounds of an ammunition item or a loader of the kind of its `ammo` or `secondary_ammo`
-- (see `ItemAmmo:get_ammo_id`).
-- @param item_obj [Item]
-- @return [String 'magazine' for a magazine it is loaded with, 'primary' for the loose rounds
--   of its integral magazine, 'secondary' for those of its secondary fire; nil if it does not
--   take the item]
function ItemWeapon:get_ammo_slot(item_obj)
  if !item_obj.get_ammo_role then return end

  if item_obj:get_ammo_role() == 'magazine' then
    if !self.magazine then return end

    local id = item_obj.id

    for _, magazine_id in ipairs(self.magazine) do
      if magazine_id == id then
        return 'magazine'
      end
    end

    return
  end

  local ammo_id = item_obj:get_ammo_id()

  if !ammo_id then return end

  if ammo_id == self.ammo then
    return 'primary'
  elseif ammo_id == self.secondary_ammo then
    return 'secondary'
  end
end

--- Checks whether the weapon can be used on an item: on a magazine, an ammunition item or a
-- loader that it takes, which it is loaded with (see `ItemWeapon:get_ammo_slot`).
-- @param other [Item]
-- @return [Boolean]
function ItemWeapon:can_combine(other)
  return self:get_ammo_slot(other) != nil
end

--- Returns the rounds that the loaded magazine holds and its capacity, as the magazine item
-- keeps them. The client knows them from the `attached_id` and `attached_data` fields that the
-- server sends with the weapon.
-- @return [Number rounds, Number capacity; nothing if no magazine is loaded]
function ItemWeapon:get_magazine_rounds()
  if SERVER then
    local magazine = self.attached_item

    if magazine then
      return magazine:get_rounds(), magazine.capacity
    end

    return
  end

  local template = self.attached_id and Item.find_by_id(self.attached_id)

  if !template then return end

  local data = self.attached_data or template.data
  local rounds = data.rounds ?? 0

  return rounds, template.capacity
end

--- Returns the rounds that the item keeps for the weapon and how many it holds: those of its
-- magazine, or those of its integral magazine. While the weapon is out, the weapon itself may
-- hold another count (see `ItemWeapon:get_rounds`).
-- @return [Number rounds, Number capacity; nothing for a weapon without a magazine loaded or
--   without ammunition]
function ItemWeapon:get_item_rounds()
  if self.magazine then
    return self:get_magazine_rounds()
  elseif self.ammo then
    return self:get_data('rounds', 0), self.capacity
  end
end

--- Returns the rounds of the secondary fire that the item keeps.
-- @return [Number]
function ItemWeapon:get_item_secondary_rounds()
  return self:get_data('secondary_rounds', 0)
end

--- Returns the weapon entity that the item has given to a player, while they still have it.
-- The client knows only the weapons of the local player.
-- @return [Weapon, Player its owner; nothing if the weapon is not out]
function ItemWeapon:get_weapon()
  if CLIENT then
    local client = PLAYER

    if !IsValid(client) or !self:is_equipped() then return end

    local weapon = client:GetWeapon(self.weapon_class)

    if IsValid(weapon) then
      return weapon, client
    end

    return
  end

  local weapon = self.weapon_entity

  if !IsValid(weapon) or weapon.fl_weapon_item != self then return end

  local owner = weapon.fl_weapon_owner

  if IsValid(owner) and weapon:GetOwner() == owner then
    return weapon, owner
  end
end

--- Checks whether the reserves of a player hold the reserve rounds of a weapon entity of the
-- item: on the server while it is the weapon that `Items:update_reserve` has given them to, on
-- the client while it is the active weapon.
-- @param owner [Player]
-- @param weapon [Weapon]
-- @return [Boolean]
function ItemWeapon:holds_reserve(owner, weapon)
  if SERVER then
    return owner.fl_reserve_weapon == weapon
  end

  return owner:GetActiveWeapon() == weapon
end

--- Returns the rounds that the weapon is loaded with and how many it holds: what the weapon
-- holds while it is out, what the item keeps otherwise.
-- @return [Number rounds, Number capacity; nothing for a weapon without a magazine loaded or
--   without ammunition]
function ItemWeapon:get_rounds()
  local rounds, capacity = self:get_item_rounds()

  if !rounds then return end

  local weapon, owner = self:get_weapon()

  if weapon then
    if weapon:GetMaxClip1() > 0 then
      rounds = weapon:Clip1()
    elseif self:holds_reserve(owner, weapon) then
      rounds = owner:GetAmmoCount(weapon:GetPrimaryAmmoType())
    end
  end

  return rounds, capacity
end

--- Returns the rounds of the secondary fire: what the reserve holds while the weapon is out and
-- the active one, what the item keeps otherwise.
-- @return [Number]
function ItemWeapon:get_secondary_rounds()
  local weapon, owner = self:get_weapon()

  if weapon and self.secondary_ammo and self:holds_reserve(owner, weapon) then
    return owner:GetAmmoCount(weapon:GetSecondaryAmmoType())
  end

  return self:get_item_secondary_rounds()
end

--- Checks whether the weapon has anything to unload: a magazine, or loose rounds.
-- @return [Boolean]
function ItemWeapon:is_loaded()
  local rounds = self:get_rounds()

  if self.magazine and rounds != nil then
    return true
  end

  return (rounds or 0) > 0 or self:get_secondary_rounds() > 0
end

--- Checks whether the weapon is loaded, which keeps it from being sold or destroyed as an item
-- with something inside.
-- @return [Boolean]
function ItemWeapon:has_contents()
  return self:is_loaded()
end

--- Returns the translated name of the item, followed by the rounds it is loaded with and how
-- many it holds.
-- @return [String]
function ItemWeapon:get_name()
  local rounds, capacity = self:get_rounds()

  if !rounds then
    return t(self.print_name or self.name)
  end

  return self:get_counted_name(rounds, capacity)
end

if CLIENT then
  --- Called when the slot of the item is painted over. Draws the rounds that the weapon is
  -- loaded with and how many it holds.
  -- @param w [Number width of the slot panel]
  -- @param _h [Number height of the slot panel]
  function ItemWeapon:paint_over_slot(w, _h)
    local rounds, capacity = self:get_rounds()

    if rounds then
      Item.draw_slot_count(rounds..'/'..capacity, w)
    end
  end
end

if SERVER then
  --- Checks whether the weapon item keeps the rounds of an ammo type for a weapon entity: the
  -- type of its magazine or integral magazine, or the type of its secondary fire. Server-side
  -- only.
  -- @param weapon [Weapon]
  -- @param ammo_id [Number]
  -- @return [Boolean]
  function ItemWeapon:holds_ammo_type(weapon, ammo_id)
    if (self.magazine or self.ammo) and weapon:GetPrimaryAmmoType() == ammo_id then
      return true
    end

    return self.secondary_ammo != nil and weapon:GetSecondaryAmmoType() == ammo_id
  end

  --- Makes a weapon entity fire what the item holds (see the file description) and ties it to
  -- the item until it is removed or `ItemWeapon:release_weapon` lets it go: its clip holds the
  -- rounds of the item, and the reserves of the ammo types of the item hold nothing but what
  -- the active weapon item has put there. The rounds come from the item, so a weapon that is
  -- out already has what it holds written back first (`ItemWeapon:store_rounds`), as loading,
  -- unloading and `ItemWeapon:on_detach` do; a weapon that has just been given holds nothing
  -- yet. Server-side only.
  -- @param owner [Player who has the weapon]
  -- @param weapon [Weapon]
  function ItemWeapon:apply_rounds(owner, weapon)
    weapon.fl_weapon_item = self
    weapon.fl_weapon_owner = owner
    self.weapon_entity = weapon

    if self:holds_reserve(owner, weapon) then
      self:apply_reserve(owner, weapon)
    end

    local reserve = owner.fl_reserve_ammo
    local ammo_type = weapon:GetPrimaryAmmoType()

    if self.magazine or self.ammo then
      if weapon:GetMaxClip1() > 0 then
        weapon:SetClip1(self:get_item_rounds() or 0)
      end

      if ammo_type >= 0 and (!reserve or !reserve[ammo_type]) then
        owner:SetAmmo(0, ammo_type)
      end
    end

    local secondary_type = weapon:GetSecondaryAmmoType()

    if self.secondary_ammo and secondary_type >= 0 and (!reserve or !reserve[secondary_type]) then
      owner:SetAmmo(0, secondary_type)
    end
  end

  --- Gives the reserve rounds of the item, those of a weapon without a clip and those of the
  -- secondary fire, to the reserves of the player while a weapon entity of the item is the
  -- active one, and remembers them in the `fl_reserve_weapon` and `fl_reserve_ammo` fields of
  -- the player. Called by `Items:update_reserve`. Server-side only.
  -- @param owner [Player]
  -- @param weapon [Weapon]
  function ItemWeapon:apply_reserve(owner, weapon)
    local reserve = {}
    local ammo_type = weapon:GetPrimaryAmmoType()
    local secondary_type = weapon:GetSecondaryAmmoType()

    if (self.magazine or self.ammo) and weapon:GetMaxClip1() <= 0 and ammo_type >= 0 then
      reserve[ammo_type] = self:get_item_rounds() or 0
    end

    if self.secondary_ammo and secondary_type >= 0 then
      reserve[secondary_type] = self:get_item_secondary_rounds()
    end

    owner.fl_reserve_weapon = weapon
    owner.fl_reserve_ammo = reserve

    for reserve_type, count in pairs(reserve) do
      owner:SetAmmo(count, reserve_type)
    end
  end

  --- Sets the rounds of the loaded magazine or of the integral magazine, between none and the
  -- capacity, and sends the weapon to the clients that know it when the magazine has changed.
  -- Nothing changes for a weapon without a magazine loaded. Server-side only.
  -- @param rounds [Number]
  function ItemWeapon:set_rounds(rounds)
    if self.magazine then
      local magazine = self.attached_item

      if magazine and magazine:get_rounds() != rounds then
        magazine:set_rounds(rounds)

        Item.network_item(nil, self.instance_id)
      end
    elseif self.ammo then
      rounds = math.Clamp(math.floor(rounds), 0, self.capacity)

      if self:get_data('rounds', 0) != rounds then
        self:set_data('rounds', rounds)
      end
    end
  end

  --- Sets the rounds of the secondary fire, between none and its capacity. Server-side only.
  -- @param rounds [Number]
  function ItemWeapon:set_secondary_rounds(rounds)
    rounds = math.Clamp(math.floor(rounds), 0, self.secondary_capacity)

    if self:get_item_secondary_rounds() != rounds then
      self:set_data('secondary_rounds', rounds)
    end
  end

  --- Writes what a weapon entity of the item holds back into the item: its clip, and the
  -- reserves of its ammo types while they hold its rounds, as the `fl_reserve_ammo` field of
  -- the player counts them, which `Items:PlayerAmmoChanged` lowers as the weapon fires. The
  -- reserves themselves are not read, since the engine empties them without a word when the
  -- player spawns. Server-side only.
  -- @param owner [Player who has the weapon]
  -- @param weapon [Weapon]
  function ItemWeapon:store_rounds(owner, weapon)
    local has_rounds = self.magazine or self.ammo
    local has_clip = weapon:GetMaxClip1() > 0

    if has_rounds and has_clip then
      self:set_rounds(weapon:Clip1())
    end

    local reserve = owner.fl_reserve_ammo

    if !reserve or !self:holds_reserve(owner, weapon) then return end

    local count = reserve[weapon:GetPrimaryAmmoType()]

    if has_rounds and !has_clip and count then
      self:set_rounds(count)
    end

    local secondary_count = self.secondary_ammo and reserve[weapon:GetSecondaryAmmoType()]

    if secondary_count then
      self:set_secondary_rounds(secondary_count)
    end
  end

  --- Takes the reserve rounds of the item back from the reserves of the player when a weapon
  -- entity of the item stops being the active one or goes away: writes them into the item and
  -- empties those reserves. Does nothing unless the reserves hold the rounds of that weapon.
  -- Server-side only.
  -- @param owner [Player]
  -- @param weapon [Weapon]
  function ItemWeapon:release_reserve(owner, weapon)
    if !self:holds_reserve(owner, weapon) then return end

    self:store_rounds(owner, weapon)

    local reserve = owner.fl_reserve_ammo

    owner.fl_reserve_weapon = nil
    owner.fl_reserve_ammo = nil

    for reserve_type in pairs(reserve or {}) do
      owner:SetAmmo(0, reserve_type)
    end
  end

  --- Lets go of a weapon entity that the item has given, before it is stripped or once it is
  -- being removed: writes back what it holds and takes back its reserve rounds. Does nothing
  -- for a weapon entity that the item does not hold. Server-side only.
  -- @param owner [Player who had the weapon; nothing is written back if it is not valid]
  -- @param weapon [Weapon]
  function ItemWeapon:release_weapon(owner, weapon)
    if weapon.fl_weapon_item != self then return end

    if IsValid(owner) then
      self:store_rounds(owner, weapon)
      self:release_reserve(owner, weapon)
    end

    weapon.fl_weapon_item = nil

    if self.weapon_entity == weapon then
      self.weapon_entity = nil
    end
  end

  --- Called when the item gets equipped. Gives the player the weapon, selects it and loads it
  -- with the rounds of the item.
  -- @param owner [Player]
  function ItemWeapon:post_equipped(owner)
    local weapon = owner:Give(self.weapon_class, true)

    if !IsValid(weapon) then
      weapon = owner:GetWeapon(self.weapon_class)
    end

    if IsValid(weapon) then
      owner:SelectWeapon(self.weapon_class)

      self:apply_rounds(owner, weapon)

      Items:update_reserve(owner)
    else
      Flux.dev_print('Invalid weapon class: '..self.weapon_class)
    end
  end

  --- Strips the weapon of the item from the player and, if it was the weapon in their hands,
  -- makes the hands weapon of the hotbar active.
  -- @param owner [Player]
  -- @param weapon [Weapon the weapon of the item that the player has]
  function ItemWeapon:strip_weapon(owner, weapon)
    local held = owner:GetActiveWeapon() == weapon

    owner:StripWeapon(self.weapon_class)

    if held then
      owner:SelectWeapon(Hotbar.hands_weapon)
    end
  end

  --- Called when the item gets unequipped. Writes the rounds of the weapon back into the item
  -- and strips the weapon from the player.
  -- @param owner [Player]
  function ItemWeapon:post_unequipped(owner)
    local weapon = owner:GetWeapon(self.weapon_class)

    if IsValid(weapon) then
      self:release_weapon(owner, weapon)
      self:strip_weapon(owner, weapon)
    else
      Flux.dev_print('Invalid weapon class: '..self.weapon_class)
    end
  end

  --- Called on the server before the character of the player that has the item is saved.
  -- Writes the rounds of the weapon back into the item while the weapon is out.
  -- @param _owner [Player]
  function ItemWeapon:on_save(_owner)
    local weapon, owner = self:get_weapon()

    if weapon then
      self:store_rounds(owner, weapon)
    end
  end

  --- Takes an item that was saved as attached to the weapon back as its magazine, when the
  -- weapon takes that magazine and has no other. Called by `Inventories.place_items`.
  -- @param item_obj [Item]
  -- @return [Boolean whether the item is the magazine of the weapon now]
  function ItemWeapon:restore_attached(item_obj)
    local current = self.attached_item

    if current == item_obj then return true end
    if current or self:get_ammo_slot(item_obj) != 'magazine' then return false end

    self.attached_item = item_obj

    return true
  end

  --- Called once the magazine has been taken off the weapon (see `Item.detach`). While a weapon
  -- entity of the item is out, the magazine gets the rounds that its clip holds, the reserve
  -- rounds of the weapon entity are written back into the item (see `ItemWeapon:store_rounds`)
  -- and the weapon entity is loaded again from the item, so that it fires no rounds that the
  -- item does not hold and none that it has fired come back.
  -- @param item_obj [Item the magazine]
  function ItemWeapon:on_detach(item_obj)
    local weapon, owner = self:get_weapon()

    if !weapon then return end

    if self.magazine and weapon:GetMaxClip1() > 0 then
      item_obj:set_rounds(weapon:Clip1())
    end

    self:store_rounds(owner, weapon)
    self:apply_rounds(owner, weapon)
  end

  --- Uses the weapon on an item that `ItemWeapon:can_combine` accepts, which loads it. Called
  -- by `Item.combine`.
  -- @param actor [Player]
  -- @param other [Item]
  -- @return [Boolean whether anything has been loaded, String error phrase]
  function ItemWeapon:combine(actor, other)
    return self:load(actor, other)
  end

  --- Finds where an item that is in no inventory and lies nowhere would go back to on behalf of
  -- a player: the inventory that holds the weapon, or else an inventory of the storage of the
  -- player, the first that would take it through a transfer (see the `CanItemTransfer` hook)
  -- and has room for it.
  -- @param actor [Player]
  -- @param item_obj [Item an item, or an item template for an item that has yet to be created]
  -- @return [Inventory, nil if there is none]
  function ItemWeapon:find_stow_inventory(actor, item_obj)
    local own = Inventories.find_by_item(self)
    local candidates = { own }

    for inv_type in pairs(Hotbar.storage_types) do
      local storage = actor:get_inventory(inv_type)

      if storage and storage != own then
        candidates[#candidates + 1] = storage
      end
    end

    for _, inventory in ipairs(candidates) do
      if hook.Run('CanItemTransfer', item_obj, inventory) != false then
        local x, y = inventory:find_position(item_obj, inventory:get_item_size(item_obj))

        if x and y then
          return inventory
        end
      end
    end
  end

  --- Puts an item back on behalf of a player where `ItemWeapon:find_stow_inventory` finds room
  -- for it, and synchronizes that inventory.
  -- @param actor [Player]
  -- @param item_obj [Item an item that is in no inventory and lies nowhere]
  -- @return [Boolean whether the item has been put somewhere]
  function ItemWeapon:stow(actor, item_obj)
    local inventory = self:find_stow_inventory(actor, item_obj)

    if !inventory or !inventory:add_item(item_obj) then return false end

    inventory:sync()

    return true
  end

  --- Loads a magazine into the weapon in place of the loaded one, which goes back where the new
  -- one was, with its rounds, if that slot would take it (see the `CanItemTransfer` hook), and
  -- synchronizes that inventory.
  -- @param magazine [Item a magazine that the weapon takes, in the slots of an inventory]
  -- @return [Boolean whether the magazine has been loaded, String error phrase]
  function ItemWeapon:swap_magazine(magazine)
    local inventory = Inventories.find_by_item(magazine)

    if !inventory then
      return false, 'error.inventory.invalid_item'
    end

    local old = self.attached_item
    local x, y, rotated = magazine.x, magazine.y, magazine.rotated

    if old then
      local accepted, error_text = hook.Run('CanItemTransfer', old, inventory, x, y)

      if accepted == false then
        return false, error_text or 'error.item.no_room_to_unload'
      end
    end

    if !inventory:release_item(magazine) then
      return false, 'error.inventory.invalid_item'
    end

    if old then
      old.rotated = rotated

      if !inventory:add_item(old, x, y) then
        magazine.rotated = rotated
        inventory:add_item(magazine, x, y)
        inventory:sync()

        return false, 'error.inventory.no_space'
      end
    end

    Item.attach(self, magazine)

    inventory:sync()

    return true
  end

  --- Loads the weapon with loose rounds of an ammunition item or a loader: one round from an
  -- ammunition item into the integral magazine, as many as fit and the item has otherwise.
  -- @param source [Item an ammunition item or a loader that the weapon takes]
  -- @param slot [String 'primary' for the integral magazine, 'secondary' for the secondary fire]
  -- @return [Boolean whether any rounds have been loaded, String error phrase]
  function ItemWeapon:load_rounds(source, slot)
    local rounds, capacity

    if slot == 'primary' then
      rounds, capacity = self:get_data('rounds', 0), self.capacity
    else
      rounds, capacity = self:get_item_secondary_rounds(), self.secondary_capacity
    end

    if rounds >= capacity then
      return false, 'error.item.ammo_full'
    end

    local wanted = (slot == 'primary' and source:get_ammo_role() == 'loose') ? 1 : capacity - rounds
    local taken = source:take_rounds(wanted)

    if taken <= 0 then
      return false, 'error.item.ammo_empty'
    end

    if slot == 'primary' then
      self:set_rounds(rounds + taken)
    else
      self:set_secondary_rounds(rounds + taken)
    end

    return true
  end

  --- Checks whether a player may load or unload the weapon: they can handle items and the
  -- inventory that holds the weapon is not disabled. Server-side only.
  -- @param actor [Player]
  -- @return [Boolean, String error phrase]
  function ItemWeapon:can_be_handled_by(actor)
    if !actor:can_handle_items() then return false end

    local inventory = Inventories.find_by_item(self)

    if inventory and inventory:is_disabled() then
      return false, 'error.inventory.disabled'
    end

    return true
  end

  --- Loads the weapon with a magazine or with the loose rounds of an ammunition item or a loader
  -- that it takes (see `ItemWeapon:load_rounds`), on behalf of a player, out or not. The weapon
  -- entity that is out is written back first and loaded again afterward, and plays the reload
  -- animation if it is in the hands of its player. Synchronizes the inventory of the weapon.
  -- Does not check where the items are: `Item.combine` and `ItemWeapon:reload` do. Server-side
  -- only.
  -- @param actor [Player]
  -- @param ammo_obj [Item a magazine, an ammunition item or a loader that the weapon takes]
  -- @return [Boolean whether anything has been loaded, String error phrase; no phrase when a
  --   handler of the PlayerCanLoadWeapon hook has refused]
  function ItemWeapon:load(actor, ammo_obj)
    local slot = self:get_ammo_slot(ammo_obj)

    if !slot then
      return false, 'error.item.cant_combine'
    end

    local allowed, error_text = self:can_be_handled_by(actor)

    if !allowed then
      return false, error_text
    end

    --- Called on the server before a player loads a weapon item with a magazine or with loose
    -- rounds, by dragging, through a menu button or with the reload key. A handler that
    -- refuses tells the player why if it wants to; nobody else does.
    -- @param actor [Player The player who loads the weapon]
    -- @param weapon_obj [Item The weapon item]
    -- @param ammo_obj [Item The magazine, ammunition item or loader]
    -- @return [Boolean Return false to prevent the loading]
    if hook.Run('PlayerCanLoadWeapon', actor, self, ammo_obj) == false then return false end

    local weapon, owner = self:get_weapon()

    if weapon then
      self:store_rounds(owner, weapon)
    end

    local loaded

    if slot == 'magazine' then
      loaded, error_text = self:swap_magazine(ammo_obj)
    else
      loaded, error_text = self:load_rounds(ammo_obj, slot)
    end

    if !loaded then
      return false, error_text
    end

    if weapon then
      self:apply_rounds(owner, weapon)

      if owner:GetActiveWeapon() == weapon then
        self:play_reload(owner, weapon)
      end
    end

    Item.network_item(nil, self.instance_id)
    Inventories.find_by_item(self)?.:sync()

    --- Called on the server after a player has loaded a weapon item with a magazine or with
    -- loose rounds. An ammunition item that has been emptied is a removed instance by then.
    -- @param actor [Player The player who loaded the weapon]
    -- @param weapon_obj [Item The weapon item]
    -- @param ammo_obj [Item The magazine, ammunition item or loader]
    hook.Run('WeaponLoaded', actor, self, ammo_obj)

    return true
  end

  --- Plays the reload animation and `reload_sound` of a weapon entity of the item in the hands
  -- of its player, and keeps it from firing until the animation is over: its `fl_reload_end`
  -- networked float tells the `StartCommand` handler of the Items plugin when that is, on the
  -- server and on the client of the player. The sound reaches the players around from the
  -- server, and the player of the weapon from their own client through the
  -- `fl_weapon_reload_sound` message, since the server may run this inside of a predicted hook
  -- of that player, whose sounds the engine does not send back to them. A weapon without a clip
  -- reloads by itself.
  -- @param owner [Player]
  -- @param weapon [Weapon]
  function ItemWeapon:play_reload(owner, weapon)
    if weapon:GetMaxClip1() <= 0 then return end

    weapon:SendWeaponAnim(ACT_VM_RELOAD)
    owner:SetAnimation(PLAYER_RELOAD)

    local reload_sound = self.reload_sound

    if reload_sound then
      local listeners = RecipientFilter()

      listeners:AddPAS(weapon:GetPos())
      listeners:RemovePlayer(owner)

      weapon:EmitSound(reload_sound, 75, 100, 1, CHAN_ITEM, 0, 0, listeners)

      Cable.send(owner, 'fl_weapon_reload_sound', weapon, reload_sound)
    end

    local viewmodel = owner:GetViewModel()
    local duration = IsValid(viewmodel) and viewmodel:SequenceDuration() or 1
    local reload_end = CurTime() + duration

    weapon:SetNW2Float('fl_reload_end', reload_end)
    weapon:SetNextPrimaryFire(reload_end)
    weapon:SetNextSecondaryFire(reload_end)
  end

  --- Reloads the weapon entity of the item in the hands of its player from their storage with
  -- what `ItemWeapon:find_reload_source` finds. A full weapon is left alone; the player is told
  -- when they carry nothing to reload with, and nothing more when a handler of the
  -- PlayerCanLoadWeapon hook refuses. Called on the reload key (see
  -- `Items:reload_active_weapon`). Server-side only.
  -- @param owner [Player]
  -- @param weapon [Weapon]
  function ItemWeapon:reload(owner, weapon)
    if !self.magazine and !self.ammo then return end

    self:store_rounds(owner, weapon)

    local rounds, capacity = self:get_item_rounds()

    if rounds and rounds >= capacity then return end

    local source = self:find_reload_source(owner, rounds or 0)

    if source then
      self:load(owner, source)
    else
      owner:notify('error.item.nothing_to_reload')
    end
  end

  --- Finds what the reload key loads the weapon with from the storage of a player: the fullest
  -- magazine that the weapon takes with more rounds than the loaded one; for an integral
  -- magazine, the fullest loader of its kind that can reload it (see `ItemLoader:can_reload`),
  -- or an ammunition item of its kind when the integral magazine holds a single round, which is
  -- what one ammunition item loads anyway. Items in a disabled inventory are left out, as
  -- `Item.combine` refuses them. Server-side only.
  -- @param owner [Player]
  -- @param rounds [Number the rounds that the weapon is loaded with]
  -- @return [Item, nil if the player carries nothing to reload the weapon with]
  function ItemWeapon:find_reload_source(owner, rounds)
    local single = !self.magazine and self.capacity <= 1
    local best, most = nil, self.magazine and rounds or 0

    for _, item_obj in ipairs(Hotbar.get_storage_items(owner)) do
      local slot = self:get_ammo_slot(item_obj)

      if !slot or Inventories.find_by_item(item_obj)?.:is_disabled() then continue end

      local role = item_obj:get_ammo_role()

      if single then
        if slot == 'primary' and role == 'loose' then
          return item_obj
        end
      elseif slot == 'magazine' or (slot == 'primary' and role == 'loader' and item_obj:can_reload(owner)) then
        local item_rounds = item_obj:get_rounds()

        if item_rounds > most then
          best, most = item_obj, item_rounds
        end
      end
    end

    return best
  end

  --- Puts loose rounds back into ammunition items of an ID on behalf of a player: into those in
  -- their storage that have room, and the rest into one extra item where
  -- `ItemWeapon:find_stow_inventory` finds room for it. Works out first whether all the rounds
  -- find a place and changes nothing if they do not, which is also the case when they would
  -- need more than one extra item.
  -- @param actor [Player]
  -- @param ammo_id [String ID of the ammunition item]
  -- @param rounds [Number]
  -- @return [Boolean whether the rounds have been put back]
  function ItemWeapon:return_rounds(actor, ammo_id, rounds)
    local template = Item.find_by_id(ammo_id)

    if !template then return false end

    local boxes = {}
    local left = rounds

    for _, item_obj in ipairs(Hotbar.get_storage_items(actor)) do
      if left <= 0 then break end

      if item_obj.id == ammo_id then
        local space = item_obj.capacity - item_obj:get_rounds()

        if space > 0 then
          boxes[#boxes + 1] = item_obj
          left -= space
        end
      end
    end

    local inventory = nil

    if left > 0 then
      if left > template.capacity then return false end

      inventory = self:find_stow_inventory(actor, template)

      if !inventory then return false end

      local box = Item.create(ammo_id)

      if !box then return false end

      box:set_rounds(left)

      if !inventory:add_item(box) then
        Item.remove(box)

        return false
      end

      inventory:sync()
      rounds -= left
    end

    for _, box in ipairs(boxes) do
      if rounds <= 0 then break end

      local count = math.min(rounds, box.capacity - box:get_rounds())

      box:set_rounds(box:get_rounds() + count)
      Inventories.find_by_item(box)?.:sync()

      rounds -= count
    end

    return true
  end

  --- Unloads the weapon on behalf of a player: puts its magazine with its rounds, then the
  -- loose rounds of its integral magazine and of its secondary fire, back into the inventory
  -- of the weapon or into the storage of the player (see `ItemWeapon:stow` and
  -- `ItemWeapon:return_rounds`). Stops at the first that does not fit, which stays loaded.
  -- The weapon entity that is out is written back first and loaded again afterward.
  -- Server-side only.
  -- @param actor [Player]
  -- @return [Boolean whether anything has been unloaded, String error phrase]
  function ItemWeapon:unload(actor)
    local allowed, error_text = self:can_be_handled_by(actor)

    if !allowed then
      return false, error_text
    end

    --- Called on the server before a player unloads a weapon item through its menu.
    -- @param actor [Player The player who unloads the weapon]
    -- @param weapon_obj [Item The weapon item]
    -- @return [Boolean Return false to prevent the unloading]
    if hook.Run('PlayerCanUnloadWeapon', actor, self) == false then return false end

    local weapon, owner = self:get_weapon()

    if weapon then
      self:store_rounds(owner, weapon)
    end

    local magazine = self.attached_item
    local rounds = self.ammo and self:get_data('rounds', 0) or 0
    local secondary_rounds = self.secondary_ammo and self:get_item_secondary_rounds() or 0

    if !magazine and rounds <= 0 and secondary_rounds <= 0 then
      return false, 'error.item.nothing_to_unload'
    end

    local unloaded = false

    if magazine then
      if self:stow(actor, magazine) then
        unloaded = true
      else
        error_text = 'error.item.no_room_to_unload'
      end
    end

    if !error_text and rounds > 0 then
      if self:return_rounds(actor, self.ammo, rounds) then
        self:set_rounds(0)

        unloaded = true
      else
        error_text = 'error.item.no_room_to_unload'
      end
    end

    if !error_text and secondary_rounds > 0 then
      if self:return_rounds(actor, self.secondary_ammo, secondary_rounds) then
        self:set_secondary_rounds(0)

        unloaded = true
      else
        error_text = 'error.item.no_room_to_unload'
      end
    end

    if weapon then
      self:apply_rounds(owner, weapon)
    end

    if unloaded then
      Item.network_item(nil, self.instance_id)
      Inventories.find_by_item(self)?.:sync()

      --- Called on the server after a player has unloaded a weapon item through its menu, even
      -- if only part of what it was loaded with has found room.
      -- @param actor [Player The player who unloaded the weapon]
      -- @param weapon_obj [Item The weapon item]
      hook.Run('WeaponUnloaded', actor, self)
    end

    return unloaded, error_text
  end

  --- Called on the server when a player presses the unload button of the menu. Unloads the
  -- weapon (see `ItemWeapon:unload`) and tells the player why if not everything has come out.
  -- @param actor [Player]
  function ItemWeapon:on_unload(actor)
    local _unloaded, error_text = self:unload(actor)

    if error_text then
      actor:notify(error_text)
    end
  end
end
