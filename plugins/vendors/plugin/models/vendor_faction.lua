--- A faction that may trade with a vendor, a row of the `vendor_factions` table: the vendor
-- (`vendor_id`) and the ID of the faction (`faction_id`).
-- @module [Vendors]

class 'VendorFaction' extends 'ActiveRecord::Base'

VendorFaction:belongs_to 'Vendor'
