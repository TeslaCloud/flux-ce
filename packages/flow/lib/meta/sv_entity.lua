--- Server side of the `Entity` extensions. `Entity:notify` lets code that notifies whoever runs
-- a command, which is an invalid entity for the server console, call `actor:notify` without
-- checking for the console first; `Player` has its own `notify`. `Entity:init_physics_box`
-- gives an entity whose model has no collision model a body all the same.

local ent_meta = FindMetaTable('Entity')

const box_min_size = 4
const box_max_size = 128
const box_max_offset = 128

--- Fits the extent of a model along one axis into a physics box: around the center of the
-- extent, at least `box_min_size` and at most `box_max_size` units long. An extent whose
-- center is more than `box_max_offset` units from the origin of the entity gets the smallest
-- box around the origin instead, so that nothing large and unseen stands where nothing is drawn.
-- @param low [Number lower bound of the model on the axis]
-- @param high [Number upper bound of the model on the axis]
-- @return [Number lower bound of the box, Number upper bound of the box]
local function fit_box_axis(low, high)
  local center = (low + high) * 0.5

  if math.abs(center) > box_max_offset then
    return box_min_size * -0.5, box_min_size * 0.5
  end

  local half = math.Clamp((high - low) * 0.5, box_min_size * 0.5, box_max_size * 0.5)

  return center - half, center + half
end

--- Sends a notification to the entity, which only reaches anyone when the entity is the
-- server console: the message is then written to the server log, translated. Serverside
-- only.
-- ```
-- -- in a command that can be run from the server console
-- actor:notify('error.invalid_amount')
-- ```
-- @param message [String text or language phrase]
-- @param arguments=nil [Map values to substitute into the phrase]
-- @param color=nil [Color]
-- @see [Flux.Player#notify]
function ent_meta:notify(message, arguments, color)
  if IsValid(self) then return end

  Flux.Player:notify(self, message, arguments, color)
end

--- Gives the entity a box of physics from the bounds of its model, for a model without a
-- collision model, on which `PhysicsInit` leaves the entity without a physics object and out
-- of the reach of traces. The box is the hull of the model fitted on every axis by
-- `fit_box_axis`, and the collision bounds of the entity become the same box. The entity is
-- an oriented box solid, which its clients receive with it: physics, movement and hull traces
-- collide with the box as it turns, and line traces hit the hitboxes of the model, which
-- follow its mesh, or the box for a model that has no hitboxes. Serverside only.
-- ```
-- self:PhysicsInit(SOLID_VPHYSICS)
--
-- if !IsValid(self:GetPhysicsObject()) then
--   self:init_physics_box()
-- end
-- ```
function ent_meta:init_physics_box()
  local mins, maxs = self:GetModelBounds()
  local min_x, max_x = fit_box_axis(mins.x, maxs.x)
  local min_y, max_y = fit_box_axis(mins.y, maxs.y)
  local min_z, max_z = fit_box_axis(mins.z, maxs.z)

  mins:SetUnpacked(min_x, min_y, min_z)
  maxs:SetUnpacked(max_x, max_y, max_z)

  self:PhysicsInitBox(mins, maxs)
  self:SetSolid(SOLID_OBB)
end
