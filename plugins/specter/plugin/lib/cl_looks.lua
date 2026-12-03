--- The look of the local player. The active look is the base layer, 'look', below every other
-- layer. The 'specter_look' config names the look of every player, and clients follow it when it
-- arrives and whenever it changes, fading over 'specter_look_fade' seconds; `Specter:set_look`
-- changes the look of the local player until the config changes again. A look that is named
-- before it is registered (a project's looks are registered after Specter loads) is applied the
-- moment it is registered. The local player starts with the look the config names.

if !Specter then
  PLUGIN:set_global('Specter')
end

const look_layer = 'look'

local looks = Specter.looks or {}

Specter.looks = looks

local look_options = { priority = -math.huge, fade = 0 }

--- Sets the base layer to the active look, if it is registered.
-- @warning [Internal]
-- @param fade [Number seconds]
function Specter:apply_look(fade)
  local look = looks[self.look_id]

  if !look then return end

  look_options.fade = fade

  self:set_layer(look_layer, look, look_options)
end

--- Changes the look of the local player. A look that is not registered yet is remembered and
-- applied when it is registered.
-- ```
-- Specter:set_look('overcast', 5)
-- ```
-- @param id [String look id]
-- @param fade=0 [Number seconds]
function Specter:set_look(id, fade)
  if !isstring(id) then return end

  self.look_id = id
  self:apply_look(tonumber(fade) or 0)
end

--- Returns the id of the look of the local player.
-- @return [String look id, which may not be registered yet]
function Specter:get_look()
  return self.look_id
end

--- Applies the active look again at once if it names a parameter, so that a parameter registered
-- after the look takes its value. Called when a parameter is registered.
-- @param param_id [String parameter id]
function Specter:refresh_look(param_id)
  local look = looks[self.look_id]

  if look and look[param_id] != nil then
    self:apply_look(0)
  end
end

if !Specter.look_id then
  Specter:set_look(Config.get('specter_look', 'none'), 0)
end
