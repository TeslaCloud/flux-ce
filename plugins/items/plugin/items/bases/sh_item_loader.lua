--- ItemLoader is the base class for loaders, such as a shotgun loop or a revolver speed loader:
-- items that hold loose rounds of one kind to load a weapon item with an integral magazine (see
-- `ItemWeapon.ammo`) in one movement. A loader is an `ItemMagazine` that is never attached to a
-- weapon. A derived item sets `ammo`, the ID of the ammunition item whose rounds it holds (see
-- `ItemAmmo:get_ammo_id`), `capacity` (6 by default) and `requires_hotbar`. It starts empty,
-- shows its rounds after its name and on its slot, is filled from an ammunition item of its
-- kind as a magazine is, and stays when it is empty.
--
-- Dragging the loader onto a weapon item that takes its rounds loose, or the weapon onto it,
-- loads as many rounds as the weapon has room for and the loader holds (see `Item.combine`).
-- Using it, through its menu or from its slot of the hotbar, which it can be pinned to, does the
-- same with the weapon item that `ItemAmmo:find_load_target` finds; the slot uses the fullest
-- loader of its item ID that the player carries (see `ItemLoader:get_pin_rank`). The reload
-- key loads a weapon whose integral magazine holds more than one round from the fullest loader
-- in the storage of the player that can reload it (see `ItemLoader:can_reload`).
-- @module [ItemLoader]

if !ItemMagazine then
  require_relative 'sh_item_magazine'
end

class 'ItemLoader' extends 'ItemMagazine'

ItemLoader.name = 'Loader Base'
ItemLoader.description = 'A loader that holds loose rounds to load a weapon with.'
ItemLoader.background_color = Color(150, 160, 90)
ItemLoader.capacity = 6
ItemLoader.use_text = 'item.option.load'
ItemLoader.use_icon = 'icon16/gun.png'
ItemLoader.custom_buttons.load = nil

--- Whether the reload key draws from the loader only while its item ID is pinned to the hotbar
-- of the player (see `Hotbar`).
ItemLoader.requires_hotbar = false

--- Tells what the item is among the items that hold rounds (see `ItemAmmo:get_ammo_role`).
-- @return [String 'loader']
function ItemLoader:get_ammo_role()
  return 'loader'
end

--- Returns the rounds of the loader as its rank, so that a pinned slot of the hotbar uses the
-- fullest loader (see `ItemBase:get_pin_rank`).
-- @return [Number]
function ItemLoader:get_pin_rank()
  return self:get_rounds()
end

--- Called on the server when a player uses the loader, through its menu or from its slot of the
-- hotbar. Loads the weapon that `ItemAmmo:find_load_target` finds from it (see
-- `ItemAmmo:on_load`); the loader is kept either way.
-- @param actor [Player]
-- @return [Boolean true if anything has been loaded, false to cancel the use]
function ItemLoader:on_use(actor)
  return self:on_load(actor)
end

--- Checks whether the reload key of a weapon may draw from the loader for a player: the loader
-- holds rounds and, if it `requires_hotbar`, its item ID is pinned to the hotbar of the player.
-- @param owner [Player]
-- @return [Boolean]
function ItemLoader:can_reload(owner)
  if self:get_rounds() <= 0 then return false end

  return !self.requires_hotbar or Hotbar.find_slot(owner, self.id) != nil
end

if CLIENT then
  --- Hides the use option of the menu while the loader lies in the world or the local player
  -- carries no weapon that it can load.
  -- @param action [String]
  -- @return [Boolean]
  function ItemLoader:is_action_visible(action)
    return action != 'use' or (!IsValid(self.entity) and self:find_load_target(PLAYER) != nil)
  end
end

if SERVER then
  --- Takes rounds out of the loader, as many as it has up to the amount, and synchronizes its
  -- inventory. The loader stays when it is empty. Server-side only.
  -- @param amount [Number]
  -- @return [Number how many rounds have been taken]
  function ItemLoader:take_rounds(amount)
    local rounds = self:get_rounds()
    local taken = math.min(rounds, amount)

    if taken <= 0 then return 0 end

    self:set_rounds(rounds - taken)

    Inventories.find_by_item(self)?.:sync()

    return taken
  end
end
