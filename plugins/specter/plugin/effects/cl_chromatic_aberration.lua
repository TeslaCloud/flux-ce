--- Chromatic aberration: red and blue split apart toward the edges of the picture, none at the
-- center, as through a cheap lens; drawn by the grade. The effect is a gate with two parameters:
-- allowed by the 'specter_chromatic_aberration' config, turned on and scaled by the
-- 'chromatic_aberration_effect' and 'chromatic_aberration_effect_strength' settings.
--
-- * 'chromatic_aberration' ('max', 0, 0 to 40, scaled): how far red and blue split at the corners,
--   in pixels of a 1080p picture; 2 to 3 is a cheap lens.
-- * 'chromatic_aberration_radius' ('mix', 0, 0 to 0.95, passive): where the split starts, as a
--   fraction of the way from the center to the middle of each side, on an ellipse of the shape of
--   the screen. At 0 the split grows in proportion to the distance from the center; above it, it
--   grows from 0 at the radius to the full split at the corners, the picture inside the radius is
--   left alone, and the grade draws with its edge variant. 0.5 keeps the middle third of the screen
--   clean. The radius is one for the aberration of every layer ('mix'): a layer of a higher
--   priority changes the clean area for all of them, and while the low health picture sets its
--   radius it takes the middle away from the aberration of the look and of every other layer.

EFFECT.config = 'specter_chromatic_aberration'
EFFECT.setting = 'chromatic_aberration_effect'
EFFECT.strength = 'chromatic_aberration_effect_strength'
EFFECT.settings_order = 200
EFFECT.parameters = {
  chromatic_aberration = { default = 0, min = 0, max = 40, combine = 'max', scaled = true },
  chromatic_aberration_radius = { default = 0, min = 0, max = 0.95, combine = 'mix', passive = true }
}
