--- Client-side hooks of Specter: the lazy tick that looks up the gates and runs the updates of the
-- effects, the frame that draws the passes, the change of the screen size, the view effects, the
-- settings of the effects, the configs and settings the gates follow, and the choices of the
-- 'specter_look' config in the config editor.

const FrameTime = FrameTime
const GetViewEntity = GetViewEntity

local state = Specter.state
local view = Specter.view
local view_state = Specter.view_state

--- Looks up the gates of the effects, runs the `update` method of the effects that have one, and
-- computes the final values, which runs the AdjustScreenEffects hook. Eight times a second while
-- the local player exists.
function Specter:LazyTick()
  if !IsValid(PLAYER) then return end

  self:update_gates()
  self:update_effects()
  self:update_values()
end

--- Advances the view effects while they run.
function Specter:Think()
  if view_state.running then
    self:update_view(FrameTime())
  end
end

--- Draws the active passes over the picture of the world. Returns at once while no pass is
-- active and nothing changes.
function Specter:RenderScreenspaceEffects()
  if !state.awake then return end

  self:render_frame()
end

--- Makes the render targets of the effects again at the new size when each is next drawn, and
-- computes the final values again, from which the effects prepare their constants with the
-- screen size.
-- @param _old_width [Number]
-- @param _old_height [Number]
function Specter:OnScreenSizeChanged(_old_width, _old_height)
  self:reset_targets()
  self:invalidate()
end

--- Registers the master switch and the settings of every effect, in the order of their
-- `settings_order`.
function Specter:RegisterClientSettings()
  self:register_settings()
end

--- Adds the headbob, the fall shake and what the AdjustViewEffects hook adds to the view angles.
-- The angles are changed in place and nothing is returned, so the handlers of other plugins and
-- the gamemode still build the view from them. Nothing is added while the local player is seen in
-- third person or looks through another entity.
-- @param client [Player]
-- @param _origin [Vector]
-- @param angles [Angle]
-- @param _fov [Number]
function Specter:CalcView(client, _origin, angles, _fov)
  local pitch, yaw, roll = view.pitch, view.yaw, view.roll

  if pitch == 0 and yaw == 0 and roll == 0 then return end
  if !IsValid(client) or client:ShouldDrawLocalPlayer() or GetViewEntity() != client then return end

  angles.p += pitch
  angles.y += yaw
  angles.r += roll
end

--- Follows the 'specter_look' config with a fade of 'specter_look_fade' seconds (at once when it
-- first arrives), and looks up the gates again when a config they depend on arrives.
-- @param key [String config key]
-- @param old_value [Any]
-- @param new_value [Any]
function Specter:ConfigReceived(key, old_value, new_value)
  if key == 'specter_look' then
    if isstring(new_value) and new_value != old_value then
      self:set_look(new_value, old_value == nil ? 0 : Config.get('specter_look_fade', 3))
    end

    return
  end

  if self:is_gate_config(key) then
    self:update_gates()
    self:invalidate()
  end
end

--- Gives the config editor the registered looks as the choices of the 'specter_look' config.
-- @param key [String config key]
-- @return [List<String> the look ids, nil for any other config]
function Specter:GetConfigChoices(key)
  if key == 'specter_look' then
    return self:get_look_ids()
  end
end

--- Looks up the gates again when the master switch, or the switch or the strength slider of an
-- effect changes.
-- @param id [String setting id]
-- @param _value [Any]
-- @param _old_value [Any]
function Specter:ClientSettingChanged(id, _value, _old_value)
  if !self:is_gate_setting(id) then return end

  self:update_gates()
end
