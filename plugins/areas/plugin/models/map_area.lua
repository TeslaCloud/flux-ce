--- An area of a map, a row of the `map_areas` table: the map it belongs to (`map`), the id it is
-- registered under (`area_id`), its type (`kind`), its height (`height`), the heights of its
-- floor and ceiling (`min_height`, `max_height`), its polygons (`polys`) and every other field
-- of the area (`data`). `Areas.load` reads the rows of the map and `Areas.write` writes the row
-- of an area that is registered or removed.

class 'MapArea' extends 'ActiveRecord::Base'
