# Shadow

Shadow draws the primitives of the Flux user interface with pixel shaders: rounded boxes with
a radius per corner, borders, drop and inset shadows, glows, scanlines, blurred backgrounds,
lines, circles, rings, sectors, textured shapes and SVG images. It is a client-only package
with the global `Shadow`.

Colors come out exactly as stock draws of the same color and alpha do (`surface.DrawRect`,
`draw.RoundedBox`, `surface.DrawTexturedRect`): the materials write through the sRGB conversion
of the frame buffer, the shaders raise every color they are given to the power of 2.2
(`shaders/gamma.h`), the same conversion stock draws apply to the draw color, and textures are
read through the sRGB conversion. Translucent colors and antialiased edges therefore blend in
linear space, as stock draws do.

Coordinates are in the units of the current 2D context, exactly as for `surface.DrawRect`. A
`nil` color draws in the current surface draw color, and the surface alpha multiplier (which
`Panel:SetAlpha` sets) applies to everything. Draw functions allocate nothing beyond caches
they fill once (materials, the constants last sent to a material, SVG documents and their
rasters, the render target of a live blur table), with these exceptions:

- a box, circle or line with a `nil` color, a fill or a glow, and `blur`, `shadow`,
  `inset_shadow` or `glow` reads the draw color back first, which creates a color, so such
  shapes should pass a color;
- every quad of a line (the line itself and each of its shadow, inset shadow and glow) is drawn
  with `surface.DrawPoly`, which allocates 32 bytes inside the engine per call;
- without the shaders, a box with a `nil` color reads the draw color back, and lines, circles,
  rings and sectors are drawn with `surface.DrawPoly`;
- while the shaders are not mounted, the draw functions retry the mount at most once per
  second, and each attempt packs and writes the shader archive.

Option tables are read, never copied: build them once, at file level or on the panel, and
assign their fields before the draw, since a table built inside a paint function allocates
every frame.

When the shaders cannot be used (below DirectX 9, or before the shaders are mounted) boxes fall
back to `draw.RoundedBoxEx`, lines to plain polygons, circles to polygons, and shadows, glows,
scanlines, textures and blur are left out.

## API

```lua
-- A box; with no rounding and no options this is surface.SetDrawColor + surface.DrawRect.
Shadow.rounded_box(x, y, w, h, Color(30, 30, 30), 8)

-- The same with options: per-corner radii, a border, a drop shadow and a blurred background.
-- Shadows keep their own color: shadow.color and inset_shadow.color default to translucent
-- black, never to the fill color. shadow.blur and inset_shadow.blur are the width of the
-- falloff on either side of the edge of the shadow.
-- The table is built once at file level; the paint function only assigns the fields that change.
-- The blur is fully opaque under a fill; with fill = false the alpha of color is its opacity.
local card = {
  x = 0, y = 0, w = 0, h = 0, color = Color(20, 20, 20, 180), radius = 12, bl = 0, br = 0,
  border = 1, border_color = Color(255, 255, 255, 30),
  shadow = { x = 0, y = 4, blur = 16, spread = 0, color = Color(0, 0, 0, 160) },
  inset_shadow = { y = 2, blur = 6, color = Color(0, 0, 0, 120) },
  blur = 8
}

function PANEL:Paint(w, h)
  card.w, card.h = w, h
  Shadow.box(card)
end

-- A glow around the shape; glow.color defaults to the fill color, intensity multiplies its alpha.
Shadow.box({ x = x, y = y, w = w, h = h, color = accent_color, radius = 6,
  glow = { size = 8, color = accent_color, intensity = 1 } })

-- Scanlines over the fill and the border (not over shadows or glows): lines of scanlines.color
-- (default black) spacing units apart, scrolling down at speed units per second, blended in by
-- intensity times the alpha of the color. true takes the defaults.
Shadow.box({ x = x, y = y, w = w, h = h, color = color, radius = 4,
  scanlines = { spacing = 3, intensity = 0.35, speed = 20, color = Color(0, 0, 0) } })

-- A texture (ITexture, or an IMaterial standing for its $basetexture) stretched over the shape
-- (the box, the line along its length, the square around a circle) multiplies the fill color
-- and alpha: a white fill shows it as it is. The border keeps its color; shadows and glow ignore
-- it; scanlines go over it.
Shadow.box({ x = x, y = y, w = w, h = h, color = color_white, radius = 8, texture = material })
Shadow.circle({ x = x, y = y, radius = 24, color = color_white, texture = avatar_texture })

-- Live blur of what is behind the box at the time it is drawn, refreshed 8 times per second.
-- Keep the table alive (file level or on the panel); Shadow stores its render target on it.
local live_blur = { size = 6, live = true, fps = 8 }
Shadow.box({ x = x, y = y, w = w, h = h, radius = 8, blur = live_blur, fill = false })

-- How often the shared blur is refreshed (default 24, 0 for every frame).
Shadow.set_blur_fps(30)

-- A line between two pixel centers, as surface.DrawLine addresses them. Ends are square and
-- reach half the thickness past the points; radius = thickness / 2 makes them round. Takes
-- radius, border, border_color, fill, shadow, inset_shadow, glow, scanlines and texture.
Shadow.line(x1, y1, x2, y2, accent_color, 2, { radius = 1, glow = { size = 6, intensity = 0.5 } })

-- Circles, rings and sectors (percentages start at the top and go clockwise).
Shadow.draw_circle(x, y, 16, color_white)
Shadow.draw_circle_partial(75, x, y, 16, color_white)
Shadow.draw_circle_outline(x, y, 16, 2, color_white)
Shadow.draw_circle_outline_partial(75, x, y, 16, 2, color_white)
Shadow.circle({ x = x, y = y, radius = 16, thickness = 3, percentage = 40, start_angle = 90,
  color = color_white, scanlines = true })

-- SVG source text, or a file read once from the game file system.
Shadow.svg(source, { x = x, y = y, w = 32, color = color_white })
Shadow.svg_from_file('materials/flux/icon.svg', { x = x, y = y, w = 32, h = 32 })
```

## Shaders

The HLSL sources are in `shaders/` (`<name>_ps20b.hlsl`, `<name>_vs20.hlsl`, shader model 2;
`*.h` files are shared includes; `box_tex_ps20b.hlsl` and `circle_tex_ps20b.hlsl` compile the
box and circle shaders with `TEXTURED` defined, so untextured shapes keep their own shaders and
materials). `lib/cl_shaders.lua` is generated from them and carries every compiled shader as a
base64 `.vcs` file. When the client mounts them, `Shadow.mount` packs them into a GMA archive in
`data/shadow/` under names that carry a token that differs in every session: the Linux and
macOS clients precompile the shaders of the previous session at startup, before any Lua runs,
and a custom shader name in that list stays unusable for the whole session.

After changing a shader, rebuild with

```
python3 scripts/build.py
```

which needs `vkd3d-compiler` on `PATH` or Nix (`nix shell nixpkgs#vkd3d`).
`python3 scripts/build.py --check` exits with 1 when `lib/cl_shaders.lua` is out of date.
