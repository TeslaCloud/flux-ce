--- A vendor of a map, a row of the `vendors` table: the map (`map`), where it stands (`pos_x` to
-- `roll`), its name, description, model and animation, the currency it trades in
-- (`currency_id`), its money pool (`money`, null when it is unlimited), its buy-back rate
-- (`buy_rate`) and its phrases (`phrases`). Its items are `VendorItem` rows and the factions
-- that may trade with it `VendorFaction` rows. The vendors of the map are kept in
-- `Vendors.records`, each with its settings in its `vendor_data` field.
-- @module [Vendors]

class 'Vendor' extends 'ActiveRecord::Base'
