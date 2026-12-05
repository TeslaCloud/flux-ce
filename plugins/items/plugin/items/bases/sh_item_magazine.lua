--- ItemMagazine is the base class for detachable magazines, which hold the rounds that a weapon
-- item fires (see `ItemWeapon.magazine`). A derived item sets `ammo`, the ID of the ammunition
-- item whose rounds it holds (see `ItemAmmo:get_ammo_id`), and `capacity` (18 by default).
-- Like any `ItemAmmo` it keeps its rounds in its `rounds` custom data and shows them after its
-- name and on its slot; a new magazine is empty, and an empty one stays. Magazines do not
-- stack.
--
-- Dragging an ammunition item of its kind onto the magazine, or the magazine onto it, fills the
-- magazine as far as it goes. Dragging it onto a weapon item that takes it, or the weapon onto
-- it, loads it into the weapon, and so does the load button of its menu, with the weapon that
-- `ItemAmmo:find_load_target` finds. A loaded magazine is attached to its weapon (see
-- `Item.attach`) until it is unloaded or swapped for another one.
-- @module [ItemMagazine]

if !ItemAmmo then
  require_relative 'sh_item_ammunition'
end

class 'ItemMagazine' extends 'ItemAmmo'

ItemMagazine.name = 'Magazine Base'
ItemMagazine.description = 'A magazine that holds the rounds of a weapon.'
ItemMagazine.background_color = Color(170, 150, 70)
ItemMagazine.capacity = 18

--- Returns how many rounds the magazine holds.
-- @return [Number]
function ItemMagazine:get_rounds()
  return self:get_data('rounds', 0)
end

--- Returns the kind of rounds that the magazine holds: its `ammo`.
-- @return [String the ID of an ammunition item]
function ItemMagazine:get_ammo_id()
  return self.ammo
end

--- Tells what the item is among the items that hold rounds (see `ItemAmmo:get_ammo_role`).
-- @return [String 'magazine']
function ItemMagazine:get_ammo_role()
  return 'magazine'
end

--- Returns 1: a magazine is a whole item however many rounds it holds, so neither its weight
-- nor the price a vendor pays for it depend on them.
-- @return [Number]
function ItemMagazine:get_fraction_left()
  return 1
end

if SERVER then
  --- Fills the magazine with rounds from an ammunition item, as many as fit and the item has,
  -- and synchronizes the inventories of both. Server-side only.
  -- @param box [Item an ammunition item of the kind of the magazine]
  -- @return [Boolean whether any rounds have been moved, String error phrase]
  function ItemMagazine:fill(box)
    local rounds = self:get_rounds()

    if rounds >= self.capacity then
      return false, 'error.item.ammo_full'
    end

    local taken = box:take_rounds(self.capacity - rounds)

    if taken <= 0 then
      return false, 'error.item.ammo_empty'
    end

    self:set_rounds(rounds + taken)

    Inventories.find_by_item(self)?.:sync()

    return true
  end
end
