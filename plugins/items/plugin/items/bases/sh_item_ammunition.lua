--- ItemAmmo is the base class for items that hold loose rounds of ammunition, such as a box of
-- bullets or a single rifle grenade; `ItemMagazine` builds on it. A derived item sets
-- `ammo_class`, the name of the ammo type of the rounds as the engine knows it (`'Pistol'` by
-- default), and `capacity`, the most rounds it holds (100 by default). An instance keeps its
-- rounds in its `rounds` custom data and starts full. With a capacity above 1 they are shown
-- after its name and on its slot as `[rounds/capacity]`, and its weight and the price a vendor
-- pays for it shrink with them. Only an item with a capacity of 1 should be stackable, since
-- the items of a stack are not told apart.
--
-- Dragging the item onto a magazine of its ammo type fills the magazine, and onto a weapon that
-- takes its rounds loose (`ItemWeapon.ammo` and `ItemWeapon.secondary_ammo`) loads the weapon,
-- and so does dragging either of them onto the item (see `Item.combine`). The item keeps the
-- rounds that do not fit and is removed once it is empty. The load button of its menu does the
-- same with the weapon item in the hands of the player if that takes the rounds, or else with
-- the first weapon item in their storage that does, or else with the emptiest magazine there.
-- @module [ItemAmmo]

class 'ItemAmmo' extends 'ItemBase'

ItemAmmo.name = 'Ammunition Base'
ItemAmmo.description = 'An item that holds rounds of ammunition.'
ItemAmmo.category = 'item.category.ammo'
ItemAmmo.model = 'models/items/boxsrounds.mdl'
ItemAmmo.background_color = Color(200, 200, 70)
ItemAmmo.stackable = false
ItemAmmo.ammo_class = 'Pistol'
ItemAmmo.capacity = 100
ItemAmmo:add_button('load', {
  name = 'item.option.load',
  icon = 'icon16/gun.png',
  callback = 'on_load',
  on_show = item_obj -> !IsValid(item_obj.entity) and item_obj:find_load_target(PLAYER) != nil
})

--- Returns how many rounds the item holds.
-- @return [Number]
function ItemAmmo:get_rounds()
  return self:get_data('rounds', self.capacity)
end

--- Returns the translated name of the item, followed by its rounds and its capacity if it
-- holds more than one round.
-- @return [String]
function ItemAmmo:get_name()
  if self.capacity <= 1 then
    return t(self.print_name or self.name)
  end

  return self:get_counted_name(self:get_rounds(), self.capacity)
end

--- Returns the share of its capacity that the item holds, which scales its weight and the price
-- a vendor pays for it.
-- @return [Number between 0 and 1]
function ItemAmmo:get_fraction_left()
  return math.Clamp(self:get_rounds() / self.capacity, 0, 1)
end

if CLIENT then
  --- Called when the slot of the item is painted over. Draws its rounds and its capacity if it
  -- holds more than one round.
  -- @param w [Number width of the slot panel]
  -- @param _h [Number height of the slot panel]
  function ItemAmmo:paint_over_slot(w, _h)
    if self.capacity > 1 then
      Item.draw_slot_count(self:get_rounds()..'/'..self.capacity, w)
    end
  end
end

--- Checks whether the item can be used on another one: on a magazine of its ammo type, which
-- it fills, or on a weapon item that takes its rounds loose, which it loads.
-- @param other [Item]
-- @return [Boolean]
function ItemAmmo:can_combine(other)
  if other:is('magazine') then
    return other.ammo_class == self.ammo_class
  end

  return other:is('weapon') and other:get_ammo_slot(self) != nil
end

--- Finds what the load button of the menu loads the item into: the weapon item in the hands of
-- a player if it takes the item, or else the first weapon item in their storage that does, or
-- else the magazine with the fewest rounds there that the item can fill.
-- @param owner [Player]
-- @return [Item, nil if there is none]
function ItemAmmo:find_load_target(owner)
  local held = owner:get_active_weapon_item()

  if held and held:is('weapon') and self:can_combine(held) then
    return held
  end

  local weapon, magazine

  for _, item_obj in ipairs(Hotbar.get_storage_items(owner)) do
    if item_obj != self and self:can_combine(item_obj) then
      if item_obj:is('weapon') then
        weapon = weapon or item_obj
      elseif item_obj:is('magazine') and (!magazine or item_obj:get_rounds() < magazine:get_rounds()) then
        magazine = item_obj
      end
    end
  end

  return weapon or magazine
end

if SERVER then
  --- Sets how many rounds the item holds, between none and its capacity. Server-side only.
  -- @param rounds [Number]
  function ItemAmmo:set_rounds(rounds)
    self:set_data('rounds', math.Clamp(math.floor(rounds), 0, self.capacity))
  end

  --- Takes rounds out of the item, as many as it has up to the amount, and synchronizes its
  -- inventory; the item is removed once it is empty. Server-side only.
  -- @param amount [Number]
  -- @return [Number how many rounds have been taken]
  function ItemAmmo:take_rounds(amount)
    local rounds = self:get_rounds()
    local taken = math.min(rounds, amount)

    if taken <= 0 then return 0 end

    local inventory = Inventories.find_by_item(self)

    if taken < rounds then
      self:set_rounds(rounds - taken)

      inventory?.:sync()
    elseif inventory then
      inventory:destroy_item(self)
    else
      Item.remove(self)
    end

    return taken
  end

  --- Uses the item on another one that `ItemAmmo:can_combine` accepts: fills the magazine or
  -- loads the weapon. Called by `Item.combine`. Server-side only.
  -- @param actor [Player]
  -- @param other [Item]
  -- @return [Boolean whether anything has changed, String error phrase]
  function ItemAmmo:combine(actor, other)
    if other:is('magazine') then
      return other:fill(self)
    end

    return other:load(actor, self)
  end

  --- Called on the server when a player presses the load button of the menu. Uses the item on
  -- what `ItemAmmo:find_load_target` finds, through `Item.combine`; the player is told why
  -- if nothing is loaded.
  -- @param actor [Player]
  function ItemAmmo:on_load(actor)
    local target = self:find_load_target(actor)

    if !target then
      actor:notify('error.item.no_weapon_for_ammo')

      return
    end

    local combined, error_text = Item.combine(actor, self, target)

    if !combined and error_text then
      actor:notify(error_text)
    end
  end
end
