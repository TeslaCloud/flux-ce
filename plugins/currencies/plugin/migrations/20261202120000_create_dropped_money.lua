--- Migration that creates the `dropped_money` table: one row per fl_money entity that lies in
-- the world of a map, with its currency, its whole amount, where it lies and whether it is
-- frozen in place.

local CreateDroppedMoney = ActiveRecord.Migration.new()

--- Creates the dropped_money table.
function CreateDroppedMoney:change()
  create_table('dropped_money', function(t)
    t:string  { 'map', null = false }
    t:string  { 'currency_id', null = false }
    t:bigint  { 'amount', null = false }
    t:float   { 'pos_x', null = false }
    t:float   { 'pos_y', null = false }
    t:float   { 'pos_z', null = false }
    t:float   { 'pitch', null = false }
    t:float   { 'yaw', null = false }
    t:float   { 'roll', null = false }
    t:boolean { 'motion_disabled', default = false }
    t:timestamps()
  end)

  add_index('dropped_money', 'map')
end

return CreateDroppedMoney
