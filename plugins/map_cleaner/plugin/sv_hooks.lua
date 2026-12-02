--- Server side of the Map Cleaner plugin: cleans the map when the framework loads its data and
-- after every map cleanup.

--- Removes the unwanted entities of the map when the framework loads its data, by when the
-- configs changed in game have loaded.
function MapCleaner:LoadData()
  self:clean()
end

--- Removes the unwanted entities again after a map cleanup has put them back.
function MapCleaner:PostCleanupMap()
  self:clean()
end
