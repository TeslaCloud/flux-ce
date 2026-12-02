--- Migration that creates the `vendors` table, which holds the vendors of every map: one row
-- per vendor, with where it stands, its name, description, model and animation, the currency it
-- trades in, its money pool, its buy-back rate and its phrases. Its items and factions are rows
-- of `vendor_items` and `vendor_factions`.

local CreateVendors = ActiveRecord.Migration.new()

--- Creates the vendors table.
function CreateVendors:change()
  create_table('vendors', function(t)
    t:string { 'map', null = false }
    t:float  { 'pos_x', null = false }
    t:float  { 'pos_y', null = false }
    t:float  { 'pos_z', null = false }
    t:float  { 'pitch', null = false }
    t:float  { 'yaw', null = false }
    t:float  { 'roll', null = false }
    t:string 'name'
    t:text   'description'
    t:string 'model'
    t:string 'animation'
    t:string 'currency_id'
    t:bigint 'money'
    t:float  'buy_rate'
    t:json   'phrases'
    t:timestamps()
  end)

  add_index('vendors', 'map')
end

return CreateVendors
