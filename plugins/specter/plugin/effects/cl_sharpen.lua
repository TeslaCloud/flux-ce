--- Sharpening: the fine detail of the picture stands out, as in the picture of a digital camera;
-- drawn by the grade. The effect is a gate with one parameter: allowed by the 'specter_sharpen'
-- config, turned on and scaled by the 'sharpen_effect' and 'sharpen_effect_strength' settings.
--
-- * 'sharpen' ('max', 0, 0 to 2, scaled): the strength, clamped to 0.03 of the perceptual range
--   so that strong edges get no halos; 0.4 is the crispness of a digital camera.

EFFECT.config = 'specter_sharpen'
EFFECT.setting = 'sharpen_effect'
EFFECT.strength = 'sharpen_effect_strength'
EFFECT.settings_order = 300
EFFECT.parameters = {
  sharpen = { default = 0, min = 0, max = 2, combine = 'max', scaled = true }
}
