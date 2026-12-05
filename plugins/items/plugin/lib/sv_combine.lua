--- Server side of using one item on another (see `lib/sh_combine.lua`): `Item.combine`, which
-- the drag request and the buttons of the menus that use an item on another one go through.
-- @module [Item]

--- Uses an item on another one on behalf of a player, as a drop of the first onto the second
-- does: the item that `Item.find_combination` picks runs its `combine` callback. Both have to
-- be distinct instances in the slots of inventories that are open for the player (see
-- `Inventory:is_open_for`) and not disabled, and the player has to be able to handle items
-- (see `Player:can_handle_items`). Once the callback has changed anything, the inventories
-- that held the two items and are still in use are synchronized and the `PlayerCombinedItems`
-- hook runs. The caller tells the player the error phrase.
-- ```
-- local combined, error_text = Item.combine(actor, magazine, weapon)
--
-- if !combined and error_text then
--   actor:notify(error_text)
-- end
-- ```
-- @param actor [Player]
-- @param item_obj [Item the item that is used, as the dragged one]
-- @param target [Item the item it is used on, as the one it is dropped onto]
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

  local user, other, dragged = Item.find_combination(item_obj, target)

  if !user then
    return false, 'error.item.cant_combine'
  end

  --- Called on the server before a player uses an item on another one, such as a magazine on
  -- a weapon or a box of rounds on a magazine, once both have been found in inventories open
  -- for the player and one of them has accepted the other (see `Item.find_combination`).
  -- @param actor [Player The player who uses the item]
  -- @param item_obj [Item The item that is used, the dragged one]
  -- @param target [Item The item it is used on, the one it is dropped onto]
  -- @return [Boolean Return false to prevent it]
  if hook.Run('PlayerCanCombineItems', actor, item_obj, target) == false then return false end

  local combined, error_text = user:combine(actor, other, dragged)

  if !combined then
    return false, error_text
  end

  if Inventories.find(inventory.id) == inventory then
    inventory:sync()
  end

  if target_inventory != inventory and Inventories.find(target_inventory.id) == target_inventory then
    target_inventory:sync()
  end

  --- Called on the server after a player has used an item on another one and something has
  -- changed, once the inventories that held them have been synchronized. The `combine`
  -- callback may have removed either item, which `Item.find_instance_by_id` then does not
  -- find.
  -- @param actor [Player The player who has used the item]
  -- @param item_obj [Item The item that has been used, the dragged one]
  -- @param target [Item The item it has been used on, the one it has been dropped onto]
  hook.Run('PlayerCombinedItems', actor, item_obj, target)

  return true
end
