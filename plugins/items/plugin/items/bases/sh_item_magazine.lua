--- ItemMagazine is the base class for detachable magazines, which hold the rounds that a weapon
-- item fires (see `ItemWeapon.magazine`). Like any `ItemAmmo` it has an `ammo_class` and a
-- `capacity` (18 by default), keeps its rounds in its `rounds` custom data and shows them after
-- its name and on its slot; a new magazine is empty. Magazines do not stack.
--
-- Dragging a box of rounds of its ammo type onto the magazine, or the magazine onto the box,
-- fills it from the box. Dragging it onto a weapon item that takes it, or the weapon onto it,
-- loads it into the weapon, and so does the load button of its menu, with the weapon in the
-- hands of the player or else the first one in their storage that takes it (see
-- `ItemAmmo:find_load_target`). A loaded magazine is attached to its weapon (see
-- `Item.attach`) until it is unloaded or swapped for another one; an empty one stays.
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

--- Returns 1: a magazine is a whole item however many rounds it holds, so neither its weight
-- nor the price a vendor pays for it depend on them.
-- @return [Number]
function ItemMagazine:get_fraction_left()
  return 1
end

--- Checks whether the magazine can be used on another item: on a box of rounds of its ammo
-- type, which fills it, or on a weapon item that takes it, which it is loaded into.
-- @param other [Item]
-- @return [Boolean]
function ItemMagazine:can_combine(other)
  if other:is('ammo') then
    return other.ammo_class == self.ammo_class
  end

  return other:is('weapon') and other:get_ammo_slot(self) == 'magazine'
end

if SERVER then
  --- Uses the magazine on another item that `ItemMagazine:can_combine` accepts: fills it from
  -- the box, or loads it into the weapon. Called by `Item.combine`. Server-side only.
  -- @param actor [Player]
  -- @param other [Item]
  -- @return [Boolean whether anything has changed, String error phrase]
  function ItemMagazine:combine(actor, other)
    if other:is('ammo') then
      return self:fill(other)
    end

    return other:load(actor, self)
  end

  --- Fills the magazine with rounds from a box, as many as fit and the box has, and
  -- synchronizes the inventories of both. Server-side only.
  -- @param box [Item an ItemAmmo instance of the ammo type of the magazine]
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
