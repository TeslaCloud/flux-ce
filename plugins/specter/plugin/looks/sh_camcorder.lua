--- The picture of a home video camera of the analog age, recorded on tape and played back. To the
-- eye:
--
-- * A 4:3 picture between black sides, cut from the middle of the view at its scale, so the middle
--   of the screen and everything drawn after Specter stay where they are.
-- * Soft: far less horizontal detail than the game draws, and color with far less detail than that,
--   which bleeds sideways past the edges of things and sits a little to their right; bright parts
--   trail to the right.
-- * Scan lines of a whole number of screen rows each, the screen height over 480 rounded and at
--   least two (540 lines at 1080p, 480 at 1440p), in two interleaved fields; fine streaks of noise
--   crawl along them, a few short bright or dark dashes flash where the tape lost its signal, a
--   band of torn lines sits at the very bottom, and every twenty seconds or so a band of lines is
--   torn sideways and rolls through the picture.
-- * Warm color: warm highlights, yellow-green shadows and a warm cast over everything, colors a
--   little stronger than the game's, reds that bleed, blacks lifted to a dark gray, the tones a
--   little flat, and the highlights rolling off softly and glowing widely.
-- * An automatic exposure that steers every view into a narrow band, up to two stops either way,
--   passing its goal a little before it settles, and a slow automatic white balance that takes half
--   of the color cast of the view away over a few seconds after the light changes. On a map with
--   HDR lighting the exposure moves the exposure of the engine.
-- * A camera held in the hand: steps show a little more than with the headbob alone, the view
--   wanders slowly while standing still, and fast turns smear for a player who has the motion blur
--   on.
--
-- Parameters the look does not name stay neutral, and the parts of the tape it does not name keep
-- the defaults of `effects/cl_tape.lua`.

LOOK.tape = 1
LOOK.tape_frame = 1
LOOK.saturation = 1.15
LOOK.contrast = 0.92
LOOK.black_point = -0.07
LOOK.shoulder = 0.8
LOOK.shoulder_start = 0.7
LOOK.highlight_tint = Color(255, 232, 190)
LOOK.shadow_tint = Color(240, 255, 205)
LOOK.add_color = Color(8, 6, 0)
LOOK.chromatic_aberration = 1.5
LOOK.bloom = 0.7
LOOK.bloom_threshold = 0.75
LOOK.bloom_knee = 0.15
LOOK.bloom_radius = 28
LOOK.vignette = 0.15
LOOK.vignette_radius = 0.6
LOOK.adaptation = 1
LOOK.adaptation_dark = 0.38
LOOK.adaptation_bright = 0.46
LOOK.adaptation_brighten = 2
LOOK.adaptation_darken = 2
LOOK.adaptation_speed = 1.5
LOOK.adaptation_overshoot = 0.12
LOOK.adaptation_white_balance = 0.5
LOOK.headbob_steps = 1.3
LOOK.headbob_drift = 0.5
LOOK.motion_blur = 0.2
