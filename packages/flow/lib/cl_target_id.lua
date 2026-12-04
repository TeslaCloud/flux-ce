--- The place of the target ID on the screen. `GM:HUDDrawTargetID` hangs the target ID of an
-- entity from the point that `Flux.TargetID:get_position` returns, and a drawer of a target ID
-- records the area it takes around that point with `Flux.TargetID:set_area`. The target IDs of
-- players (`GM:DrawPlayerTargetID`), of items (`fl_item`), of money (`fl_money`) and of
-- containers (`Containers:DrawEntityTargetID`) record theirs; any other drawer that hangs its
-- target ID from that point may do the same. Labels drawn above the heads of players, such as
-- the typing bubbles of the Display Typing plugin, read the area with `Flux.TargetID:get_area`
-- and keep clear of it. The area is kept relative to its point and placed in the view of the
-- frame that asks for it, which fits the labels that are drawn before the target ID in the
-- same frame.
-- @module [Flux::TargetID]

mod 'Flux::TargetID'

const IsValid = IsValid
const FrameNumber = FrameNumber

local lifted_position = Vector()
local area_entity, area_frame
local area_left, area_top, area_right, area_bottom = 0, 0, 0, 0

--- Returns the point on the screen that a target ID hangs from: 10 units above the eyes of its
-- entity, and another 0.075 units higher for every unit of distance from the camera, so that
-- the text clears the head at any distance. The eye position is left as it is.
-- @param eye_position [Vector eye position of the entity]
-- @param origin [Vector position of the camera]
-- @return [Number screen x, Number screen y, Number distance from the camera to the eyes of
--   the entity]
function Flux.TargetID:get_position(eye_position, origin)
  local distance = eye_position:Distance(origin)

  lifted_position:Set(eye_position)
  lifted_position.z += 10 + distance * 0.075

  local screen = lifted_position:ToScreen()

  return screen.x, screen.y, distance
end

--- Records the area that the target ID of an entity takes on the screen in this frame, as
-- offsets from the point it hangs from. A drawer of a target ID calls it on every frame it
-- draws one.
-- @param entity [Entity the entity whose target ID it is]
-- @param left [Number offset of the left edge from the point]
-- @param top [Number offset of the top edge from the point]
-- @param right [Number offset of the right edge from the point]
-- @param bottom [Number offset of the bottom edge from the point]
function Flux.TargetID:set_area(entity, left, top, right, bottom)
  area_entity, area_frame = entity, FrameNumber()
  area_left, area_top, area_right, area_bottom = left, top, right, bottom
end

--- Returns the area that the target ID drawn in this frame or the one before takes on the
-- screen, placed around the point that its entity hangs it from in the view of this frame.
-- Placing it projects that point again, which allocates the eye position of the entity and the
-- result of one `ToScreen` on every call while a target ID is shown.
-- @param origin [Vector position of the camera in this frame, `EyePos()`]
-- @return [Number left, Number top, Number right, Number bottom, Entity the entity whose
--   target ID it is; nothing when no target ID is shown]
function Flux.TargetID:get_area(origin)
  if !area_frame or FrameNumber() - area_frame > 1 or !IsValid(area_entity) then return end

  local x, y = self:get_position(area_entity:EyePos(), origin)

  return x + area_left, y + area_top, x + area_right, y + area_bottom, area_entity
end
