--- Using one item on another by dragging one onto the other: a repair kit onto a weapon, a key
-- onto a locked box, a magazine onto a weapon. The combination is defined on one of the two
-- items, with two callbacks:
--
-- - `can_combine(other, dragged)`, on both realms: whether the item can be used on `other` (see
--   `ItemBase:can_combine`);
-- - `combine(actor, other, dragged)`, on the server: uses it, and returns true if anything has
--   changed, or false and optionally an error phrase.
--
-- `dragged` is true when the item itself has been dragged onto `other`, and false when `other`
-- has been dragged onto it. A drop asks the dragged item first and the item it lands on second,
-- and the first of them that accepts runs its `combine` callback, so that a combination defined
-- on one item works whichever of the two is dragged, and the dragged item runs its callback
-- when both would accept. `Item.find_combination` is that decision, and the slots of the
-- inventories, which take the color of success where a drop would combine, the ring of a slot
-- of the hotbar, and `Item.combine` on the server all follow it.
--
-- A drop combines wherever one item lands on another one instead of being moved there: onto a
-- slot of the same inventory or of another one that is open for the player, such as the
-- pockets, the main inventory, an open container or a bag; onto a slot of the hotbar, whose
-- item is the equipped one or, for a pinned entry, the instance that the entry uses; and as an
-- entry of the hotbar onto a slot of an inventory. An entry dropped onto another entry is moved
-- and never combined. A dragged stack gives its last instance, the one its menu acts on, and a
-- stack that is dropped onto gives its first. A button of a menu that uses its item on another
-- one calls `Item.combine` with its item as the dragged one.
--
-- Combining moves nothing: both items stay where they were, the dragged one in its own slot and
-- stack, unless the `combine` callback does otherwise. Which of the two it keeps, which it
-- consumes and whether it produces an item are its choice, in any mix:
--
-- - change the data of either item, or nothing that shows, and keep both where they are, as a
--   repair kit that mends a weapon does;
-- - consume the dragged item, the other one or both, through the `Inventory:destroy_item` of
--   the inventory that holds each (see `Inventories.find_by_item`), which removes that one
--   instance and leaves the rest of its stack;
-- - put a new item in the place of a consumed one with `Inventory:replace_item`, as a knife
--   dragged onto a hide could keep the knife and leave leather strips in place of the hide; it
--   fails with an error phrase and changes nothing when the new item does not fit there, and
--   refuses an item of an equipment inventory and an item that still holds something; the
--   place of an item on the hotbar is its slot in the inventory that holds it, and the hotbar
--   entry of an equipped item goes away with it;
-- - give a new item while keeping one or both, as a pen dragged onto a notepad could give a
--   written note: `Player:find_inventory_for` finds the inventory for it, the one of the item
--   dropped onto if it fits there, else the storage of the player, and creates nothing, so the
--   callback asks it before it changes anything and refuses when there is none; the callback
--   then calls `Inventory:give_item` on that inventory and synchronizes it, since it may be an
--   inventory that held neither item;
-- - refuse with an error phrase, which the player is told, having changed nothing.
--
-- A callback that can fail does what can fail first: a bullet dragged onto a casing replaces
-- the casing with a cartridge, and consumes the bullet only once that has worked.
--
-- `Item.combine` synchronizes the inventories that held the two items once the callback has
-- changed anything, touches neither item afterward and runs the `PlayerCombinedItems` hook. The
-- client asks `can_combine` every frame while an item is dragged over another one, so it
-- decides from what the client knows of both items, their fields and their custom data, and
-- allocates nothing.
-- @module [Item]

mod 'Item'

--- Decides what a drop of one item onto another one does, asking the two items in the order
-- that the module describes. Allocates nothing.
-- @param item_obj [Item the dragged item]
-- @param target [Item the item it is dropped onto]
-- @return [Item the item whose `combine` callback runs, Item the item it is used on, Boolean
--   whether the first is the dragged item; nothing when neither accepts or both are the same]
function Item.find_combination(item_obj, target)
  if item_obj == target then return end

  if item_obj:can_combine(target, true) then
    return item_obj, target, true
  end

  if target:can_combine(item_obj, false) then
    return target, item_obj, false
  end
end
