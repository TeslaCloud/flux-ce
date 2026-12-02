--- The geometry of the lens distortion (`effects/cl_lens_distortion.lua`), and the function that
-- moves a position on the screen to where the distortion shows it, for labels.
--
-- **The lens.** The game draws a rectilinear picture: what lies at the field angle a from the axis
-- of the view is at a radius proportional to tan(a). A very wide lens spaces the field angles
-- almost evenly instead (the radius proportional to a), which squeezes the edges of the picture and
-- bows every straight line that does not pass through the center outward from it. The distortion
-- takes the corners of the screen to lie at the field angle b = sqrt(amount) radians (28.6 degrees
-- at an amount of 0.25, 40.5 at 0.5, 49.6 at 0.75, 57.3 at 1), whatever field of view the game
-- draws with, and the pixel at the radius n, in pixels over the half diagonal of the screen so that
-- the mapping is round at every aspect ratio, shows what the picture has at the field angle b * n:
-- at the radius tan(b * n) / tan(b) in the same units. The shader takes the tangent from its
-- Pade approximant x * (15 - x * x) / (15 - 6 * x * x), within 0.12 percent of it up to an angle
-- of 1, so that it reads the screen at the center plus its own offset from the center times
-- (a0 + a1 * q) / (1 + b1 * q) + d / n, with q = n * n, a1 = -a0 * b * b / 15 and b1 = -0.4 * b * b.
--
-- **The scale.** a0 is chosen so that the corners read the corners: their place is the only one a
-- radius can keep while every pixel reads inside the screen copy, since the read moves out faster
-- than the pixel toward the corners. That is the least magnification of the middle that fills the
-- screen, and the middle loses its finest detail to it: magnified tan(b) / b times (1.09 at an
-- amount of 0.25, 1.21 at 0.5, 1.36 at 0.75 and 1.56 at 1), the middle of a 1080p picture shows
-- the detail of 988, 894, 796 and 694 lines, read between texels by the bilinear filter, so it
-- looks that much softer; the corners are squeezed and keep theirs. The reads of the pixels at the
-- edges stay more than half a texel inside the screen copy.
--
-- **The center.** A screen of an even width or height has no pixel at its center but two or four
-- around it, half a pixel from it along each even side; magnified, they would read a little toward
-- the center and take some of their neighbors. The radial offset d adds a fixed fraction of a pixel
-- to every read (0.06 pixels at an amount of 0.25 up to 0.25 at 1), chosen with a0 so that these
-- pixels read their own texel, which keeps them as they are to the level, and the corners still
-- read the corners. On a screen of odd sizes the center pixel reads itself and d is 0.
--
-- **Labels.** What is drawn after Specter from a position in the world (`Vector:ToScreen` in the
-- HUD) is placed on the undistorted picture, so away from the center a label misses its target by
-- the distortion. At 1920 by 1080, in pixels, a label at:
--
-- | position              | 0.25 | 0.5  | 0.75  | 1     |
-- |-----------------------|------|------|-------|-------|
-- | halfway to the left   | 34.8 | 75.2 | 121.9 | 176.0 |
-- | middle of the left    | 18.9 | 37.1 | 54.4  | 70.5  |
-- | middle of the top     | 36.4 | 77.8 | 124.8 | 177.5 |
-- | halfway to a corner   | 36.6 | 78.1 | 124.9 | 177.3 |
-- | a corner              | 0    | 0    | 0     | 0     |
--
-- The target is shown further from the center than the label in every case (the middle of the left
-- and top sides off the screen), and the largest offsets, 37, 79, 125 and 178 pixels, lie about
-- halfway between the center and the sides. `Specter:distort_screen_position` moves a position to
-- where the distortion shows it.
-- @module [Specter]

if !Specter then
  PLUGIN:set_global('Specter')
end

const FrameNumber = FrameNumber
const math_sqrt = math.sqrt
const math_tan = math.tan
const math_atan = math.atan
const newton_steps = 3

--- The state of the lens distortion: the numbers `Specter:shape_lens` computes, and `drawn`, the
-- number of the frame in which its pass was last sent its constants, which the effect notes.
-- @warning [Internal]
local distortion = Specter.lens_distortion or {}

Specter.lens_distortion = distortion

--- Computes the geometry of the lens into `Specter.lens_distortion` for an amount of distortion
-- and a screen size: the center of the screen, its half diagonal, the field angle of the corners
-- and its tangent, the coefficients a0, a1 and b1 of the sampling and the radial offset d (see the
-- top of the file). Called by the `prepare` of the effect.
-- @warning [Internal]
-- @param amount [Number the 'lens_distortion' value, 0 to 1]
-- @param w [Number screen width]
-- @param h [Number screen height]
function Specter:shape_lens(amount, w, h)
  local radius = 0.5 * math_sqrt(w * w + h * h)
  local angle = math_sqrt(amount)
  local square = angle * angle
  local a1, b1 = -square / 15, -0.4 * square
  local near_x, near_y = w % 2 == 0 ? 0.25 : 0, h % 2 == 0 ? 0.25 : 0
  local near = math_sqrt(near_x + near_y) / radius
  local near_q = near * near
  local corner = (1 + a1) / (1 + b1)
  local inner = (1 + a1 * near_q) / (1 + b1 * near_q)
  local scale = (1 - near) / (corner - near * inner)

  distortion.center_x, distortion.center_y = 0.5 * w, 0.5 * h
  distortion.inverse_radius = 1 / radius
  distortion.angle = angle
  distortion.tangent = math_tan(angle)
  distortion.a0, distortion.a1, distortion.b1 = scale, scale * a1, b1
  distortion.offset = near * (1 - scale * inner)
end

--- Returns the radius at which the lens shows what lies at a radius of the undistorted picture,
-- both over the half diagonal, by Newton's method on the sampling of the shader from the radius of
-- the exact tangent: three steps, exact to well below a thousandth of a pixel up to five half
-- diagonals from the center.
-- @param reach [Number the radius in the undistorted picture minus the radial offset, above 0]
-- @return [Number]
local function solve_radius(reach)
  local a0, a1, b1 = distortion.a0, distortion.a1, distortion.b1
  local angle = distortion.angle
  local n = math_atan(reach * angle / a0) / angle

  for _ = 1, newton_steps do
    local q = n * n
    local below = 1 + b1 * q
    local miss = n * (a0 + a1 * q) / below - reach
    local slope = (a0 + (3 * a1 - a0 * b1) * q + a1 * b1 * q * q) / (below * below)

    n -= miss / slope
  end

  return n
end

--- Returns where the lens distortion shows a position on the screen, so that a label placed with
-- `Vector:ToScreen` sits on its target: the inverse of the sampling of the distortion pass, within
-- a thousandth of a pixel of the reads of its shader. Returns its arguments while the pass was not
-- drawn in this frame (its gate closed, its amount 0, its shader not mounted, the effect stopped by
-- an error), and for a position within the radial offset of the center. Allocates nothing; call it
-- after Specter has drawn the frame, from HUDPaint or later.
-- ```
-- function MyPlugin:HUDPaint()
--   local screen = self.target_position:ToScreen()
--
--   if !screen.visible then return end
--
--   local x, y = Specter:distort_screen_position(screen.x, screen.y)
--
--   draw.SimpleText(self.label, 'DermaDefault', x, y, color_white, TEXT_ALIGN_CENTER)
-- end
-- ```
-- @param x [Number horizontal position in pixels, as `Vector:ToScreen` gives it]
-- @param y [Number vertical position in pixels]
-- @return [Number x where the distortion shows it, Number y]
function Specter:distort_screen_position(x, y)
  if distortion.drawn != FrameNumber() then
    return x, y
  end

  local center_x, center_y = distortion.center_x, distortion.center_y
  local dx, dy = x - center_x, y - center_y
  local rho = math_sqrt(dx * dx + dy * dy) * distortion.inverse_radius
  local reach = rho - distortion.offset

  if reach <= 0 then
    return x, y
  end

  local scale = solve_radius(reach) / rho

  return center_x + dx * scale, center_y + dy * scale
end
