--- Server hooks of the Areas API plugin: they load the areas of the map, write again the areas whose
-- write has failed, send the areas to players, check every second which players have entered
-- or left an area, and make a player who disconnects leave the areas they are in.

--- Sends all stored areas to the player who has just initialized.
-- @param actor [Player]
function Area:PlayerInitialized(actor)
  Cable.send(actor, 'fl_areas_load', Areas.all())
end

--- Loads the areas of the map from the database.
-- @see [Areas.load]
function Area:LoadData()
  Areas.load()
end

--- Writes again the areas whose last write has failed.
-- @see [Areas.flush]
function Area:SaveData()
  Areas.flush()
end

--- Checks every player against the areas once a second.
-- @see [Areas.update_player]
function Area:OneSecond()
  local cur_time = CurTime()

  for _, actor in player.Iterator() do
    Areas.update_player(actor, cur_time)
  end
end

--- Makes a player who leaves the server leave every area they are inside of.
-- @param actor [Player]
function Area:PlayerDisconnected(actor)
  Areas.leave_all(actor)
end
