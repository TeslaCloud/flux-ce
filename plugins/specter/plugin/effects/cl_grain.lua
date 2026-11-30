--- Film grain: the fine, moving noise of a camera sensor, strongest in the shadows, drawn by the
-- grade. The effect is a gate with one parameter: allowed by the 'specter_grain' config, turned on
-- and scaled by the 'grain_effect' and 'grain_effect_strength' settings.
--
-- * 'grain' ('max', 0, 0 to 1, scaled): one pixel of a 1080p picture, moving 24 times a second;
--   0.35 is a visible sensor noise, 1 heavy.

EFFECT.config = 'specter_grain'
EFFECT.setting = 'grain_effect'
EFFECT.strength = 'grain_effect_strength'
EFFECT.settings_order = 100
EFFECT.parameters = {
  grain = { default = 0, min = 0, max = 1, combine = 'max', scaled = true }
}
