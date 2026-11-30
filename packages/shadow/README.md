# Shadow

Shadow draws the primitives of the Flux user interface with pixel shaders: boxes with a radius
per corner, lines, circles, rings, sectors and SVG images, with borders, drop and inset shadows,
glows, scanlines, textures and blurred backgrounds as options. A draw is one or a few engine
draws, cheaper than the stock rounded box; [Costs](#costs) lists what each one costs and the few
cases that allocate. It is a client-only package with the global `Shadow`.

Two rules cover most of what there is to know:

- **Coordinates and colors behave like `surface.DrawRect`.** Positions and sizes are in the
  units of the current 2D context (panel-local inside `Paint`, screen pixels in HUD hooks, 3D2D
  units inside `cam.Start3D2D`). A color comes out exactly as a stock draw of the same color and
  alpha does, a `nil` color draws in the current surface draw color, and the surface alpha
  multiplier (which `Panel:SetAlpha` sets) fades everything.
- **Option tables are built once and mutated.** Shadow reads option tables on every draw and
  never copies them. Build them at file level or on the panel and assign the fields that change
  before the draw; a table or a `Color` built inside a paint function allocates every frame.

```lua
local card = {
  x = 0, y = 0, w = 0, h = 0, color = Color(20, 20, 20, 220), radius = 8,
  border = 1, border_color = Color(255, 255, 255, 20),
  shadow = { y = 4, blur = 12, color = Color(0, 0, 0, 140) }
}

function PANEL:Paint(w, h)
  card.w, card.h = w, h
  Shadow.box(card)
end
```

The examples below follow the same pattern: option tables and colors are file-level locals,
and only the draw call sits in the paint function.

## Functions

### Shadow.rounded_box(x, y, w, h, color, rounding, opts)

Draws a box with rounded corners. Radii are clamped to half of the smaller side. Without
rounding and without `opts` this is exactly `surface.SetDrawColor` and `surface.DrawRect`.

- `x`, `y`, `w`, `h`: Number, the box.
- `color`: Color of the fill, nil for the current surface draw color.
- `rounding`: Number, corner radius, default 0.
- `opts`: Map, any of the [options](#options) a box takes, or nil.

```lua
local panel_color = Color(40, 40, 40)
local framed = { border = 1, border_color = Color(255, 255, 255, 40) }

function PANEL:Paint(w, h)
  Shadow.rounded_box(0, 0, w, h, panel_color, 6, framed)
end
```

### Shadow.box(data)

The same box from one table: `x`, `y`, `w`, `h`, `color`, `radius` (default 0) and the
options, all read from `data`. The layers are drawn in the order blur, drop shadow, glow, fill
and border, inset shadow. See the opening example.

### Shadow.line(x1, y1, x2, y2, color, thickness, opts)

Draws a line between the centers of two pixels, as `surface.DrawLine` addresses them: a 1 unit
thick line from (10, 5) to (20, 5) covers the pixels 10 to 20 of row 5. The line is a box of
the length plus the thickness by the thickness, turned along the line, so it takes every box
option. Its ends are square and reach half the thickness past the points; `radius` rounds them,
and a radius of half the thickness gives round ends centered on the points. A line of no length
is a dot. Shadow offsets are along the screen axes, a texture runs along the length, and
scanlines stay horizontal on the screen.

- `x1`, `y1`, `x2`, `y2`: Number, the two points.
- `color`: Color, nil for the current surface draw color.
- `thickness`: Number, default 1.
- `opts`: Map, the options, with `radius` as the radius of the ends (at most half the thickness).

```lua
local hover_line = { radius = 1, glow = { size = 6, intensity = 0.5 } }

function ENT:DrawHover(x1, y1, x2, y2)
  Shadow.line(x1, y1, x2, y2, self.accent_color, 2, hover_line)
end
```

### Shadow.circle(data)

Draws a circle, a ring, a sector or a ring sector from one table.

- `x`, `y`: Number, the center; `radius`: Number, the outer radius.
- `thickness`: Number, width of a ring measured inwards from the radius; nil for a filled
  circle. A thickness of 0 or less draws nothing.
- `percentage`: Number, 0 to 100, the part of the circle drawn, default 100.
- `start_angle`: Number, degrees clockwise from the top where a partial shape starts, default 0.
  A partial shape goes clockwise from there and has flat, radial ends.
- `color`: Color, nil for the current surface draw color.
- The options. A full circle takes `fill`, `texture`, `scanlines`, `shadow`, `glow`, `border`,
  `inset_shadow` and `blur`; with `border`, `shadow`, `inset_shadow`, `glow` or `blur` it is
  drawn as a box of twice the radius with the radius as corner radius. Rings and sectors take
  `fill`, `texture`, `scanlines`, `shadow` and `glow`; their shadow and glow are a soft ring or
  sector. The [support table](#what-each-function-takes) has the details.

```lua
local progress_ring = { x = 0, y = 0, radius = 24, thickness = 4, percentage = 0,
  color = Color(80, 160, 255), glow = { size = 8 } }

function PANEL:Paint(w, h)
  progress_ring.x, progress_ring.y, progress_ring.percentage = w * 0.5, h * 0.5, self.progress * 100
  Shadow.circle(progress_ring)
end
```

### The positional circle functions

```lua
Shadow.draw_circle(x, y, radius, color, opts)
Shadow.draw_circle_partial(percentage, x, y, radius, color, opts)
Shadow.draw_circle_outline(x, y, radius, thickness, color, opts)
Shadow.draw_circle_outline_partial(percentage, x, y, radius, thickness, color, opts)
```

A filled circle, a filled sector, a ring (`thickness` default 1) and a ring sector. Partial
shapes always start at the top and go clockwise; `start_angle` exists only in `Shadow.circle`.
`opts` takes the options as the data table of `Shadow.circle` does, and the shape fields
(`thickness`, `percentage`, `start_angle`) in it are ignored: they are parameters here. Without
`opts` each of these functions is one engine draw.

```lua
local ring_glow = { glow = { size = 6 } }

function PANEL:Paint(w, h)
  Shadow.draw_circle_outline_partial(self.progress * 100, w * 0.5, h * 0.5, 24, 3, self.accent_color, ring_glow)
end
```

### Shadow.svg(source, opts) and Shadow.svg_from_file(path, opts)

Draws an SVG document from its source text, or from a file read once from the `GAME` file
system (a file that cannot be read draws nothing). `opts` holds `x`, `y` (default 0), `w`, `h`
(one of them may be left out; it then follows the aspect ratio of the view box), `color` (replaces
every fill and stroke color of the document, for monochrome icons; nil keeps the colors of the
document) and the options `shadow`, `glow` and `scanlines`.

The document is cached by its source text, rasterized at 4 texels per unit of its drawn size
and drawn as one textured quad, so passing the same string every frame is cheap. The shader
averages the raster over each pixel with four samples, which gives its edges 16 levels of
coverage. A draw reuses a raster of the same document that holds 2 to 4 texels per unit, so an
image whose size changes is rasterized again only when it leaves that range; an image that
keeps its size for 15 frames gets a raster of 4 texels per unit for it. A draw that needs a
raster queues it and draws nothing; the image appears from the next frame on. Sizes are taken
as pixels, also inside `cam.Start3D2D` or under a model matrix. Raster targets reach 2048
texels, so images larger than 512 units get fewer texels per unit, 2 at 1024 units, and softer
edges beyond that. Content outside of the view box is not drawn. Joins and caps of strokes are
always round and fills follow the even-odd rule.

Nothing is reclaimed below `Shadow.defaults.svg_rasters` rasters (256): every image gets a
raster of its own. From there a raster takes the slot of a raster drawn neither in this frame
nor in the one before: one that holds a target of the size if there is one, else the least
recently drawn. With all of them on the screen, further images are drawn through the overflow
path: filled into a shared target right before their quad, every frame, from a parse of the
document kept for them, slower (a few hundred engine calls for an icon) but identical, until a
raster can be had, which is tried every 4 frames; such an image keeps being drawn that way
until its raster is filled. An overflow draw leaves the stencil test, the scissor rectangle and
the blend override off and changes the stencil settings (reference value, compare function,
operations and masks): code that masks with the stencil sets its state again after
`Shadow.svg`. The engine never releases render targets, so their memory only grows during a
session, and a raster slot keeps every target it has held. A raster's target costs 4 bytes per
texel: 64 KB up to 32 units, 256 KB up to 64, 1 MB up to 128, 4 MB up to 256 and 16 MB above;
each blurred copy for a glow or a shadow (one per blur radius, up to 4 per raster) adds a
quarter of that. 256 icons of 32 units take 16 MB, 256 images of 128 units 256 MB, one image of
512 units 16 MB. Filling uses a scratch target with a depth and stencil buffer per size drawn,
and the overflow path a target per size, together at most about 70 MB. Keep the source text
static.

The effects of an image work differently from those of the other shapes:

- the shadow and the glow share one blurred copy of the coverage of the image, whose blur radius
  is the larger of `glow.size` and `shadow.blur`; their falloff is that blur of the outline, not
  the distance falloff of the other shapes, and `shadow.spread` does not apply;
- that blur reaches no further than about 10 units for an image whose side is a power of two in
  units and about 5 units for one just above (more for images above 512 units): a larger
  `glow.size` or `shadow.blur` blurs as much as that limit;
- effects reach at most half of the image beyond its edge: with the default blur of 8, a 16 unit
  icon is at that limit, and larger blurs are cut off on smaller images;
- the alpha of `color` fades the shadow and the glow together with the image;
- the shadow and the glow show through translucent parts of the image.

```lua
local icon = { x = 8, y = 8, w = 24, color = Color(255, 255, 255),
  glow = { size = 6, color = Color(255, 160, 40) } }

function PANEL:Paint(w, h)
  Shadow.svg_from_file('materials/my_addon/shield.svg', icon)
end
```

### Shadow.set_blur_fps(fps)

Sets how often the shared blur is refreshed at most, in refreshes per second; default 24, 0
for every frame.

### Shadow.mount()

Packs the compiled shaders into a GMA archive in `data/shadow/`, mounts it and returns whether
the shaders are available (`Shadow.available`). It runs when the package loads and again, at
most once per second, from the draw functions until it succeeds; below DirectX 9 it never
succeeds. Calling it from a hook is safe.

### Shadow.create_material(shader, parameters)

Finds or creates the `screenspace_general` material of a shader of the package
(`shaders/<shader>_ps20b.hlsl`), once per session. Returns the material and, for a material
without `$basetexture`, the texture coordinates `u0, v0, u1, v1` to pass to
`surface.DrawTexturedRectUV` so that the shader sees exactly 0 to 1 across the quad. Returns
nil while the shaders are unavailable. `parameters` adds material parameters; `$vertexshader`
is given by the name of `shaders/<name>_vs20.hlsl` (`'shape'` turns the vertex color linear for
the pixel shader).

### Shadow.defaults

The defaults of the options, one table that every draw function reads on every draw:
`shadow_x`, `shadow_y`, `shadow_spread` (0), `shadow_blur` (8), `shadow_color`
(`Color(0, 0, 0, 128)`), `glow_size` (8), `glow_intensity` (1), `scanlines_spacing` (3),
`scanlines_intensity` (0.35), `scanlines_speed` (20), `blur_size` (8) and `svg_rasters` (256,
how many SVG rasters exist before stale ones are reused, see
[Shadow.svg](#shadowsvgsource-opts-and-shadowsvg_from_filepath-opts); `lib/cl_svg.lua` sets it
and reads it whenever it makes a raster, not on every draw). Other code may assign its
fields to change a default for the whole interface, for example from a theme. The table stays
the same object, and a refresh of the package's code assigns every field again, which puts back
the values above.

```lua
Shadow.defaults.shadow_color = Color(0, 0, 0, 160)
```

### Internals

These are public so that the files of the package share them; other code may call them, but
their shape follows the shaders:

- `Shadow.set_constants(material, ...)`: up to 16 numbers into the pixel shader constants c11
  to c14, four per register; skipped when they equal the last ones sent to the material.
- `Shadow.set_effect_constants(material, ...)`: up to 8 numbers into c15 and c16, the same way.
- `Shadow.linear_color(memo, color)`: the red, green and blue of a color turned linear for a
  shader constant; `memo` (an empty table per kind of color) keeps the last result, so an
  unchanged color costs no conversion.
- `Shadow.set_scanlines(material, scanlines, center_y, sin, cos)`: the `scanlines` option of a
  shape into c15 and c16, in the layout of `shaders/scanlines.h`.
- `Shadow.set_texture(material, texture)`: binds the `texture` option as `$texture1`; returns
  false for an IMaterial without a base texture.
- `Shadow.blur_target(target, reach)`: blurs a render target smoothly by a reach in texels of
  that target (spread times the square root of the passes), with the fewest passes, 2 to 24,
  that keep the spread at 3 texels or less; the blur and the SVG copies go through it.
- `Shadow.bind_blur(blur, alpha)`: binds the `blur` option, sets the draw color to white at
  `alpha` and returns the blur material, or nil while there is nothing to show. The caller puts
  the half size and the corner radii of the shape into c11 and c12 and draws a quad one unit
  larger than the shape on every side.
- `Shadow.load_shaders(build)`: called by the generated `lib/cl_shaders.lua`.
- `Shadow.Svg.read_view_box(source)`: the view box of an SVG document (x, y, width, height).
- `Shadow.Svg.parse(source, tolerance)`: an SVG document read into flattened shapes, with
  `view_x`, `view_y`, `view_w`, `view_h` and `shapes`.

## Options

Every draw function takes the same option keys, with the same shapes and defaults wherever they
are accepted. Unknown keys and keys that do not apply are ignored. Sizes are in the units of the
current 2D context.

### color

Color. The fill color. It is a parameter of the positional functions and a field of the data
tables of `Shadow.box` and `Shadow.circle`. nil draws in the current surface draw color. For
an SVG image, `color` replaces every color of the document, and nil keeps them.

### fill

Boolean, default true. `false` draws no fill, only the border and the effects: a frame, a lone
shadow or glow, or a blurred background without a tint. Rings and sectors have no border.

```lua
local outline = { fill = false, border = 2, border_color = Color(80, 160, 255) }

Shadow.rounded_box(x, y, w, h, nil, 6, outline)
```

### radius, tl, tr, br, bl

Number, default 0. `radius` is the corner radius of a box (the `rounding` parameter of
`Shadow.rounded_box`) and the radius of the ends of a line. `tl`, `tr`, `br` and `bl` override
the radius of the top left, top right, bottom right and bottom left corner of a box. Radii are
clamped to half of the smaller side.

```lua
local tab = { x = 0, y = 0, w = 120, h = 32, color = Color(30, 30, 30), radius = 10, bl = 0, br = 0 }
```

### border, border_color

`border`: Number, default 0, the width of a border drawn inside the edge of the shape, in the
same draw as the fill. `border_color`: Color, required with `border`. On a rounded corner the
inner edge of the border has the radius of the corner minus the border width. A texture does not
reach the border. Boxes, lines and full circles take it.

```lua
local framed = { border = 1, border_color = Color(255, 255, 255, 30) }
```

### shadow

Map, a drop shadow drawn before the shape. For boxes, lines and circles it is drawn outside of
the shape only, so a translucent fill does not darken over its own shadow:

| field | type | default | meaning |
|---|---|---|---|
| `x`, `y` | Number | 0, 0 | offset of the shadow along the screen axes |
| `blur` | Number | 8 | width of the falloff on either side of the edge of the shadow shape |
| `spread` | Number | 0 | how far the shadow shape is grown before the falloff |
| `color` | Color | `Color(0, 0, 0, 128)` | color of the shadow; never the fill color |

The shadow shape is the shape grown by `spread` on every side (its rounded corners grow with
it) and moved by `x` and `y`. Its alpha is the alpha of `color` from `blur` inside the edge of
that shape and falls smoothly to zero at `blur` outside it. The shadow of a ring is a soft ring,
of a sector a soft sector. For an SVG image see [above](#shadowsvgsource-opts-and-shadowsvg_from_filepath-opts).

```lua
local raised = { shadow = { y = 4, blur = 12, spread = 0, color = Color(0, 0, 0, 160) } }
```

### inset_shadow

Map with the fields of `shadow` and the same defaults: a shadow inside the shape, drawn after
the fill. The shadow shape is the shape shrunk by `spread` and moved by `x` and `y`; what lies
inside the shape and outside of the shadow shape is shaded, falling off over `blur` on either
side of the edge of the shadow shape. Boxes, lines and full circles take it.

```lua
local sunken = { inset_shadow = { y = 2, blur = 6, color = Color(0, 0, 0, 120) } }
```

### glow

Map, a halo around the shape, drawn before the fill. For boxes, lines and circles it is drawn
outside of the shape only:

| field | type | default | meaning |
|---|---|---|---|
| `size` | Number | 8 | width of the halo: its falloff reaches `size` beyond the edge |
| `color` | Color | the fill color | color of the halo; nil `color` of the shape: the current draw color |
| `intensity` | Number | 1 | multiplies the alpha of the halo; above 1 it saturates sooner |

A glow is a shadow without offset and spread whose `blur` is `size`. For an SVG image the
default color is `color`, or white when the document keeps its colors, and `size` is the
radius of a blur of the outline of the image.

```lua
local highlighted = { glow = { size = 8, color = Color(80, 160, 255), intensity = 1.5 } }
```

### scanlines

`true` for the defaults, or a Map: horizontal lines over the fill and the border (not over
shadows or glows).

| field | type | default | meaning |
|---|---|---|---|
| `spacing` | Number | 3 | distance between two lines; each line is half of it wide, with soft edges |
| `intensity` | Number | 0.35 | how far the center of a line blends towards `color`, 0 to 1 |
| `speed` | Number | 20 | units per second the lines scroll down the screen; 0 stands still |
| `color` | Color | black | color of the lines; its alpha multiplies `intensity` |

The lines lie on one grid of the current 2D context, so neighboring shapes line up, and they
stay horizontal on a turned line. An odd spacing draws crisp one-pixel lines while they stand
still.

```lua
local terminal = { scanlines = { spacing = 3, intensity = 0.4, speed = 15, color = Color(0, 40, 60) } }
```

### texture

ITexture, or IMaterial standing for its `$basetexture`. The texture is stretched over the
bounds of the shape (0 to 1 across the box, along the length and across the thickness of a line,
over the square around a circle) and multiplies the fill color and alpha: a white fill shows the
texture as it is, a colored fill tints it. It is read through the sRGB conversion like a stock
textured draw. The border keeps its own color, shadows and glows ignore the texture, and
scanlines go over it. An IMaterial without a base texture draws untextured. Shapes with a
texture use materials of their own, so shapes without one cost nothing extra.

```lua
local avatar = { x = 0, y = 0, radius = 24, color = Color(255, 255, 255), texture = Material('my_addon/avatar.png') }
```

### blur

The screen behind the shape, blurred, drawn first and inside the shape only. Boxes, lines and
full circles take it.

- A Number is the `size` of the **shared blur**: one blurred copy of the screen at a quarter of
  its size, made from the world and whatever was drawn before the HUD, refreshed in
  `RenderScreenspaceEffects` only in frames after a shape asked for it, at most
  `Shadow.set_blur_fps` times per second, with the largest size asked for. The first frame a
  shape asks for it shows none. It costs one draw per shape. Interface drawn under the shape
  does not show through it.
- A Map `{ size = 8, live = false, fps = nil }`: without `live`, the shared blur of that size.
  With `live = true`, the **live blur**: when the shape is drawn, the frame buffer as it is at
  that moment, interface included, is copied, blurred into a render target of the table and
  shown; `fps` limits how often that copy is redone (nil or 0: on every draw), and the stored
  copy is shown in between. Shadow keeps its render target on the table (fields starting with
  `shadow_`), so the table has to live as long as the shape. Render targets come from a pool of
  16 that is reused in turn beyond that.

`size` is in screen pixels: a size blurs as much as a blur of the full-size screen with that
size and 8 passes does (12 is a strong blur, 6 a light one). The copy is blurred in as many
passes of `render.BlurRenderTarget` as it takes to keep its taps at most 3 texels apart, which
keeps the blur smooth: size 6 takes 2 passes, size 12 takes 8, and sizes above about 20 take the
maximum of 24 passes and blur no further. A larger size therefore costs more passes on every
refresh of the copy, while the draw of the shape itself costs the same. The blur is fully opaque under a fill, and with `fill = false` and a nil color; with `fill = false` and a
color, the alpha of `color` is its opacity, so a blurred background can fade in and out without
a tint over it.

```lua
local glass = { x = 0, y = 0, w = 0, h = 0, radius = 8, color = Color(20, 20, 20, 120),
  blur = { size = 6, live = true, fps = 10 } }
```

## What each function takes

| option | `box`, `rounded_box` | `line` | full circle | ring, sector | `svg` |
|---|---|---|---|---|---|
| `color` | yes | yes | yes | yes | yes (replaces the colors of the document) |
| `fill` | yes | yes | yes | yes | no |
| `radius`, `tl`, `tr`, `br`, `bl` | yes | `radius` only, for the ends | no | no | no |
| `border`, `border_color` | yes | yes | yes | no | no |
| `shadow` | yes | yes | yes | yes (soft ring or sector) | yes (`spread` ignored; `blur` blurs the outline) |
| `inset_shadow` | yes | yes | yes | no | no |
| `glow` | yes | yes | yes | yes | yes (`size` blurs the outline) |
| `scanlines` | yes | yes | yes | yes | yes |
| `texture` | yes | yes | yes | yes | no |
| `blur` | yes | yes | yes | no | no |

## Costs

Engine calls per draw, with the shaders available:

| draw | calls |
|---|---|
| box without rounding and options | 2: `SetDrawColor`, `DrawRect` (1 with a nil color) |
| rounded box | 3: `SetDrawColor`, `SetMaterial`, `DrawTexturedRectUV` |
| bordered rounded box | 4: the above and `GetAlphaMultiplier` |
| line | 3: `SetDrawColor`, `SetMaterial`, `DrawPoly` |
| circle, ring, sector | 3 |
| each shadow or glow | 3 more |
| inset shadow | 4 more (it sets the fill color back) |
| shared blur | 3 more |
| scanlines | 3 more (`RealTime` and the two calls of a constant change: the lines move every frame) |
| texture | none, 1 more when it differs from the last one drawn with |

A box or line without border, scanlines and texture is drawn by a lean variant of the box
shader (16 instructions per pixel with four equal radii, 21 otherwise, against 61 for the full
one, see [Shaders](#shaders)); the choice costs no engine call, and since every variant keeps
its own last constants, a box that switches between them resends nothing.

Geometry (half size, radii, border, sector, shadow) travels in shader constants that are only
sent when they change, at 2 more calls each time; a grid of equal shapes pays them once. A
shadow and a glow on the same shape share one material with different constants, so they send
them on every draw. A live blur adds a copy of the frame buffer and a blur of a quarter-size
render target whenever it is due. An SVG image costs one draw with its effects, once it is
rasterized.

Draw functions allocate nothing beyond caches they fill once (materials, the constants last
sent to a material, SVG documents and their rasters, the render target of a live blur table),
except:

- a shape with a nil `color`, a fill or a glow, and `blur`, `shadow`, `inset_shadow` or `glow`
  reads the draw color back first, which creates a color: pass a color with effects;
- `surface.DrawPoly` allocates 32 bytes inside the engine per call, and every quad of a line
  (the line and each of its blur, shadows and glow) is one;
- without the shaders, lines, circles, rings and sectors are drawn with `surface.DrawPoly` (up
  to 64 calls for a circle, 32 bytes each), and a box with a nil color reads the draw color
  back;
- while the shaders are not mounted, the draw functions retry the mount at most once per second,
  and each attempt packs and writes the shader archive.

Shadow itself avoids constructs that the client build turns into closures (a `c ? a : b` whose
first branch is not a literal, `?.` or `??` inside a call argument or a larger expression) in
its draw paths; code that calls Shadow every frame should do the same.

Without the shaders (below DirectX 9, or before the archive is mounted), boxes fall back to
`draw.RoundedBoxEx` (the outer box in the border color and the inner one in the fill color, the
largest radius on every rounded corner), lines to plain polygons, circles, rings and sectors to
polygons, SVG images to their raster without effects and with one sample per pixel, which
leaves their edges stepped (there `color` multiplies the colors of the document instead of
replacing them), and shadows, glows, scanlines, textures and blur are left out.

## Shaders

Colors come out exactly as stock draws of the same color and alpha do (`surface.DrawRect`,
`draw.RoundedBox`, `surface.DrawTexturedRect`): the materials write through the sRGB conversion
of the frame buffer, every color is raised to the power of 2.2 first (the same conversion stock
draws apply to the draw color: the vertex color once per vertex in `shaders/shape_vs20.hlsl`,
colors sent as constants once per change in Lua, both with the formula of `shaders/gamma.h`),
and textures are read through the sRGB conversion. Translucent colors and antialiased edges
therefore blend in linear space, as stock draws do.

The HLSL sources are in `shaders/` (`<name>_ps20b.hlsl`, `<name>_vs20.hlsl`, shader model 2;
`*.h` files are shared includes). Variants are one-line files that define a name and include a
source, and every variant has its own material (instruction counts as `scripts/build.py` prints
them):

| shader | from | draws | instructions |
|---|---|---|---|
| `box_round` | `box` with `PLAIN` and `ROUND` | the fill of a box or line without border, scanlines or texture whose four radii are equal | 16 |
| `box_plain` | `box` with `PLAIN` | the same with different radii | 21 |
| `box` | | the fill with a border or scanlines | 61 |
| `box_tex` | `box` with `TEXTURED` | the same with a texture | 69 |
| `shadow` | | drop and inset shadows and glows of boxes, lines and full circles | 60 |
| `circle` | | circles, rings and sectors | 53 |
| `circle_tex` | `circle` with `TEXTURED` | the same with a texture | 62 |
| `circle_shadow` | `circle` with `SHADOW` | shadows and glows of rings and sectors | 90 |
| `blur`, `blur_vs20` | | the blurred background | 29, 18 |
| `svg` | | SVG images with their effects, four samples of the raster per pixel | 92 |
| `shape_vs20` | | the vertex shader of every shape: the vertex color turned linear | 26 |

Most boxes are plain, so a large panel costs a pixel shader of 16 instructions per pixel; a
border or scanlines switch the draw to the full shader without any extra engine call.
`lib/cl_shaders.lua` is
generated from them and carries every compiled shader as a base64 `.vcs` file. When the client
mounts them, `Shadow.mount` packs them into a GMA archive in `data/shadow/` under names that
carry a token that differs in every session: the Linux and macOS clients precompile the shaders
of the previous session at startup, before any Lua runs, and a custom shader name in that list
stays unusable for the whole session.

After changing a shader, rebuild with

```
python3 scripts/build.py
```

which needs `vkd3d-compiler` on `PATH` or Nix (`nix shell nixpkgs#vkd3d`).
`python3 scripts/build.py --check` exits with 1 when `lib/cl_shaders.lua` is out of date.
