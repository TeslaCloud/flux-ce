--- An item that a vendor sells or buys, a row of the `vendor_items` table: the vendor
-- (`vendor_id`), the ID of the item (`template_id`), whether the vendor sells it (`sells`), for
-- how much (`sell_price`, null for the default price) and how many it has (`stock`, null for
-- unlimited stock), and whether it buys it (`buys`) and for how much (`buy_price`, null for the
-- default price).
-- @module [Vendors]

class 'VendorItem' extends 'ActiveRecord::Base'

VendorItem:belongs_to 'Vendor'
