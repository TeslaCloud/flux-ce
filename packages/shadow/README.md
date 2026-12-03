# Shadow

Shadow draws the primitives of the Flux user interface with pixel shaders: boxes with a radius
per corner, lines, circles, rings, sectors and SVG images, with borders, drop and inset shadows,
glows, scanlines, textures and blurred backgrounds as options. A draw is one or a few engine
draws, cheaper than the stock rounded box; [Costs](#costs) lists what each one costs and the few
cases that allocate. It is a client-only package with the global `Shadow`. Plugins, projects and
other packages ship compiled shaders of their own through it and draw full-screen passes with it,
see [Shipping shaders](#shipping-shaders-from-a-plugin-or-a-project) and
[Full-screen passes](#full-screen-passes).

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

The reader takes the subset of SVG that icons and exported logos use (the file-level comment of
`lib/cl_svg_parser.lua` has every detail): the elements `svg`, `g`, `path`, `rect`, `circle`,
`ellipse`, `line`, `polyline` and `polygon`; `fill`, `stroke`, `stroke-width`, `opacity`,
`fill-opacity`, `stroke-opacity` and `fill-rule` from presentation attributes, style sheets and
the `style` attribute; `transform`; colors as `#rgb`, `#rrggbb`, `rgb()`, a few named colors and
`currentColor`, which is white so that `color` can replace it. The XML declaration, processing
instructions, comments and elements it does not draw (`metadata`, `defs` and the shapes in it)
are skipped.

Style sheets are the text of every `<style>` element of the document, wherever it is and in
document order, with CDATA sections and comments handled and quoted strings stepped over. A rule
applies through a selector that is a class (`.cls-1`), an id (`#logo`) or an element type
(`path`) with an ASCII name, alone or in a list (`.a, .b`); an element with several classes
(`class="a b"`) takes the rules of each. Precedence follows SVG: the `style` attribute beats the
style sheets, which beat presentation attributes such as `fill="#222"`; among rules an id beats a
class, which beats a type, and of equals the later rule wins; a property an element does not set
is inherited from its group. Skipped without an error, selector by selector and rule by rule:
combinators (`g > .a`, `g .a`), compound selectors (`path.a`), pseudo-classes, attribute
selectors, `*`, names with escapes or other than ASCII characters, at-rules with their blocks
(`@media`, `@import`, `@font-face`), declarations marked `!important`, values with anything
after their number and unit (`stroke-width: 5 foo`, also in presentation attributes) and
properties the reader does not take. The style sheets are read when the document is parsed to
fill a raster, never per draw, in time linear in their length.

Not supported: gradients and patterns (a `url(...)` paint counts as not set), `text`, `use`, clip
paths, masks, filters, `display` and `visibility`, the `color` property (`currentColor` stays
white), the values `inherit`, `initial` and `unset`, dashes, and group opacity as a layer: the
opacity of a group multiplies into each shape in it, so overlapping shapes of a translucent group
show through each other.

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

### Shadow.teslacloud_logo(x, y, size, color, background_color)

Draws the TeslaCloud logo into a square with Shadow's own shapes, without a raster: a rounded
box for the background, four circles for the bumps of the cloud and a box that fills the cloud
between and below them and gives it its flat bottom. The shapes are fractions of the side,
fitted to the logo's drawing, so the logo is sharp at any size. Six draws, 30 engine calls,
nothing allocated. The cloud is five overlapping shapes: a translucent cloud color, or the
surface alpha multiplier, shows where they overlap.

- `x`, `y`: Number, the top left corner of the square; `size`: Number, its side.
- `color`: Color of the cloud, nil for `Color(254, 254, 254)`.
- `background_color`: Color of the background, nil for `Color(34, 34, 34)`.

```lua
Shadow.teslacloud_logo(w * 0.5 - 64, h * 0.5 - 64, 128)
```

### Shadow.set_blur_fps(fps)

Sets how often the shared blur is refreshed at most, in refreshes per second; default 24, 0
for every frame.

### Shadow.mount()

Mounts every registered build of shaders that is not mounted yet (Shadow's own and those of
plugins, projects and packages, see [Shipping shaders](#shipping-shaders-from-a-plugin-or-a-project)),
each packed into a GMA archive of its own in `data/shadow/`, deletes the archives of earlier
sessions and returns whether Shadow's own shaders are available (`Shadow.available`). It runs
whenever an owner registers its shaders; after that, the draw functions of Shadow run it while
they have no materials (until Shadow's own shaders are available), and `Shadow.create_material`
and `Shadow.create_pass_material` run it while the build of the namespace they are asked for
waits to be mounted. An owner whose attempt failed is skipped for a second while the owners
after it are still tried. Once Shadow's own shaders are available its draws stop running it, so
the failed mount of an owner that registered later is retried by the material calls of that
owner. Below DirectX 9 nothing is attempted. Calling it from a hook is safe.

### Shadow.create_material(shader, parameters)

Finds or creates the `screenspace_general` material of a pixel shader, once per shader and
mounted build. The shader is named by its id: `'<name>'` for one of Shadow
(`shaders/<name>_ps20b.hlsl` of the package), `'<namespace>/<name>'` for one of another owner
(`'specter/grade'` is `shaders/grade_ps20b.hlsl` of the plugin `specter`). Returns the material
and, for a material without `$basetexture`, the texture coordinates `u0, v0, u1, v1` to pass to
`surface.DrawTexturedRectUV` so that the shader sees exactly 0 to 1 across the quad. Returns nil
while the shaders of the namespace are not mounted, and while its mounted build lacks the pixel
shader or the vertex shader: that is how the owner of shaders learns whether they are usable.
`parameters` adds material parameters; `$vertexshader` is given by the id of a vertex shader, in
the namespace of the pixel shader unless qualified, so any owner can use Shadow's `shape` vertex
shader (`'shadow/shape'` turns the vertex color linear for the pixel shader). A repeated call
builds no string and allocates nothing, whether it finds a material or none, except for the mount
attempt it makes while the build of the namespace waits: the first call with an id fills the
caches of the id, and a call while the build waits runs `Shadow.mount`.

There is one material per shader id and mounted build, found by the id, so `parameters` are fixed
by the first call: a later call returns the same material whatever it passes. A later call whose
parameters differ by key or value from those the material was made with is reported once per
shader id and difference with `ErrorNoHalt`, naming the differing keys with both values, and gets
the material as it is; it never raises. Nil and an empty table are equal, so a call without
parameters after one with some is a conflict, as is a call with some after one without. A call
with the same table as the last one checked compares one reference and allocates nothing. Keep
the parameters in a file-level table, and bind a texture that changes (a render target made
again after a change of resolution) with `material:SetTexture('$texture1', target)`.

```lua
const glass_parameters = { ['$vertexshader'] = 'shadow/shape' }

local glass = Shadow.create_material('specter/glass', glass_parameters)
```

The material uses the vertex transform and the vertex color, ignores the depth buffer, blends by
alpha and writes through the sRGB conversion of the frame buffer, as stock draws do; see
[Shaders](#shaders) for the color rules.

### Shadow.create_pass_material(shader, parameters)

Finds or creates the material of a full-screen pass, named as for `Shadow.create_material` and nil
under the same conditions. Its sampler 0 (`$basetexture`) is the screen effect texture unless
`parameters` names another texture, `$texture1` to `$texture3` are samplers 1 to 3, it is opaque (no
blending, no vertex color), ignores the depth buffer, writes no pixel, color or stencil, whose
output alpha is 0, and writes alpha only with `$writealpha` set to 1. As for
`Shadow.create_material`, there is one pass material per shader id and mounted build, its
`parameters` are fixed by the first call, and a later call whose parameters differ gets the same
material and is reported once with the differing keys. See
[Full-screen passes](#full-screen-passes).

```lua
const combine_parameters = { ['$texture1'] = 'color/white' }

local grade = Shadow.create_pass_material('specter/grade')
local combine = Shadow.create_pass_material('specter/combine', combine_parameters)
```

### Shadow.draw_pass(material, target)

Draws a pass material over the whole screen, or with `target` (an ITexture render target) over
the whole of that target, which it pushes and pops. It does not refresh the screen copy; a pixel
whose output alpha is 0 is not written, stencil included, and alpha is written only by a material
with `$writealpha` set to 1: see
[Full-screen passes](#full-screen-passes).

```lua
render.UpdateScreenEffectTexture()
Shadow.draw_pass(grade)
```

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
  to c14, four per register in order (the first four into c11); missing numbers are 0; skipped
  when they equal the last ones sent to the material. Works on every material Shadow makes.
- `Shadow.set_effect_constants(material, ...)`: up to 16 numbers into c15 to c18, the same way.
  Shadow's shapes use c15 and c16 for scanlines.
- `Shadow.linear_color(memo, color)`: the red, green and blue of a color turned linear for a
  shader constant; `memo` (an empty table per kind of color) keeps the last result, so an
  unchanged color costs no conversion.
- `Shadow.set_scanlines(material, scanlines, center_y, sin, cos)`: the `scanlines` option of a
  shape into c15 and c16, in the layout of `shaders/scanlines.h`.
- `Shadow.set_texture(material, texture)`: binds the `texture` option as `$texture1`; returns
  false for an IMaterial without a base texture.
- `Shadow.blur_target(target, reach)`: blurs a render target smoothly by a reach in texels of
  that target (spread times the square root of the passes), with the fewest passes, 2 to 24,
  that keep the spread at 3 texels or less; the blur and the SVG copies go through it. Call it
  while `target` is pushed with `render.PushRenderTarget`: the engine's blur leaves its target
  bound, and the pop puts back what was bound before.
- `Shadow.bind_blur(blur, alpha)`: binds the `blur` option, sets the draw color to white at
  `alpha` and returns the blur material, or nil while there is nothing to show. The caller puts
  the half size and the corner radii of the shape into c11 and c12 and draws a quad one unit
  larger than the shape on every side.
- `Shadow.register_shaders(namespace, build)`: registers the compiled shaders of an owner
  under its namespace and mounts them; what every generated `cl_shaders.lua` calls. A build
  whose hash is mounted already is not packed again. A namespace belongs to the file that
  registered it first, for the whole session; a registration of it from another file, and one
  whose namespace is not lowercase letters, digits and underscores starting with a letter, is
  reported once with `ErrorNoHalt` and ignored.
- `Shadow.differing_parameters(a, b)`: compares two sets of material parameters by key and
  value, nil being equal to an empty table, and describes where they differ, one
  `<key> = <value in a> / <value in b>` per key, sorted and joined by commas
  (`'$linearread_texture1 = 1 / nil'`); nil when they are equal. The material functions report
  conflicts with it.
- `Shadow.shader_name(shader, suffix)`: the mounted name of a compiled shader (suffix `ps20b`
  or `vs20`) for a material built by hand, nil while its namespace is not mounted or the
  shader does not exist.
- `Shadow.session_name(shader, suffix)`: the name of this session for anything that belongs to
  a shader, `<namespace>_<name>_<token>_<suffix>` with `0` for the token while the namespace is
  not mounted; render targets and materials of the SVG images are named with it.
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
| TeslaCloud logo | 30: two boxes and four circles, each resending its constants |

A box or line without border, scanlines and texture is drawn by a lean variant of the box
shader (16 instructions per pixel with four equal radii, 22 otherwise, against 64 for the full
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
- while Shadow's own shaders are not mounted, the draw functions run `Shadow.mount`, and while the
  build of a namespace waits, the material calls of that namespace run it too; each run tries
  every waiting owner that has not failed within the last second, and each attempt packs and
  writes the archive of that owner.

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
| `box_plain` | `box` with `PLAIN` | the same with different radii | 22 |
| `box` | | the fill with a border or scanlines | 64 |
| `box_tex` | `box` with `TEXTURED` | the same with a texture | 72 |
| `shadow` | | drop and inset shadows and glows of boxes, lines and full circles | 62 |
| `circle` | | circles, rings and sectors | 57 |
| `circle_tex` | `circle` with `TEXTURED` | the same with a texture | 67 |
| `circle_shadow` | `circle` with `SHADOW` | shadows and glows of rings and sectors | 93 |
| `blur`, `blur_vs20` | | the blurred background | 31, 18 |
| `svg` | | SVG images with their effects, four samples of the raster per pixel | 98 |
| `shape_vs20` | | the vertex shader of every shape: the vertex color turned linear | 26 |
| `copy` | | the full-screen pass that returns the texel it reads, the starting point of a pass | 4 |

Most boxes are plain, so a large panel costs a pixel shader of 16 instructions per pixel; a
border or scanlines switch the draw to the full shader without any extra engine call.
`lib/cl_shaders.lua` is generated from them, carries every compiled shader as a base64 `.vcs`
file and registers them under the namespace `shadow`. Every owner of shaders, Shadow included,
gets an archive of its own, `data/shadow/<namespace>_<token>.gma`, whose files are
`shaders/fxc/<namespace>_<name>_<token>_<suffix>.vcs`; the materials are named
`<namespace>_<name>_<token>`, pass materials `<namespace>_<name>_<token>_pass`. The token is the
time of the mount in seconds as eight hexadecimal digits, always later than the last token of
the session: the Linux and macOS clients precompile the shaders of the previous session at
startup, before any Lua runs, and a custom shader name in that list stays unusable for the whole
session, so no name may come back in a later session; and since every mount of the session has a
token of its own, names of two owners never collide. One archive per owner keeps a mounted build
untouched when another owner registers or changes its build, which a single shared archive could
only do by packing every owner again under a fresh token, invalidating every material. A build
whose hash is mounted already is not packed again, so a refresh of the code costs nothing; a
changed build (a shader rebuilt during the session) is mounted under a token of its own, while
the build mounted before keeps serving its owner until then. A material obtained before a
rebuilt build of its namespace was mounted keeps drawing the build it was made from, whose
archive stays mounted, until it is asked for again. A mount that fails deletes the
archive it wrote; after a successful one, every archive in `data/shadow/` that this session did
not mount is deleted.

After changing a shader, rebuild with

```
python3 scripts/build.py
```

which needs `vkd3d-compiler` on `PATH` or Nix (`nix shell nixpkgs#vkd3d`).
`python3 scripts/build.py --check` exits with 1 when `lib/cl_shaders.lua` is out of date and with
2 when a shader fails to build. The same script builds the shaders of any other owner, see below.

## Shipping shaders from a plugin or a project

Any plugin, project or package ships pixel and vertex shaders of its own with one build command;
the generated Lua file is the only line of Lua it needs. Shadow mounts them next to its own and
makes materials of them.

### Folder layout

| owner | sources | generated file | namespace |
|---|---|---|---|
| plugin | `plugins/<id>/shaders/` | `plugins/<id>/plugin/lib/cl_shaders.lua` | the plugin id |
| project | `<project>/shaders/` | `<project>/project/lib/cl_shaders.lua` | the project id (`<id>.txt` next to `<id>.yml`) |
| package | `packages/<id>/shaders/` | `packages/<id>/lib/cl_shaders.lua` | the package id |

`shaders/` sits next to `plugin/` (or `project/`), outside what Flux loads. It holds
`<name>_ps20b.hlsl` for a pixel shader and `<name>_vs20.hlsl` for a vertex shader, at its top
level, and any `*.h` (or other) files they include. The namespace is the id of its owner,
lowercase letters, digits and underscores starting with a letter, and has to be unique among the
packages, the plugins and the project: Shadow keeps a namespace for the file that registered it
first and ignores, with an error, a registration of it from any other file.

### Building

From the Flux checkout, for one of its plugins and for a project checked out next to it:

```
python3 packages/shadow/scripts/build.py plugins/specter
python3 packages/shadow/scripts/build.py ../hl2rp
python3 packages/shadow/scripts/build.py plugins/specter --check
```

From a project that has Flux in `packages/flux` (installed or linked), run from the project
checkout, for the project and for one of its plugins:

```
python3 packages/flux/packages/shadow/scripts/build.py .
python3 packages/flux/packages/shadow/scripts/build.py plugins/<id>
python3 packages/flux/packages/shadow/scripts/build.py . --check
```

The argument is the folder of the owner; the script tells a plugin (it has `plugin/`), a project
checkout (`project/`) and a package (`packagespec.lua`) apart. An owner with another layout gives
`--shaders <folder> --output <file> --namespace <id>`, which also override what the folder implies.
For every source it prints the name, the instruction count, the count of float constant registers
and the bytes, fails with exit code 2 on an error or on a shader beyond the limits of its profile
(see [Materials, constants and limits](#materials-constants-and-limits)), and self-tests the `.vcs`
file it wrote. Between compiling and counting it rewrites the bytecode to three rules of Direct3D 9
that the compiler does not follow (same section), so the counts include the few `mov` instructions
that this takes. `--check` writes nothing and exits with 1 when the generated file does not match
the sources: run it in a check before a release. The output depends on the sources and the layout of
the owner alone (its namespace and the path of the sources inside it, which the doc block of the
generated file names): the same sources give the same bytes on any machine, for the same owner
layout. Nothing is ever written into a source folder. Commit the generated file with the sources.

### Shared headers

A source can include the headers of Shadow's `shaders/` folder as if they were next to it:
`#include "gamma.h"` (`gamma_to_linear`, the conversion stock draws apply to their colors),
`"rounded_box.h"` (the signed distance to a rounded box) and `"scanlines.h"`. A file of the same
name in the owner's folder wins. The sources are compiled in a temporary folder that holds
Shadow's headers with the owner's folder copied over them.

### The one line of Lua

The generated `cl_shaders.lua` calls `Shadow.register_shaders(namespace, build)` itself. It lies
in the `lib/` folder of the plugin or project, which Flux includes on its own, and the `cl_` prefix
sends it to the clients and runs it there only; so nothing else is needed. A package, which
loads only the files its `packagespec.lua` lists, adds it to `s.cl_files`; it depends on `flux`,
so it loads after Shadow. On every refresh of
the code it registers again: an unchanged build costs nothing, and a rebuilt one is mounted under
fresh names while every other owner keeps its materials.

### Materials, constants and limits

`Shadow.create_material('<namespace>/<name>', parameters)` makes a material of a pixel shader
drawn like Shadow's shapes (vertex color, alpha blend), `Shadow.create_pass_material` one for a
full-screen pass. Both return nil until the namespace is mounted, so ask for the material where
it is drawn (finding it again is a few table lookups and allocates nothing) and draw nothing while
it is nil. Give it a parameter table kept at file level, never one built in the call: the
parameters are fixed by the first call for the shader id, once per mounted build, a later call
with other parameters is reported and gets the same material, and a table built in the call
allocates on every draw.

```lua
const lens_parameters = { ['$vertexshader'] = 'shadow/shape' }

function PANEL:Paint(w, h)
  local material, u0, v0, u1, v1 = Shadow.create_material('specter/lens', lens_parameters)

  if !material then return end

  surface.SetMaterial(material)
  surface.DrawTexturedRectUV(0, 0, w, h, u0, v0, u1, v1)
end
```

`$vertexshader` names a vertex shader of the same namespace by its name (`'warp'`) or of another
one by its id (`'shadow/shape'`).

The numbers a shader takes travel in the pixel shader constants c11 to c18, through the two
matrix parameters of `screenspace_general`:

| Lua | registers | HLSL |
|---|---|---|
| `Shadow.set_constants(material, ...)`, up to 16 numbers | c11 to c14 | `float4 tint : register(c11);` |
| `Shadow.set_effect_constants(material, ...)`, up to 16 numbers | c15 to c18 | `float4 lens : register(c15);` |

The numbers fill the registers in order, four per register (`x`, `y`, `z`, `w`); missing numbers
are 0, a created material starts with zeros in c15 to c18, and numbers equal to the last ones
sent to the material cost no engine call. Samplers are `register(s0)` for `$basetexture` and
`s1` to `s3` for `$texture1` to `$texture3`. A vertex shader receives the model, view and
projection matrix in c4 to c7, one register per output component (see
`shaders/shape_vs20.hlsl`). Colors given as constants should be linear: turn them with
`Shadow.linear_color(memo, color)` once per change, or send them as they are and convert them in
the shader with `gamma_to_linear`.

Only shader model 2 works: pixel shaders compile to ps_2_b and vertex shaders to vs_2_0
(shader model 3 breaks the GL translation of the Linux and macOS clients), with what that model
allows (no derivatives, no dynamic branching, loops unrolled). A pixel shader has at most 512
instructions and the float constant registers c0 to c31; a vertex shader at most 256 instructions
and c0 to c255; both have 16 integer and 16 boolean constant registers. The build script fails a
shader beyond them: it is not valid for its profile, which the runtime of Direct3D 9 checks when
it creates the shader, even where the GL translation accepts it.
The count it prints is the highest float register the shader uses plus 1. The compiler puts every
literal into a `def` register of its own next to the registers of the uniforms, and reuses one
only when an earlier `def` holds the same value in as many lanes, so a pixel shader with many
literals reaches c31 long before 512 instructions. A literal takes no register when a wider one of
the same value comes before it (`max(rgb, 0)` of three lanes, then `float2(x, 0)`), or when it is
a lane of a vector literal an earlier instruction reads whole (a `float4` multiplied into a local
whose spare lanes go unused); flipping a sign spares a negated literal (`0.5 - uv` next to `+ 0.5`).

Direct3D 9 checks three more rules when it creates a shader of these profiles, and vkd3d follows
none: an instruction reads one constant register only, however often (and likewise one input
register and one texture coordinate register), a texture read takes its coordinate register without
a swizzle, and a pixel shader writes its outputs with `mov` alone. A pixel shader that breaks one is
refused without any error: its material draws opaque white, or its first texture unchanged when it
has one (a full-screen pass then leaves the picture as it was), on Windows only, since the GL
translation of the Linux and macOS clients accepts it. The build script rewrites the compiled
bytecode to all three, so a shader source needs no care for them: a register read next to another of
its kind is copied into a temporary register once, at the start of the shader, the coordinates of a
texture read are moved into one where dropping the swizzle would change them, and an output that
anything but a `mov` computes goes through one. Each copy is one `mov`, counted among the
instructions the script prints; a shader that runs out of temporary registers (32 in a pixel shader,
12 in a vertex shader) fails the build. Bytecode from another compiler has to follow the rules by
itself.

The names of mounted shaders carry the namespace and a token of the session
(`specter_grade_656d1f0a_ps20b`), for the reasons in [Shaders](#shaders); Shadow is the only
code that knows that format, and `Shadow.shader_name` gives the name of a shader for a material
built by hand.

### A complete example

A plugin `sepia` that tones the screen. `plugins/sepia/shaders/sepia_ps20b.hlsl`:

```hlsl
// Tones the screen: the luminance of every pixel times a tint, mixed into the pixel by an
// amount.
// s0: the screen copy ($basetexture), linear
// c11: the tint, gamma encoded as the surface library takes colors (xyz), the amount (w)

#include "gamma.h"

sampler frame : register(s0);
float4 tint : register(c11);

struct PS_INPUT {
  float2 uv : TEXCOORD0;
};

float4 main(PS_INPUT i) : COLOR {
  float3 rgb = tex2D(frame, i.uv).rgb;
  float luminance = dot(rgb, float3(0.2126, 0.7152, 0.0722));
  float3 toned = luminance * gamma_to_linear(tint.rgb);

  return float4(lerp(rgb, toned, tint.w), 1);
}
```

Build it, which writes `plugins/sepia/plugin/lib/cl_shaders.lua` (16 instructions):

```
python3 packages/shadow/scripts/build.py plugins/sepia
```

The plugin needs its `plugins/sepia/plugin.yml`:

```yaml
name: Sepia
description: Tones the screen in sepia.
author: Your Name
```

its main file, `plugins/sepia/plugin/sh_plugin.lua`, which makes the global and includes the
hooks:

```lua
--- Sepia tones the picture of the world with a full-screen pass of its own shader.

PLUGIN:set_global('Sepia')

require_relative 'cl_hooks'
```

and the draw, in `plugins/sepia/plugin/cl_hooks.lua`:

```lua
--- Client-side hooks of the Sepia plugin: draws the sepia pass over the world.

const tint = Color(255, 220, 170)
const inverse_255 = 1 / 255

--- Tones the picture of the world before the HUD is drawn.
function Sepia:RenderScreenspaceEffects()
  local material = Shadow.create_pass_material('sepia/sepia')

  if !material then return end

  Shadow.set_constants(material, tint.r * inverse_255, tint.g * inverse_255, tint.b * inverse_255, 0.8)
  render.UpdateScreenEffectTexture()
  Shadow.draw_pass(material)
end
```

## Full-screen passes

A pass is a pixel shader run once for every pixel of the screen, or of a render target, reading a
picture of the screen: color grading, bloom, lens effects. `shaders/copy_ps20b.hlsl` is the
smallest one, a pass that returns the texel it reads; start a pass from it.

**The material.** `Shadow.create_pass_material(shader, parameters)` reads the screen effect texture
(`render.GetScreenEffectTexture()`) as sampler 0, unless `$basetexture` in `parameters` names
another texture, and takes up to three more textures as `$texture1` to `$texture3` (samplers 1 to
3). It is opaque: the output replaces the color of the pixel, and its alpha with `$writealpha` (see
Alpha below), without blending or vertex color; the depth buffer is ignored. `Shadow.set_constants`
and `Shadow.set_effect_constants` feed it, c11 to c18. Without `$vertexshader` the stock vertex
shader passes the texture coordinate of the quad in `TEXCOORD0`. There is one pass material per
shader id: its parameters are those of the first call, and a later call that asks for other ones
(none after some included) gets the same material and is reported once with the keys that differ, so
two passes that share a shader share their parameters too.

**Alpha.** Two rules of the engine's `screenspace_general` shader, which every pass material uses,
decide what a pass does with alpha:

1. A pixel whose output alpha is 0 is dropped, whatever `$alphatested` says: neither its color nor
   its stencil is written, and the pixel keeps what it held. An alpha of 1/255 and more is written.
2. A pass writes the alpha of its output into its target only when its `parameters` set
   `$writealpha` to 1 (`{ ['$writealpha'] = 1 }`, an integer, as for `$linearread_texture1`).
   Without it the target keeps the alpha it had, while rule 1 still looks at the output's alpha.

So:

- a pass that has to cover every pixel outputs an alpha that is never 0: 1, or the alpha it read
  raised to at least 1/255, as `copy` does; without `$writealpha` that alpha is not stored, it only
  keeps the pixel from being dropped;
- a pass that marks the stencil returns an alpha above 0 wherever it keeps a pixel, and discards
  the others with `clip`;
- a pass that keeps data in alpha sets `$writealpha` to 1 and stores it in an encoding that never
  stores 0 (1 minus a value that never reaches 1, or an offset), and a target that such a pass
  writes only in part is cleared to the encoding of its empty value, so that the texels written and
  those cleared read alike. Since there is one material per shader id, every call that may create
  it passes `$writealpha`.

**The copy.** The screen effect texture is a copy of the frame buffer, refreshed only by
`render.UpdateScreenEffectTexture()`, and never by Shadow: the caller decides. Refresh it before
the first pass that reads the screen, and again before a pass that has to see what an earlier
pass drew; two passes that read the same picture share one copy. Refresh it while no render
target is pushed.

**The draw.** `Shadow.draw_pass(material)` draws one quad over the whole screen with the texture
coordinates 0 to 1 across it: the pixel at x, y of a screen w by h pixels large reads the texture
at ((x + 0.5) / w, (y + 0.5) / h), the center of its own texel, so no half-texel correction is
needed (unlike `surface.DrawTexturedRectUV`, which shifts its coordinates by half a texel of the
texture bound; see [Shadow.create_material](#shadowcreate_materialshader-parameters)), and the
`copy` pass reproduces the colors of the screen exactly and leaves its alpha as it was. A neighbor
texel is one texel away: send `1 / ScrW(), 1 / ScrH()` as constants to step to it.

**Into a render target.** `Shadow.draw_pass(material, target)` pushes the target, draws the same
quad over the whole of it and pops it. The texture coordinates still run from 0 to 1 across the
target, so a target of another size than the texture scales the picture: the pixel at x, y reads
((x + 0.5) / w, (y + 0.5) / h) with w and h the size of the target. In a target half the screen
per side that point is the corner shared by the 2 by 2 texels the pixel covers, and one bilinear
read averages them all. In a target a quarter of the screen per side a pixel covers 4 by 4 texels
and one bilinear read there averages only the middle 2 by 2 of them; a bright pass that must not
miss small lights takes four reads, one texel from that point along each diagonal (send
`1 / ScrW(), 1 / ScrH()` as constants for the step), which together average all 16. The bright
pass of a bloom draws the screen copy into a quarter-size target, `Shadow.blur_target` blurs it,
and a last pass adds it to the screen. The engine's blur leaves its target bound, so the bright
pass and the blur happen while the target is pushed, and the pop puts the screen back for the last
pass:

```lua
const combine_parameters = { ['$texture1'] = 'color/white' }

local function draw_bloom(bloom_target)
  local bright = Shadow.create_pass_material('specter/bright')
  local combine = Shadow.create_pass_material('specter/combine', combine_parameters)

  if !bright or !combine then return end

  combine:SetTexture('$texture1', bloom_target)
  render.UpdateScreenEffectTexture()
  render.PushRenderTarget(bloom_target)
    Shadow.draw_pass(bright)
    Shadow.blur_target(bloom_target, 4)
  render.PopRenderTarget()
  Shadow.draw_pass(combine)
end
```

`combine` reads the screen copy as sampler 0 and the blurred target as sampler 1. Its parameter
table lives at file level, and the target is bound with `combine:SetTexture('$texture1',
bloom_target)` rather than named in the parameters: the parameters are read only when the
material is created, and the target changes when it is made again after a change of resolution.

**Color spaces.** Textures are read through the sRGB conversion, so the shader receives linear
values, and the output is written through it: a pass that returns what it reads leaves the
picture unchanged, and arithmetic happens in linear space, where light adds up. A pass that wants
the stored, gamma-encoded values sets `$linearread_basetexture` to 1 (and
`$linearread_texture1` to `$linearread_texture3` for the other samplers), which reads the values
as they are stored, and `$linearwrite` to 1, which writes its output as it is. Set both or
neither: one without the other shifts the picture by the power of 2.2. Grading curves, contrast
and film grain usually read as intended in gamma space; light, blur and bloom belong in linear
space.
