--- ItemThrowable is the base class for weapons that are used up when thrown, such as
-- grenades.
-- A derived item sets `weapon_class`, the class of the weapon (`'weapon_frag'` by
-- default). Like any weapon it is an item of the hotbar. Equipping the item gives the weapon
-- with a single piece of the ammo type it throws, as the weapon entity names it, and makes it
-- the active weapon. Unequipping strips the weapon and, if the ammo is gone, takes the item
-- away from the player; when the player has no such weapon entity it keeps the item and only
-- prints a developer message. Unlike the other weapons it has no unload button. The Items plugin
-- takes equipped throwable items away when the `PlayerThrewGrenade` hook is run.
-- @module [ItemThrowable]

if !ItemWeapon then
  require_relative 'sh_item_weapon'
end

class 'ItemThrowable' extends 'ItemWeapon'

ItemThrowable.name = 'Throwable Base'
ItemThrowable.description = 'A throwable weapon.'
ItemThrowable.category = 'item.category.throwable'
ItemThrowable.equip_slot = 'item.slot.throwable'
ItemThrowable.weapon_class = 'weapon_frag'
ItemThrowable.background_color = Color(150, 150, 50)
ItemThrowable.custom_buttons.unload = nil

--- Called when the item gets equipped.
-- Gives the player the throwable weapon with a single piece of ammo and makes it active.
-- @param owner [Player]
function ItemThrowable:post_equipped(owner)
  local weapon = owner:Give(self.weapon_class, true)

  if IsValid(weapon) then
    owner:SetActiveWeapon(weapon)
    owner:SetAmmo(1, weapon:GetPrimaryAmmoType())
  else
    Flux.dev_print('Invalid weapon class: '..self.weapon_class)
  end
end

--- Called when the item gets unequipped. Strips the weapon from the player and takes the item
-- away from them if they have no ammo for it left. Without the weapon entity it returns early,
-- keeping the item, and prints a developer message.
-- @param owner [Player]
function ItemThrowable:post_unequipped(owner)
  local weapon = owner:GetWeapon(self.weapon_class)

  if !IsValid(weapon) then
    Flux.dev_print('Invalid weapon class: '..self.weapon_class)

    return
  end

  local thrown = owner:GetAmmoCount(weapon:GetPrimaryAmmoType()) == 0

  self:strip_weapon(owner, weapon)

  if thrown then
    owner:take_item_by_id(self.instance_id)
  end
end
