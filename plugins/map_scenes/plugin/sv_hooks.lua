--- Server hooks of the MapScenes plugin: they send the mapscene points to a player who has
-- finished loading, load the points of the map and write again the points whose write has
-- failed.

local cable_send = Cable.send

--- Sends all mapscene points to a player who has finished loading.
-- @param actor [Player]
function MapScenes:PlayerInitialized(actor)
  cable_send(actor, 'fl_mapscene_load', self.points)
end

--- Loads the mapscene points of the map when the framework loads its data.
function MapScenes:LoadData()
  self:load()
end

--- Writes again the mapscene points whose write has failed when the framework saves its data.
-- @see [MapScenes:flush]
function MapScenes:SaveData()
  self:flush()
end
