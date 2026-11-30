--- The low health effect: as the local player loses health the colors drain and the picture
-- blurs with motion, and the screen is gray while they are dead. The `update` of the effect
-- follows the health of the player on the lazy tick with the 'low_health' layer ('saturation'
-- and 'motion_blur'; the 'motion_blur' effect draws the blur only while the player has turned it
-- on), which fades to each new level at `drain_speed` and goes away at once while effects are not
-- active. The effect is allowed by the 'specter_low_health' config and turned on and scaled by the
-- 'low_health_effect' and 'low_health_effect_strength' settings.
--
-- Its numbers in `Specter.defaults`:
--
-- * `drain_speed`: how much of the effect fades in or out in a second.
-- * `blur_health`: the fraction of health below which the motion blur starts.
-- * `motion_blur`: the motion blur of a player with no health left.

local defaults = Specter.defaults
local layer_values = { saturation = 1, motion_blur = 0 }
local layer_options = { fade = 0 }

EFFECT.config = 'specter_low_health'
EFFECT.setting = 'low_health_effect'
EFFECT.strength = 'low_health_effect_strength'
EFFECT.settings_order = 500
EFFECT.defaults = {
  drain_speed = 1.5,
  blur_health = 0.75,
  motion_blur = 0.6
}

--- Moves the 'low_health' layer toward the health of the local player. The layer fades to a new
-- level in the time `drain_speed` takes for the difference.
function EFFECT:update()
  local level = 0

  if Specter:is_effect_enabled('low_health') and Specter:effects_active() then
    level = (1 - Specter:get_health_fraction()) * Specter:get_effect_strength('low_health')
  end

  local previous = self.level

  if level == previous then return end

  self.level = level

  if !Specter:effects_active() then
    Specter:remove_layer('low_health')

    return
  end

  local fade = math.abs(level - (previous or 0)) / math.max(defaults.drain_speed, 0.01)

  if level <= 0 then
    Specter:remove_layer('low_health', fade)

    return
  end

  local blur_health = math.Clamp(defaults.blur_health, 0.01, 1)

  layer_values.saturation = math.max(1 - level, 0)
  layer_values.motion_blur = math.Clamp((level - (1 - blur_health)) / blur_health, 0, 1) * defaults.motion_blur
  layer_options.fade = fade

  Specter:set_layer('low_health', layer_values, layer_options)
end
