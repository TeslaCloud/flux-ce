--- Chromatic aberration: red and blue split apart toward the edges of the picture, none at the
-- center, as through a cheap lens; drawn by the grade. The effect is a gate with one parameter:
-- allowed by the 'specter_chromatic_aberration' config, turned on and scaled by the
-- 'chromatic_aberration_effect' and 'chromatic_aberration_effect_strength' settings.
--
-- * 'chromatic_aberration' ('max', 0, 0 to 20, scaled): how far red and blue split at the corners,
--   in pixels of a 1080p picture; 2 to 3 is a cheap lens.

EFFECT.config = 'specter_chromatic_aberration'
EFFECT.setting = 'chromatic_aberration_effect'
EFFECT.strength = 'chromatic_aberration_effect_strength'
EFFECT.settings_order = 200
EFFECT.parameters = {
  chromatic_aberration = { default = 0, min = 0, max = 20, combine = 'max', scaled = true }
}
