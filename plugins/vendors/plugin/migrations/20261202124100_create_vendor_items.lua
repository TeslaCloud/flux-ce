--- Migration that creates the `vendor_items` table: an item that a vendor sells or buys, one row
-- per vendor and item, with the price it sells the item for and its stock, and the price it buys
-- the item for. Deleting the vendor deletes its items.

local CreateVendorItems = ActiveRecord.Migration.new()

--- Creates the vendor_items table.
function CreateVendorItems:change()
  create_table('vendor_items', function(t)
    t:references('vendor', { null = false, index = false, foreign_key = { on_delete = 'cascade' } })
    t:string  { 'template_id', null = false }
    t:boolean { 'sells', default = false }
    t:bigint  'sell_price'
    t:integer 'stock'
    t:boolean { 'buys', default = false }
    t:bigint  'buy_price'
    t:timestamps()
  end)

  add_index('vendor_items', { 'vendor_id', 'template_id' }, { unique = true })
end

return CreateVendorItems
