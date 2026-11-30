--- Motion blur: the picture smears with the frames before it. A pass at order 400, after the
-- grade, drawn with the engine's `DrawMotionBlur`, which blends the picture with the engine's
-- accumulation of earlier frames; a shader would need a history target and a copy of the screen
-- every frame for the same picture, so it gains nothing.
--
-- The effect is allowed by the 'specter_motion_blur' config and turned on and scaled by the
-- 'motion_blur_effect' and 'motion_blur_effect_strength' settings. The player opts in: their
-- switch is off until they turn it on (`opt_in`), and while it is off no layer draws motion blur,
-- that of the low health effect included. Its parameter:
--
-- * 'motion_blur' ('max', 0, 0 to 1, scaled): how much of the frames before shows; nothing is
--   drawn below 0.01.

const math_max = math.max

EFFECT.config = 'specter_motion_blur'
EFFECT.setting = 'motion_blur_effect'
EFFECT.strength = 'motion_blur_effect_strength'
EFFECT.opt_in = true
EFFECT.settings_order = 450
EFFECT.order = 400
EFFECT.parameters = {
  motion_blur = { default = 0, min = 0, max = 1, combine = 'max', scaled = true }
}

--- Draws the motion blur with the engine's `DrawMotionBlur`.
-- @param values [Map final values]
function EFFECT:draw(values)
  local amount = values.motion_blur

  if amount <= 0.01 then return end

  DrawMotionBlur(math_max(1 - amount, 0.1), 1, 0)
end
