--- ItemUsable is the base class for items that do something when they are used.
-- A derived item overrides `use(actor)` with its effect and, to forbid the use in some
-- cases, `can_use(actor)`. The `max_uses` field sets how many times the item can be used
-- before it is removed from the inventory, 1 by default. The uses that are left are kept
-- in the `uses` custom data of the instance; when `max_uses` is above 1 they are shown in
-- the name of the item and on its inventory slot, and the weight of the item shrinks with
-- them.

class 'ItemUsable' extends 'ItemBase'

ItemUsable.name = 'Usable Items Base'
ItemUsable.description = 'An item that can be used.'
ItemUsable.max_uses = 1

if CLIENT then
  --- Called when the inventory slot of the item is painted over.
  -- Draws the amount of uses left if the item can be used more than once.
  -- @param w [Number width of the slot panel]
  -- @param _h [Number height of the slot panel]
  function ItemUsable:paint_over_slot(w, _h)
    if self.max_uses > 1 then
      Item.draw_slot_count(self:get_uses()..'/'..self.max_uses, w)
    end
  end
end

--- Returns the translated name of the item,
-- followed by the amount of uses left if the item can be used more than once.
-- @return [String]
function ItemUsable:get_name()
  if self.max_uses > 1 then
    return self:get_counted_name(self:get_uses(), self.max_uses)
  end

  return t(self.print_name or self.name)
end

--- Returns the share of uses the item has left, which scales its weight and its price.
-- @return [Number between 0 and 1]
function ItemUsable:get_fraction_left()
  return math.Clamp(self:get_uses() / self.max_uses, 0, 1)
end

--- Returns the amount of uses the item has left.
-- @return [Number]
function ItemUsable:get_uses()
  return self:get_data('uses', self.max_uses)
end

--- Called on the server by the 'PlayerUseItem' hook when a player uses the item.
-- Calls ItemUsable:use unless ItemUsable:can_use returns false, and spends one use.
-- Returning nothing/nil removes the item from the inventory as soon as it's used,
-- false prevents the item from being used at all,
-- true prevents the item from being removed upon use.
-- @param actor [Player]
-- @return [Boolean true if there are uses left, false if it cannot be used, nil if used up]
function ItemUsable:on_use(actor)
  if self:can_use(actor) != false then
    self:use(actor)

    local uses = self:get_uses() - 1

    self:set_data('uses', uses)

    if uses > 0 then
      return true
    end
  else
    return false
  end
end

--- Called by ItemUsable:on_use when a player uses the item.
-- Override it to make the item do something.
-- @param _actor [Player]
function ItemUsable:use(_actor)
end

--- Called by ItemUsable:on_use before the item is used.
-- Override it and return false to prevent the item from being used.
-- @param _actor [Player]
-- @return [Boolean false to prevent the use, nil otherwise]
function ItemUsable:can_use(_actor)
end
