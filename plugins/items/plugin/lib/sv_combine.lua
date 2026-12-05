--- Server side of using an item on another one: dragging a magazine onto a weapon or a box of
-- rounds onto a magazine, either way round, in an inventory or onto an entry of the hotbar, and
-- the menu buttons that do the same. An item that can be used on others answers
-- `can_combine(other)` on both realms (see `ItemBase:can_combine`) and does it in its
-- `combine(actor, other)` callback; `Item.combine` checks the request before it calls it.

--- Uses an item on another one on behalf of a player, through the `combine` callback of the
-- first. Both have to be distinct instances in the slots of inventories that are open for the
-- player (see `Inventory:is_open_for`) and not disabled, the player has to be able to handle
-- items (see `Player:can_handle_items`) and the first item has to accept the second
-- (`ItemBase:can_combine`). The callback synchronizes what it changes.
-- ```
-- local combined, error_text = Item.combine(actor, magazine, weapon)
--
-- if !combined and error_text then
--   actor:notify(error_text)
-- end
-- ```
-- @param actor [Player]
-- @param item_obj [Item the item that is used]
-- @param target [Item the item it is used on]
-- @return [Boolean whether anything has changed, String error phrase]
function Item.combine(actor, item_obj, target)
  if !Item.is_instance(item_obj) or !Item.is_instance(target) or item_obj == target then
    return false, 'error.inventory.invalid_item'
  end

  if !actor:can_handle_items() then return false end

  local inventory = Inventories.find_by_item(item_obj)
  local target_inventory = Inventories.find_by_item(target)

  if !inventory or !target_inventory or !inventory:is_open_for(actor) or !target_inventory:is_open_for(actor) then
    return false, 'error.inventory.invalid_item'
  end

  if inventory:is_disabled() or target_inventory:is_disabled() then
    return false, 'error.inventory.disabled'
  end

  if !item_obj:can_combine(target) then
    return false, 'error.item.cant_combine'
  end

  --- Called on the server before a player uses an item on another one that accepts it, such
  -- as a magazine on a weapon or a box of rounds on a magazine, once both have been found
  -- within the player's reach.
  -- @param actor [Player The player who uses the item]
  -- @param item_obj [Item The item that is used]
  -- @param target [Item The item it is used on]
  -- @return [Boolean Return false to prevent it]
  if hook.Run('PlayerCanCombineItems', actor, item_obj, target) == false then return false end

  return item_obj:combine(actor, target)
end
