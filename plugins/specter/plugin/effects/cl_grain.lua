--- Film grain: the fine, moving noise of a camera sensor, strongest in the shadows, and the
-- blotches of color noise of a small sensor in the dark. The effect draws nothing itself; it is the
-- gate of two parameters: allowed by the 'specter_grain' config, turned on and scaled by the
-- 'grain_effect' and 'grain_effect_strength' settings.
--
-- * 'grain' ('max', 0, 0 to 1, scaled): the grain of the grade, which draws it: one pixel of a
--   1080p picture, moving 24 times a second; 0.35 is a visible sensor noise, 1 heavy.
-- * 'color_noise' ('max', 0, 0 to 1, scaled): blotches of chroma noise about three pixels of a
--   1080p picture across, the same share of the picture from 720 lines up and two pixels of the
--   screen below 720 lines, changing 30 times a second, strongest in black and gone from a
--   perceptual luminance of 0.6 up, without changing the luminance; drawn by the 'compression'
--   effect (`effects/cl_compression.lua`, which has the details), so that it shows only while both
--   this effect and that one are allowed and on. 0.35 is a small sensor in a dark room.

EFFECT.config = 'specter_grain'
EFFECT.setting = 'grain_effect'
EFFECT.strength = 'grain_effect_strength'
EFFECT.settings_order = 100
EFFECT.parameters = {
  grain = { default = 0, min = 0, max = 1, combine = 'max', scaled = true },
  color_noise = { default = 0, min = 0, max = 1, combine = 'max', scaled = true }
}
