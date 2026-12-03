--- The realistic picture of a handheld camera, without any lens geometry: less saturated,
-- slightly crushed blacks, hot highlights rolled off by the shoulder, a cool green cast, mild
-- sharpening, sensor grain, color fringes at the edges, light bloom and a soft vignette, and an
-- exposure that follows the light a little, as that of such a camera does: up to a stop brighter
-- in a really dark place and half a stop darker in a view full of bright light. It is the base
-- the looks of a project start from.

LOOK.saturation = 0.78
LOOK.contrast = 1.06
LOOK.black_point = 0.03
LOOK.exposure = 0.25
LOOK.shoulder = 1
LOOK.shoulder_start = 0.6
LOOK.shadow_tint = Color(220, 240, 255)
LOOK.highlight_tint = Color(245, 255, 250)
LOOK.sharpen = 0.4
LOOK.grain = 0.35
LOOK.chromatic_aberration = 2.5
LOOK.bloom = 0.5
LOOK.adaptation = 1
LOOK.adaptation_brighten = 1
LOOK.adaptation_darken = 0.5
LOOK.vignette = 0.2
LOOK.vignette_radius = 0.55
