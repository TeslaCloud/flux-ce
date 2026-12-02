--- Server-side hook handlers of the 3D Texts plugin: sending the texts and pictures to a
-- player who has initialized, loading them with the data of the framework and writing again
-- the rows whose write has failed.

local cable_send = Cable.send

--- Sends all stored 3D texts and pictures to the player who has just initialized.
-- @param actor [Player]
function SurfaceText:PlayerInitialized(actor)
  cable_send(actor, 'fl_surface_text_load', self.texts)
  cable_send(actor, 'fl_surface_picture_load', self.pictures)
end

--- Loads the 3D texts and pictures of the map when the framework loads its data.
function SurfaceText:LoadData()
  self:load()
end

--- Writes again the 3D texts and pictures whose write has failed when the framework saves its
-- data.
-- @see [SurfaceText:flush]
function SurfaceText:SaveData()
  self:flush()
end
