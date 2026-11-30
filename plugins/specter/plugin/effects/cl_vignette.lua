--- The vignette: the corners of the picture darken, round at every aspect ratio; drawn by the
-- grade. The effect is a gate with two parameters, allowed by the 'specter_vignette' config; it is
-- part of the server's look and the player has no switch for it.
--
-- * 'vignette' ('max', 0, 0 to 1): how dark the corners get; 1 is black corners, 0.2 subtle.
-- * 'vignette_radius' ('mix', 0.5, 0 to 0.95, passive): where the darkening starts, as a fraction
--   of the way from the center to a corner.

EFFECT.config = 'specter_vignette'
EFFECT.parameters = {
  vignette = { default = 0, min = 0, max = 1, combine = 'max' },
  vignette_radius = { default = 0.5, min = 0, max = 0.95, combine = 'mix', passive = true }
}
