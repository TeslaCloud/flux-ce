--- Sharpening: the fine detail of the picture stands out, as in the picture of a digital camera,
-- and a cheap one may oversharpen strong edges into halos. The effect draws nothing itself; it is
-- the gate of two parameters: allowed by the 'specter_sharpen' config, turned on and scaled by the
-- 'sharpen_effect' and 'sharpen_effect_strength' settings.
--
-- * 'sharpen' ('max', 0, 0 to 2, scaled): the sharpening of the grade, which draws it: its
--   strength, clamped to 0.03 of the perceptual range so that strong edges get no halos; 0.4 is
--   the crispness of a digital camera.
-- * 'sharpen_halo' ('max', 0, 0 to 2, scaled): the halos of an oversharpened picture along strong
--   edges, a bright fringe on their bright side and a dark one on their dark side, which 'sharpen'
--   leaves out; drawn by the 'compression' effect (`effects/cl_compression.lua`, which has the
--   details), so that they show only while both this effect and that one are allowed and on. 0.5 is
--   the picture of a cheap camera, 1.5 a very cheap one.

EFFECT.config = 'specter_sharpen'
EFFECT.setting = 'sharpen_effect'
EFFECT.strength = 'sharpen_effect_strength'
EFFECT.settings_order = 300
EFFECT.parameters = {
  sharpen = { default = 0, min = 0, max = 2, combine = 'max', scaled = true },
  sharpen_halo = { default = 0, min = 0, max = 2, combine = 'max', scaled = true }
}
