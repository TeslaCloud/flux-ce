--- The picture of a small wide-angle camera worn on the chest. To the eye:
--
-- * A very wide lens: straight lines that do not pass through the middle bow outward, the edges are
--   squeezed and the middle is magnified 1.36 times, so it is a little softer; the corners lose much
--   of their light and round off into the dark rim of the image circle, their tips black on a 16:9
--   screen at the full strength of the lens (on a wider screen dark but not black), with a vignette
--   on top. The middle of the screen stays where it is; a label placed on the screen from a
--   position in the world misses its target by up to 125 pixels of a 1080p picture, about halfway
--   to the sides, unless it goes through `Specter:distort_screen_position`.
-- * A small sensor: the exposure is a little high, the contrast slightly raised and nothing rolls
--   the highlights off, so bright parts clip to white early and glow; the shadows are full of grain
--   and of blotches of color noise that change 30 times a second.
-- * An automatic exposure that steers every view to the same level, up to two and a half stops
--   either way: stepping from daylight into a dark place brightens the whole picture at a stop and
--   a half a second, a step of three stops within about three seconds, and the lights in it burn
--   out; stepping back into the light darkens it four times as fast, a step of three stops within
--   a second; either way it swings a fifth of its step past the goal and comes back. On a map with
--   HDR lighting it drives the exposure of the engine itself, frame by frame, the same way.
-- * Crisp, oversharpened detail with bright and dark halos along strong edges, color fringes that
--   grow toward the corners, and the slight blocks and banding of a low bit rate in dark flat areas.
-- * Pale, cool green color: two fifths of the saturation gone, cool green shadows and highlights and
--   a faint green-cyan cast.
-- * The camera moves with the body: every step sways the view two and a half times as much as the
--   headbob does, the view wanders a little while standing still, and fast turns smear for a
--   player who has the motion blur on.
--
-- Parameters the look does not name stay neutral.

LOOK.lens_distortion = 0.75
LOOK.lens_falloff = 0.5
LOOK.lens_circle = 0.45
LOOK.exposure = 0.4
LOOK.contrast = 1.1
LOOK.saturation = 0.6
LOOK.shadow_tint = Color(205, 240, 228)
LOOK.highlight_tint = Color(235, 255, 240)
LOOK.add_color = Color(0, 3, 2)
LOOK.sharpen = 0.5
LOOK.sharpen_halo = 0.6
LOOK.grain = 0.5
LOOK.color_noise = 0.7
LOOK.compression = 0.35
LOOK.chromatic_aberration = 4
LOOK.bloom = 0.6
LOOK.bloom_threshold = 0.8
LOOK.bloom_knee = 0.15
LOOK.bloom_radius = 20
LOOK.vignette = 0.25
LOOK.vignette_radius = 0.5
LOOK.adaptation = 1
LOOK.adaptation_dark = 0.4
LOOK.adaptation_bright = 0.4
LOOK.adaptation_brighten = 2.5
LOOK.adaptation_darken = 2.5
LOOK.adaptation_speed = 3
LOOK.adaptation_overshoot = 0.2
LOOK.adaptation_shoulder = 0
LOOK.headbob_steps = 2.5
LOOK.headbob_drift = 0.15
LOOK.motion_blur = 0.3
