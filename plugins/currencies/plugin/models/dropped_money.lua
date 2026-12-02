--- Money that lies in the world of a map, a row of the `dropped_money` table: the map, the
-- currency (`currency_id`), the whole amount, where it lies (`pos_x` to `roll`) and whether
-- it is frozen in place (`motion_disabled`). The Currencies plugin keeps the records of its map
-- in `Currencies.dropped_money` and spawns an fl_money entity for each.
-- @module [DroppedMoney]

class 'DroppedMoney' extends 'ActiveRecord::Base'

--- Deletes the row again if the money was picked up or removed while it was still being
-- inserted, when the record had no ID to delete it by.
function DroppedMoney:after_create()
  if self.removed then
    Currencies:delete_dropped_money(self)
  end
end
