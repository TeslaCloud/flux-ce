--- The TeslaCloud logo drawn with Shadow's own shapes, without a raster: a rounded box for the
-- background, four circles for the bumps of the cloud and a box that fills the cloud between
-- and below the circles and gives it its flat bottom. Six draws, every one of them antialiased
-- and placed at fractional positions, so the logo stays sharp at any size.
-- ```
-- Shadow.teslacloud_logo(x, y, 128)
-- ```
-- @module [Shadow]

const rounded_box = Shadow.rounded_box
const draw_circle = Shadow.draw_circle
const default_color = Color(254, 254, 254)
const default_background_color = Color(34, 34, 34)

--- The shapes of the logo in fractions of its side, measured from its top left corner, fitted
-- to the outline of the logo's drawing. `circles` are the four bumps of the cloud from left to
-- right, each the x and y of its center and its radius: the lower left one, the small upper
-- left one, the large one at the top and the right one; the lowest points of the first and the
-- last lie on the bottom of the cloud. `box` is the x, y, width and height of the box between
-- the lowest points of the outer circles and the bottom of the cloud, with its top edge inside
-- the circles, and a corner radius too small to show, which draws it through the shader,
-- antialiased at fractional positions, instead of `surface.DrawRect`. `rounding` is the corner
-- radius of the background, which fills the whole square.
const shapes = {
  rounding = 0.2291,
  circles = {
    { 0.3066, 0.5875, 0.0865 },
    { 0.4156, 0.4912, 0.0756 },
    { 0.5796, 0.4464, 0.1191 },
    { 0.6915, 0.5863, 0.0877 }
  },
  box = { 0.3066, 0.5141, 0.3849, 0.1599, 0.001 }
}

const circles = shapes.circles
const box = shapes.box

--- Draws the TeslaCloud logo into a square: a cloud of four circles and a box over a background
-- with rounded corners. Six draws, thirty engine calls, no allocation. The cloud is five
-- overlapping shapes, so a translucent cloud color, or the surface alpha multiplier, shows
-- where they overlap.
-- ```
-- Shadow.teslacloud_logo(w * 0.5 - 64, h * 0.5 - 64, 128)
-- ```
-- @param x [Number left edge of the square]
-- @param y [Number top edge of the square]
-- @param size [Number side of the square]
-- @param color=Color(254, 254, 254) [Color of the cloud]
-- @param background_color=Color(34, 34, 34) [Color of the background]
function Shadow.teslacloud_logo(x, y, size, color, background_color)
  color = color or default_color

  rounded_box(x, y, size, size, background_color or default_background_color, size * shapes.rounding)

  for i = 1, 4 do
    local circle = circles[i]

    draw_circle(x + circle[1] * size, y + circle[2] * size, circle[3] * size, color)
  end

  rounded_box(x + box[1] * size, y + box[2] * size, box[3] * size, box[4] * size, color, box[5] * size)
end
