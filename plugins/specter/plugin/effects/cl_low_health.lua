--- The low health effect: as the local player loses health the colors drain and the picture
-- blurs with motion, and the screen is gray while they are dead; below a lower fraction of their
-- health the edges of the picture split into color fringes and turn red, a red that swells with
-- their heartbeat, and every hit raises both for a moment (`lib/cl_low_health.lua`). The `update`
-- of the effect follows the health of the player on the lazy tick with the 'low_health' layer
-- ('saturation' and 'motion_blur'; the 'motion_blur' effect draws the blur only while the player
-- has turned it on), which fades to each new level at `drain_speed` and goes away at once while
-- effects are not active, and starts and stops the edges. The effect is allowed by the
-- 'specter_low_health' config and turned on and scaled by the 'low_health_effect' and
-- 'low_health_effect_strength' settings, which take the edges with them. The fringes are the
-- 'chromatic_aberration' of the grade, so they also follow the switch and the strength of the
-- chromatic aberration and its 'specter_chromatic_aberration' config.
--
-- Its numbers in `Specter.defaults`:
--
-- * `drain_speed`: how much of the effect fades in or out in a second.
-- * `blur_health`: the fraction of health below which the motion blur starts.
-- * `motion_blur`: the motion blur of a player with no health left.
-- * `edge_health`: the fraction of health below which the edges turn red and split into fringes,
--   taken between 0.01 and 1; above it they are untouched.
-- * `edge_tint`: the 'edge_tint' of the swells with no health left; at 1 the edges are three
--   quarters of the way to the 'edge_tint_color' (see `effects/cl_grade.lua`).
-- * `edge_fringes`: the 'chromatic_aberration' with no health left, in pixels of a 1080p picture at
--   the corners.
-- * `edge_radius`: the 'chromatic_aberration_radius' of the fringes, which leaves the picture inside
--   it alone; from 0.48 up the middle third of the screen has no fringes.
-- * `pulse_depth`: how far the red falls between two swells, as a fraction of its level.
-- * `pulse_calm`: the seconds between two swells while no heartbeat is heard.
-- * `surge`: how many times their level a hit raises the 'edge_tint' and the fringes to, within
--   the ranges of the parameters; the red on screen rises less at the rim, where it saturates, and
--   spreads inward (see `lib/cl_low_health.lua`).
-- * `surge_time`: the seconds they take to settle back to their level after a hit.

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
  motion_blur = 0.6,
  edge_health = 0.4,
  edge_tint = 1,
  edge_fringes = 13,
  edge_radius = 0.5,
  pulse_depth = 0.5,
  pulse_calm = 1.25,
  surge = 3,
  surge_time = 0.8
}

--- Moves the 'low_health' layer toward the health of the local player. The layer fades to a new
-- level in the time `drain_speed` takes for the difference.
-- @param effect [Map the effect]
local function update_drain(effect)
  local level = 0

  if Specter:is_effect_enabled('low_health') and Specter:effects_active() then
    level = (1 - Specter:get_health_fraction()) * Specter:get_effect_strength('low_health')
  end

  local previous = effect.level

  if level == previous then return end

  effect.level = level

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

--- Moves the 'low_health' layer toward the health of the local player and starts or stops the
-- edges of the low health picture.
function EFFECT:update()
  update_drain(self)

  Specter:update_low_health()
end

--- Takes the 'low_health' layer and the edges of the low health picture away at once when an
-- error stops the effect.
function EFFECT:stop()
  self.level = nil

  Specter:remove_layer('low_health')
  Specter:stop_low_health(0)
end
