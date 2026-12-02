--- Migration that creates the `vendor_factions` table: a faction that may trade with a vendor,
-- one row per vendor and faction. A vendor without rows trades with everyone. Deleting the
-- vendor deletes its factions.

local CreateVendorFactions = ActiveRecord.Migration.new()

--- Creates the vendor_factions table.
function CreateVendorFactions:change()
  create_table('vendor_factions', function(t)
    t:references('vendor', { null = false, index = false, foreign_key = { on_delete = 'cascade' } })
    t:string { 'faction_id', null = false }
    t:timestamps()
  end)

  add_index('vendor_factions', { 'vendor_id', 'faction_id' }, { unique = true })
end

return CreateVendorFactions
