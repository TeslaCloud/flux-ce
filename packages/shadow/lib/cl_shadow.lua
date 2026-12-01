--- Shadow draws the primitives of the user interface with pixel shaders: rounded boxes with a
-- radius per corner, borders, drop and inset shadows, glows, scanlines and blurred backgrounds
-- (this file and `cl_blur.lua`), lines (this file), circles, rings and sectors (`cl_circle.lua`)
-- and SVG images (`cl_svg.lua`). Boxes, lines and circles also take a texture that multiplies
-- their fill. Coordinates are in the units of the current 2D context, as for
-- `surface.DrawRect`. Fill colors travel as the vertex color, so a `nil` color draws in the
-- current surface draw color and the surface alpha multiplier applies to everything. Geometry
-- travels in the pixel shader constants c11 to c14 and scanlines in c15 and c16, which
-- `Shadow.set_constants` and `Shadow.set_effect_constants` only send when they change, so a
-- grid of equal boxes costs three engine calls per box.
-- The compiled shaders travel inside `cl_shaders.lua`, which registers them under the namespace
-- `shadow`; plugins, schemas and other packages ship theirs the same way, built by
-- `scripts/build.py` into a `cl_shaders.lua` of their own that calls `Shadow.register_shaders`
-- under their own namespace. `Shadow.mount` packs every registered build into a GMA archive in
-- `data/shadow/` and mounts it, and `Shadow.create_material` and `Shadow.create_pass_material`
-- make materials of any namespace. `Shadow.available` is true once Shadow's own shaders are
-- mounted; until then, and below DirectX 9, boxes draw with `draw.RoundedBoxEx`, lines as plain
-- polygons, circles as polygons, and shadows, glows, scanlines, textures and blur are left out.
-- ```
-- Shadow.rounded_box(x, y, w, h, Color(30, 30, 30), 8)
-- Shadow.box({ x = x, y = y, w = w, h = h, radius = 8, border = 2, border_color = accent_color,
--   shadow = { y = 4, blur = 12, color = Color(0, 0, 0, 160) } })
-- Shadow.line(x1, y1, x2, y2, accent_color, 2, { radius = 1, glow = { size = 6 } })
-- ```
-- @module [Shadow]

mod 'Shadow'

const RealTime = RealTime
const math_min = math.min
const math_max = math.max
const math_sqrt = math.sqrt
const string_char = string.char
const surface_set_draw_color = surface.SetDrawColor
const surface_get_draw_color = surface.GetDrawColor
const surface_draw_rect = surface.DrawRect
const surface_set_material = surface.SetMaterial
const surface_draw_textured_rect_uv = surface.DrawTexturedRectUV
const surface_draw_poly = surface.DrawPoly
const surface_get_alpha_multiplier = surface.GetAlphaMultiplier
const render_set_material = render.SetMaterial
const render_draw_screen_quad = render.DrawScreenQuad
const render_push_render_target = render.PushRenderTarget
const render_pop_render_target = render.PopRenderTarget
const draw_rounded_box_ex = draw.RoundedBoxEx
const draw_no_texture = draw.NoTexture
const constants = Matrix()
const inverse_255 = 1 / 255
const uv_low = -1 / 62
const uv_high = 63 / 62
const poly = { { u = 0, v = 0 }, { u = 1, v = 0 }, { u = 1, v = 1 }, { u = 0, v = 1 } }
const no_parameters = {}
const shape_parameters = { ['$vertexshader'] = 'shape' }
const textured_parameters = { ['$vertexshader'] = 'shape', ['$texture1'] = 'color/white' }
const border_memo = {}
const scanlines_memo = {}
const resolved_textures = setmetatable({}, { __mode = 'k' })

--- The defaults of the options, one per option field, shared by every draw function (boxes,
-- lines, circles and SVG images), which read them on every draw:
-- `shadow_x`, `shadow_y` and `shadow_spread` 0, `shadow_blur` 8 and `shadow_color`
-- Color(0, 0, 0, 128), for `shadow` and `inset_shadow` alike; `glow_size` 8 and
-- `glow_intensity` 1; `scanlines_spacing` 3, `scanlines_intensity` 0.35 and `scanlines_speed`
-- 20; `blur_size` 8; `svg_rasters` 256, which `cl_svg.lua` sets and reads whenever it makes a
-- raster rather than on every draw. Other code may assign its fields to change a default for the
-- whole interface; the table stays the same object, and loading the package assigns every field
-- again, so a refresh of the code puts back the values above.
local defaults = Shadow.defaults or {}

defaults.shadow_x            = 0
defaults.shadow_y            = 0
defaults.shadow_blur         = 8
defaults.shadow_spread       = 0
defaults.shadow_color        = Color(0, 0, 0, 128)
defaults.glow_size           = 8
defaults.glow_intensity      = 1
defaults.scanlines_spacing   = 3
defaults.scanlines_intensity = 0.35
defaults.scanlines_speed     = 20
defaults.blur_size           = 8

Shadow.defaults = defaults

--- Internal state that lives as long as the materials do, across a refresh of the code: the
-- materials by name (`Shadow.materials`, each with the parameters it was made with), the last
-- numbers sent to c11 to c14 (`Shadow.constants_sent`) and to c15 to c18 (`Shadow.effects_sent`) of
-- each material, the texture bound as `$texture1` of each textured material
-- (`Shadow.bound_textures`), the owners of shaders by namespace (`Shadow.shader_owners`: the
-- namespace, the file that first registered it, the registered build, the hash, token and shader
-- list of the mounted build, the hash of a build that does not decode, the time of its next mount
-- attempt) and their namespaces in the order they registered (`Shadow.shader_owner_order`), the
-- archives mounted in this session (`Shadow.mounted_archives`), the problems reported about
-- registrations and material parameters (`Shadow.shader_reports`) and the time stamp in the token
-- of the last mount that succeeded (`Shadow.token_stamp`). A material has had scanlines when it has
-- an entry in `Shadow.effects_sent`.
local materials = Shadow.materials or {}
local sent = Shadow.constants_sent or {}
local effects_sent = Shadow.effects_sent or {}
local bound_textures = Shadow.bound_textures or {}
local owners = Shadow.shader_owners or {}
local owner_order = Shadow.shader_owner_order or {}
local mounted_archives = Shadow.mounted_archives or {}
local reports = Shadow.shader_reports or {}
local id_namespaces, id_names = {}, {}
local shader_keys = {}
local found_materials, found_passes = {}, {}
local below_directx9 = false
local box_material, plain_box_material, round_box_material, shadow_material, textured_box_material
local shape_x, shape_y, shape_w, shape_h = 0, 0, 0, 0
local shape_turned, shape_sin, shape_cos = false, 0, 1
local shape_tl, shape_tr, shape_br, shape_bl = 0, 0, 0, 0

Shadow.materials = materials
Shadow.constants_sent = sent
Shadow.effects_sent = effects_sent
Shadow.bound_textures = bound_textures
Shadow.shader_owners = owners
Shadow.shader_owner_order = owner_order
Shadow.mounted_archives = mounted_archives
Shadow.shader_reports = reports
Shadow.available = Shadow.available or false

local function uint32(n)
  return string_char(n & 0xFF, (n >> 8) & 0xFF, (n >> 16) & 0xFF, (n >> 24) & 0xFF)
end

--- Joins the parts of a name that is unique to the session: `<namespace>_<name>_<token>`, then
-- `_<suffix>` when there is one. The one place that knows the format.
-- @param namespace [String]
-- @param name [String]
-- @param token [String]
-- @param suffix=nil [String]
-- @return [String]
local function join(namespace, name, token, suffix)
  local joined = namespace..'_'..name..'_'..token

  if suffix then
    joined ..= '_'..suffix
  end

  return joined
end

--- Splits a shader id into its namespace and its name: `'specter/grade'` into `specter` and
-- `grade`, while an id without a namespace (`'blur'`) belongs to `namespace`. An id is split once
-- and remembered, so a repeated id costs two lookups.
-- @param id [String]
-- @param namespace [String the namespace of an id without one]
-- @return [String namespace, String name]
local function split_id(id, namespace)
  if id_namespaces[id] == nil then
    local prefix, name = id:match('^([%w_]+)/([%w_]+)$')

    id_namespaces[id] = prefix or false
    id_names[id] = name or id
  end

  return id_namespaces[id] or namespace, id_names[id]
end

--- The key of a compiled shader in a build, `<name>_<suffix>`, joined once per name and suffix and
-- remembered, so a repeated lookup builds no string.
-- @param name [String]
-- @param suffix [String `ps20b` or `vs20`]
-- @return [String]
local function shader_key(name, suffix)
  local keys = shader_keys[suffix]

  if !keys then
    keys = {}
    shader_keys[suffix] = keys
  end

  local key = keys[name]

  if !key then
    key = name..'_'..suffix
    keys[name] = key
  end

  return key
end

--- Whether the mounted build of an owner has a compiled shader.
-- @param owner [Map an entry of `Shadow.shader_owners`, or nil]
-- @param name [String]
-- @param suffix [String `ps20b` or `vs20`]
-- @return [Boolean]
local function has_shader(owner, name, suffix)
  local shaders = owner and owner.shaders

  return shaders != nil and shaders[shader_key(name, suffix)] != nil
end

--- Reports a problem with a registration of shaders or with the parameters of a material through
-- `ErrorNoHalt`, once per message for the session.
-- @param message [String]
local function report(message)
  if reports[message] then return end

  reports[message] = true
  ErrorNoHalt('[Shadow] '..message..'\n')
end

--- Packs the compiled shaders of an owner into a GMA archive, each named
-- `shaders/fxc/<namespace>_<name>_<token>_<suffix>.vcs`.
-- @param namespace [String]
-- @param shaders [Map key `<name>_<suffix>` to String the .vcs file as base64]
-- @param token [String]
-- @return [String the archive, nil if a file does not decode]
local function pack_archive(namespace, shaders, token)
  local keys = {}

  for key in pairs(shaders) do
    keys[#keys + 1] = key
  end

  table.sort(keys)

  local head = { 'GMAD\3', string.rep('\0', 17), namespace..'\0Shadow shaders\0Flux\0', uint32(1) }
  local contents = {}

  for index, key in ipairs(keys) do
    local name, suffix = key:match('^(.+)_(%w+)$')
    local data = util.Base64Decode((shaders[key]:gsub('%s', '')))

    if !data then return end

    head[#head + 1] = uint32(index)..'shaders/fxc/'..join(namespace, name, token, suffix)..'.vcs\0'..
      uint32(#data)..'\0\0\0\0'..uint32(tonumber(util.CRC(data)))
    contents[index] = data
  end

  head[#head + 1] = uint32(0)

  local body = table.concat(head)..table.concat(contents)

  return body..uint32(tonumber(util.CRC(body)))
end

--- Whether the registered build of an owner waits to be mounted: it differs from the mounted one
-- and decodes.
-- @param owner [Map an entry of `Shadow.shader_owners`]
-- @return [Boolean]
local function is_pending(owner)
  local hash = owner.build.hash

  return owner.hash != hash and owner.broken != hash
end

--- Packs the registered build of an owner into an archive of its own,
-- `data/shadow/<namespace>_<token>.gma`, and mounts it. The token is the time of the attempt in
-- seconds, as eight hexadecimal digits, and always later than the token of the last mount of the
-- session that succeeded, so names of two mounts never collide, whatever their namespaces, and a
-- token runs ahead of the clock by at most the number of mounts that succeeded. A failed attempt
-- deletes the archive it wrote and, since none of its names was loaded, leaves its token to the
-- next attempt. A build that does not decode is reported once and never packed again.
-- @param owner [Map an entry of `Shadow.shader_owners`]
-- @return [Boolean true once mounted, false when the attempt failed; nil when the build does not
--   decode]
local function mount_owner(owner)
  local namespace, build = owner.namespace, owner.build
  local stamp = math_max(os.time(), (Shadow.token_stamp or 0) + 1)
  local token = string.format('%08x', stamp)
  local archive = pack_archive(namespace, build.shaders, token)

  if !archive then
    owner.broken = build.hash
    ErrorNoHalt('[Shadow] The compiled shaders of '..namespace..' do not decode; rebuild them\n')

    return
  end

  local filename = 'shadow/'..namespace..'_'..token..'.gma'

  file.CreateDir('shadow')
  file.Write(filename, archive)

  if file.Size(filename, 'DATA') != #archive or !game.MountGMA('data/'..filename) then
    file.Delete(filename)

    return false
  end

  Shadow.token_stamp = stamp
  mounted_archives[filename] = true
  owner.hash, owner.token, owner.shaders = build.hash, token, build.shaders

  return true
end

--- Deletes every archive in `data/shadow/` that this session did not mount: those of earlier
-- sessions.
local function delete_stale_archives()
  for _, name in ipairs(file.Find('shadow/*.gma', 'DATA')) do
    local filename = 'shadow/'..name

    if !mounted_archives[filename] then
      file.Delete(filename)
    end
  end
end

--- Mounts every registered build that is not mounted yet, one archive per owner, in the order the
-- owners registered, then deletes the archives of earlier sessions. An owner whose build is
-- mounted costs nothing, and a refresh that registers the same build again packs nothing. A
-- changed build of an owner is mounted under a token of its own, so the names, and with them the
-- materials, of every other owner stay as they are; until it is mounted, the build mounted before
-- keeps serving the owner. An owner whose attempt failed is skipped for a second while the run
-- goes on with the next owner, so an owner that keeps failing delays no other. Below DirectX 9
-- nothing is ever attempted.
-- Retries come from the calls that run this: a registration, the draw functions of Shadow while
-- they have no materials (until Shadow's own shaders are available), and `Shadow.create_material`
-- and `Shadow.create_pass_material` for a namespace whose build waits. Once Shadow's own shaders
-- are available its draws stop calling this, so the failed mount of an owner that registered later
-- is retried by the material calls of that owner.
-- The Linux and macOS clients precompile, at startup and before any Lua runs, the shaders the
-- previous session used (listed in `glshaders.cfg`); a custom shader whose name is in that list
-- fails to load and stays unusable for the whole session. Mounted shader and material names
-- therefore carry the token of their mount, which no earlier session used.
-- @return [Boolean whether Shadow's own shaders are available (`Shadow.available`)]
function Shadow.mount()
  local now, mounted = RealTime(), false

  for i = 1, #owner_order do
    local owner = owners[owner_order[i]]

    if is_pending(owner) and now >= owner.next_mount then
      if below_directx9 or render.GetDXLevel() < 90 then
        below_directx9 = true
        break
      end

      local result = mount_owner(owner)

      if result == false then
        owner.next_mount = now + 1
      elseif result then
        mounted = true
      end
    end
  end

  if mounted then
    delete_stale_archives()
  end

  local own = owners.shadow

  if own and own.token then
    Shadow.available = true
  end

  return Shadow.available
end

--- Registers the compiled shaders of an owner under its namespace and mounts them. The
-- `cl_shaders.lua` that `scripts/build.py` generates for an owner calls it when it loads, and
-- again on every refresh of the code; a build whose hash is mounted already is not packed again.
-- A namespace belongs to the file that registered it first, for the whole session: a registration
-- of it from another file, and one whose namespace is not lowercase letters, digits and
-- underscores starting with a letter, is reported once with `ErrorNoHalt` and ignored.
-- @warning [Internal]
-- @param namespace [String the namespace of the owner: the id of its plugin, schema or package,
--   unique among all of them]
-- @param build [Map with the fields hash (String) and shaders (Map key `<name>_<suffix>` to
--   String the .vcs file as base64)]
function Shadow.register_shaders(namespace, build)
  local source = (debug.getinfo(2, 'S').source:gsub('^@', ''))

  if !isstring(namespace) or !namespace:match('^[a-z][a-z0-9_]*$') then
    report('The shaders of '..source..' are ignored: their namespace '..tostring(namespace)..
      ' is not lowercase letters, digits and underscores starting with a letter')

    return
  end

  local owner = owners[namespace]

  if !owner then
    owner = { namespace = namespace, source = source, next_mount = 0 }
    owners[namespace] = owner
    owner_order[#owner_order + 1] = namespace
  elseif owner.source != source then
    report('The shaders of '..source..' are ignored: their namespace '..namespace..' belongs to '..owner.source)

    return
  end

  owner.build = build
  Shadow.mount()
end

--- The name a shader, material or render target of an owner carries in this session:
-- `<namespace>_<name>_<token>_<suffix>` with the token of the build of the namespace that is
-- mounted, or `0` while none is. Names of render targets and materials that belong to a shader
-- go through it, so that they change with the shaders.
-- ```
-- Shadow.session_name('svg', 'overflow_256') -- 'shadow_svg_656d1f0a_overflow_256'
-- ```
-- @warning [Internal]
-- @param shader [String a shader id: `<name>` for Shadow's own, `<namespace>/<name>` for another
--   owner's]
-- @param suffix=nil [String]
-- @return [String]
function Shadow.session_name(shader, suffix)
  local namespace, name = split_id(shader, 'shadow')
  local owner = owners[namespace]

  return join(namespace, name, owner and owner.token or '0', suffix)
end

--- The mounted name of a compiled shader of a namespace, nil while the namespace has no mounted
-- build or its mounted build lacks the shader.
-- @param namespace [String]
-- @param name [String]
-- @param suffix [String `ps20b` or `vs20`]
-- @return [String]
local function mounted_name(namespace, name, suffix)
  local owner = owners[namespace]

  if !has_shader(owner, name, suffix) then return end

  return join(namespace, name, owner.token, suffix)
end

--- The mounted name of a compiled shader, for a material built by hand: the value of
-- `$pixshader` (suffix `ps20b`) or `$vertexshader` (suffix `vs20`).
-- ```
-- Shadow.shader_name('shape', 'vs20') -- 'shadow_shape_656d1f0a_vs20'
-- ```
-- @warning [Internal]
-- @param shader [String a shader id: `<name>` for Shadow's own, `<namespace>/<name>` for another
--   owner's]
-- @param suffix [String `ps20b` or `vs20`]
-- @return [String the name, nil while the namespace has no mounted build or its build lacks the
--   shader]
function Shadow.shader_name(shader, suffix)
  local namespace, name = split_id(shader, 'shadow')

  return mounted_name(namespace, name, suffix)
end

--- Creates the material of a pixel shader. A pass material reads the screen effect texture as
-- `$basetexture` and draws opaque; any other material uses the vertex color and blends by alpha.
-- @param key [String name of the material]
-- @param pixel_shader [String mounted name of the pixel shader]
-- @param vertex_shader [String mounted name of the vertex shader, nil for the stock one]
-- @param parameters [Map extra material parameters, or nil]
-- @param pass [Boolean whether to create a pass material]
-- @return [List<Any> the material followed by the texture coordinates of a material without
--   `$basetexture`]
local function new_material(key, pixel_shader, vertex_shader, parameters, pass)
  local values

  if pass then
    values = {
      ['$pixshader']       = pixel_shader,
      ['$basetexture']     = render.GetScreenEffectTexture():GetName(),
      ['$vertextransform'] = 1,
      ['$ignorez']         = 1
    }
  else
    values = {
      ['$pixshader']       = pixel_shader,
      ['$vertextransform'] = 1,
      ['$vertexcolor']     = 1,
      ['$ignorez']         = 1,
      ['$alpha_blend']     = 1
    }
  end

  if parameters then
    for key_name, value in pairs(parameters) do
      values[key_name] = value
    end
  end

  values['$vertexshader'] = vertex_shader

  local material = CreateMaterial(key, 'screenspace_general', values)

  constants:SetUnpacked(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  material:SetMatrix('$invviewprojmat', constants)

  return values['$basetexture'] ? { material } : { material, uv_low, uv_low, uv_high, uv_high }
end

local function describe_value(value)
  return isstring(value) ? "'"..value.."'" : tostring(value)
end

--- Compares two sets of material parameters by key and value, nil being equal to an empty table,
-- and describes where they differ: one `<key> = <value in a> / <value in b>` per differing key,
-- sorted and joined by commas, with strings quoted and a missing key as nil.
-- ```
-- Shadow.differing_parameters({ ['$linearread_texture1'] = 1 }) -- '$linearread_texture1 = 1 / nil'
-- Shadow.differing_parameters({}, nil) -- nil
-- ```
-- @param a [Map/Nil material parameters]
-- @param b [Map/Nil material parameters]
-- @return [String the differences, nil when the sets are equal]
function Shadow.differing_parameters(a, b)
  local differences

  for key, value in pairs(a or no_parameters) do
    local other = b and b[key]

    if value != other then
      differences = differences or {}
      differences[#differences + 1] = tostring(key)..' = '..describe_value(value)..' / '..describe_value(other)
    end
  end

  for key, value in pairs(b or no_parameters) do
    if a == nil or a[key] == nil then
      differences = differences or {}
      differences[#differences + 1] = tostring(key)..' = nil / '..describe_value(value)
    end
  end

  if !differences then return end

  table.sort(differences)

  return table.concat(differences, ', ')
end

--- Checks the parameters of a call against those the material of a shader was made with, for a
-- call that passes another table than the entry holds, or nil where it holds one. A set equal by
-- `Shadow.differing_parameters` takes the place of the one the entry holds, so the next call with
-- it is found by identity. A set that differs is reported once per shader, kind of material and
-- difference, and remembered, so the next call with the same table (or nil) does no work; the
-- material keeps its parameters.
-- @param shader [String a shader id]
-- @param entry [List<Any> the entry of the material in `Shadow.materials`]
-- @param parameters [Map extra material parameters, or nil]
-- @param pass [Boolean whether the material is a pass material]
local function check_parameters(shader, entry, parameters, pass)
  local asked = parameters or false

  if entry.conflicting == asked then return end

  local differences = Shadow.differing_parameters(entry.parameters, parameters)

  if !differences then
    entry.parameters = parameters

    return
  end

  local caller = pass ? 'Shadow.create_pass_material' : 'Shadow.create_material'

  entry.conflicting = asked
  report(caller.."('"..shader.."') returns the one material of the shader, made with other parameters than "..
    'asked for, which it keeps (made with / asked for): '..differences)
end

--- Finds or creates the material of a pixel shader, once per mounted build of its namespace.
-- Mounts the registered build of the namespace first when it is not mounted yet. The entry found
-- for an id is remembered with the token it was made under, so finding it again builds no name.
-- The pixel and the vertex shader are looked up in the mounted builds before any name or table is
-- built, so a repeated call that finds no material allocates nothing either, except for the mount
-- attempt it makes while the build of the namespace waits. A call that finds an existing material
-- with the table of parameters the entry holds compares one reference; any other table, or nil
-- where the entry holds a table, goes through `check_parameters`.
-- @param shader [String a shader id]
-- @param parameters [Map extra material parameters, or nil]
-- @param pass [Boolean whether the material is a pass material]
-- @return [IMaterial the material or nil, Number u0, Number v0, Number u1, Number v1]
local function find_material(shader, parameters, pass)
  local namespace, name = split_id(shader, 'shadow')
  local owner = owners[namespace]

  if !owner then return end

  if is_pending(owner) then
    Shadow.mount()
  end

  local found = pass ? found_passes : found_materials
  local entry = found[shader]

  if entry and entry.token == owner.token then
    if parameters != entry.parameters then
      check_parameters(shader, entry, parameters, pass)
    end

    return unpack(entry)
  end

  if !has_shader(owner, name, 'ps20b') then return end

  local vertex_id = parameters and parameters['$vertexshader']
  local vertex_owner, vertex_name

  if vertex_id then
    local vertex_namespace

    vertex_namespace, vertex_name = split_id(vertex_id, namespace)
    vertex_owner = owners[vertex_namespace]

    if !has_shader(vertex_owner, vertex_name, 'vs20') then return end
  end

  local key = join(namespace, name, owner.token, pass ? 'pass' : nil)

  entry = materials[key]

  if !entry then
    local vertex_shader = vertex_owner and join(vertex_owner.namespace, vertex_name, vertex_owner.token, 'vs20')

    entry = new_material(key, join(namespace, name, owner.token, 'ps20b'), vertex_shader, parameters, pass)
    entry.parameters = parameters
    materials[key] = entry
  elseif parameters != entry.parameters then
    check_parameters(shader, entry, parameters, pass)
  end

  entry.token = owner.token
  found[shader] = entry

  return unpack(entry)
end

--- Finds or creates the `screenspace_general` material of a pixel shader, once per shader and
-- mounted build; the material survives a refresh of the code. A shader is named by its id:
-- `'<name>'` for a shader of Shadow (`shaders/<name>_ps20b.hlsl` of the package), and
-- `'<namespace>/<name>'` for one of another owner (`'specter/grade'`, the `shaders` folder of the
-- plugin `specter`). Returns nil while the shaders of that namespace are not mounted, which is how
-- the owner of shaders learns whether they are usable, and while its mounted build lacks the pixel
-- or the vertex shader; the call mounts them when they are registered and not mounted yet, at most
-- once per second.
-- There is one material per shader id and mounted build, found by the id, so `parameters` are
-- fixed by the first call: a later call returns the same material whatever it passes. A later
-- call whose parameters differ by key or value from those the material was made with (nil and an
-- empty table being equal, so a call without parameters after one with some differs) is reported
-- once per shader id and difference with `ErrorNoHalt`, naming the differing keys; it never
-- raises. A call with the same table as the last one checked does no comparison. Keep the
-- parameters in a file-level table, and bind a texture that changes (a render target made again
-- after a change of resolution) on the material with `material:SetTexture('$texture1', target)`.
-- The material uses the vertex transform and the vertex color, ignores the depth buffer, blends
-- by alpha and writes through the sRGB conversion of the frame buffer, as stock draws do, so its
-- pixel shader outputs linear color: with `$vertexshader = 'shape'` the vertex shader turns the
-- vertex color linear, and colors sent as constants are turned linear in Lua
-- (`Shadow.linear_color`). Textures are read through the sRGB conversion unless a
-- `$linearread_*` parameter says otherwise. Without `$vertexshader` the stock vertex shader passes
-- the vertex color unconverted. `$vertexshader` names a vertex shader by its id in the namespace of
-- the material (`'shape'` in a material of Shadow, `'grade'` in one of `specter`), or of another
-- namespace with a qualified id (`'shadow/shape'` from any owner).
-- For a material without `$basetexture` also returns the texture coordinates to give to
-- `surface.DrawTexturedRectUV` so that the pixel shader sees exactly 0 to 1 across the quad (the
-- surface library shifts its UVs by half a texel of 32). A material with `$basetexture` corrects
-- its texture coordinates per bound texture, since the shift follows the size of the texture, and
-- gets none. Vertices of `surface.DrawPoly` need no correction. A created material gets zeros in
-- `$invviewprojmat` (c15 to c18), which draw no scanlines, without an entry in
-- `Shadow.effects_sent`. A repeated call allocates nothing, whether it finds a material or none,
-- except for the mount attempt it makes while the build of the namespace waits: the first call
-- with an id fills the caches of the id, and a call while the build waits runs `Shadow.mount`.
-- ```
-- const glass_parameters = { ['$vertexshader'] = 'shadow/shape' }
--
-- local glass, u0, v0, u1, v1 = Shadow.create_material('specter/glass', glass_parameters)
-- ```
-- @param shader [String id of a pixel shader: `<name>` of `shaders/<name>_ps20b.hlsl` of Shadow,
--   `<namespace>/<name>` of another owner's]
-- @param parameters=nil [Map extra material parameters; `$vertexshader` is given by the id of a
--   vertex shader, resolved in the namespace of the pixel shader unless qualified]
-- @return [IMaterial the material or nil while the shaders of the namespace (or of the vertex
--   shader) are not mounted or lack the shader, Number u0, Number v0, Number u1, Number v1, the texture coordinates,
--   only for a material without `$basetexture`]
function Shadow.create_material(shader, parameters)
  return find_material(shader, parameters, false)
end

--- Finds or creates the material of a full-screen pass, a pixel shader that reads a picture of the
-- screen and runs on every pixel, for `Shadow.draw_pass`; once per shader and mounted build. The
-- shader is named as for `Shadow.create_material` and the material is nil under the same
-- conditions. As there, there is one pass material per shader id and mounted build, its
-- `parameters` are fixed by the first call, and a later call whose parameters differ (nil and an
-- empty table being equal) gets the same material and is reported once with the differing keys; a
-- texture that changes is bound with `material:SetTexture`. Its sampler 0 (`$basetexture`) is the
-- screen effect texture, the copy of the frame buffer that `render.UpdateScreenEffectTexture()`
-- refreshes, unless `parameters` names another texture; `$texture1` to `$texture3` are samplers 1
-- to 3. The material is opaque (no blending, no vertex color) and ignores the depth buffer.
-- Without `$vertexshader` the stock vertex shader passes the texture coordinates of the quad.
-- Alpha, two rules of the engine's shader. A pixel whose output alpha is 0 is dropped, color and
-- stencil, whatever `$alphatested` says; an alpha of 1/255 and more is written. And the alpha of the
-- output is written into the target only when `parameters` set `$writealpha` to 1 (an integer);
-- without it the target keeps the alpha it had, while the first rule still looks at the output's
-- alpha. A pass that has to cover every pixel therefore outputs an alpha that is never 0 (1, or the
-- alpha it read raised to at least 1/255, which only keeps the pixel from being dropped), a pass
-- that marks the stencil returns an alpha above 0 where it keeps a pixel, and a pass that keeps data
-- in alpha sets `$writealpha` to 1, in every call that may create its material, and takes an
-- encoding that never stores 0, in a target cleared to the encoding of its empty value.
-- Color spaces: every texture is read through the sRGB conversion, so the shader receives linear
-- values, and the output is written through it, so a shader that returns what it reads leaves the
-- colors of the picture unchanged (the `copy` shader). A shader that wants the gamma-encoded values
-- sets `$linearread_basetexture` (and `$linearread_texture1` to `$linearread_texture3`) to 1, which
-- reads the stored values as they are, and `$linearwrite` to 1, which writes its output as it is;
-- set both or neither, or the picture shifts by the power of 2.2.
-- `Shadow.set_constants` (c11 to c14) and `Shadow.set_effect_constants` (c15 to c18) feed it.
-- ```
-- const combine_parameters = { ['$texture1'] = 'color/white' }
--
-- local grade = Shadow.create_pass_material('specter/grade')
-- local combine = Shadow.create_pass_material('specter/combine', combine_parameters)
--
-- combine:SetTexture('$texture1', bloom_target)
-- ```
-- @param shader [String id of a pixel shader: `<name>` for Shadow's own (`copy`),
--   `<namespace>/<name>` for another owner's]
-- @param parameters=nil [Map extra material parameters, as for `Shadow.create_material`]
-- @return [IMaterial the material, nil while the shaders of the namespace are not mounted or its
--   mounted build lacks the shader]
function Shadow.create_pass_material(shader, parameters)
  return find_material(shader, parameters, true)
end

--- Draws a pass material over the whole screen, or over the whole of a render target. One quad
-- covers the target with the texture coordinates 0 to 1 across it, so a pixel at x, y of a target
-- w by h pixels large reads the texture at ((x + 0.5) / w, (y + 0.5) / h): the center of its own
-- texel when the texture has the size of the target (a pass that returns what it reads reproduces
-- the colors of the screen exactly). A pixel whose output alpha is 0 is not written, color nor
-- stencil, and alpha is written only by a material with `$writealpha` set to 1 (see
-- `Shadow.create_pass_material`). In a target half the size of the texture per side that point is
-- the corner shared by the 2 by 2 texels the pixel covers, and one bilinear read averages them all.
-- In a target a quarter of the screen per side a pixel covers 4 by 4 texels and one bilinear read
-- averages only the middle 2 by 2 of them; a bright pass that must not miss small lights takes
-- four reads, one texel from that point along each diagonal, which together average all 16.
-- Refreshing the screen copy the material reads is the caller's: call
-- `render.UpdateScreenEffectTexture()` before the first pass that reads the screen and after any
-- pass whose result the next one reads, while no render target is pushed.
-- Draw from `RenderScreenspaceEffects` or wherever stock post-processing draws.
-- ```
-- render.UpdateScreenEffectTexture()
-- render.PushRenderTarget(bloom_target)
--   Shadow.draw_pass(bright_pass)
--   Shadow.blur_target(bloom_target, 4)
-- render.PopRenderTarget()
-- Shadow.draw_pass(combine)
-- ```
-- @param material [IMaterial a material made by `Shadow.create_pass_material`]
-- @param target=nil [ITexture a render target to draw into instead of the screen]
function Shadow.draw_pass(material, target)
  if target then
    render_push_render_target(target)
  end

  render_set_material(material)
  render_draw_screen_quad()

  if target then
    render_pop_render_target()
  end
end

--- Puts up to 16 numbers into the matrix parameter `parameter` of `material` ('$viewprojmat'
-- fills c11 to c14, '$invviewprojmat' c15 to c18), unless they equal the last ones sent to it,
-- which `cache` keeps per material. The numbers fill the registers row by row: a1 to a4 the
-- first register, b1 to b4 the second, c1 to c4 the third and d1 to d4 the fourth; missing
-- numbers are 0.
local function send(cache, parameter, material, a1, a2, a3, a4, b1, b2, b3, b4, c1, c2, c3, c4, d1, d2, d3, d4)
  local last = cache[material]

  if !last then
    last = {}
    cache[material] = last
  elseif last[1] == a1 and last[2] == a2 and last[3] == a3 and last[4] == a4
    and last[5] == b1 and last[6] == b2 and last[7] == b3 and last[8] == b4
    and last[9] == c1 and last[10] == c2 and last[11] == c3 and last[12] == c4
    and last[13] == d1 and last[14] == d2 and last[15] == d3 and last[16] == d4 then
    return
  end

  last[1], last[2], last[3], last[4] = a1, a2, a3, a4
  last[5], last[6], last[7], last[8] = b1, b2, b3, b4
  last[9], last[10], last[11], last[12] = c1, c2, c3, c4
  last[13], last[14], last[15], last[16] = d1, d2, d3, d4

  constants:SetUnpacked(
    a1 or 0, a2 or 0, a3 or 0, a4 or 0,
    b1 or 0, b2 or 0, b3 or 0, b4 or 0,
    c1 or 0, c2 or 0, c3 or 0, c4 or 0,
    d1 or 0, d2 or 0, d3 or 0, d4 or 0
  )
  material:SetMatrix(parameter, constants)
end

--- Puts up to 16 numbers into the pixel shader constants c11 to c14 of a material, four per
-- register in order (the first four into c11, the next four into c12 and so on); missing
-- numbers are 0. Skips the engine calls when the numbers equal the last ones sent to the
-- material.
-- @param material [IMaterial a material made by `Shadow.create_material` or
--   `Shadow.create_pass_material`]
-- @param ... [Vararg up to 16 numbers]
function Shadow.set_constants(material, ...)
  send(sent, '$viewprojmat', material, ...)
end

--- Puts up to 16 numbers into the pixel shader constants c15 to c18 of a material, as
-- `Shadow.set_constants` does for c11 to c14: the first four into c15, the next four into c16
-- and so on; missing numbers are 0. Shadow uses c15 and c16 for scanlines.
-- @param material [IMaterial a material made by `Shadow.create_material` or
--   `Shadow.create_pass_material`]
-- @param ... [Vararg up to 16 numbers]
function Shadow.set_effect_constants(material, ...)
  send(effects_sent, '$invviewprojmat', material, ...)
end

--- Turns the red, green and blue of a color linear with the power of 2.2 that stock draws
-- apply to their draw color, with the floor of `shaders/gamma.h`, for colors sent as shader
-- constants. `memo` keeps the last color converted through it and its result, so a color that
-- has not changed costs no power.
-- @warning [Internal]
-- @param memo [Map a table of its own per kind of color, empty at first]
-- @param color [Color]
-- @return [Number red, Number green, Number blue, linear, 0 to 1]
function Shadow.linear_color(memo, color)
  local r, g, b = color.r, color.g, color.b

  if memo[1] != r or memo[2] != g or memo[3] != b then
    memo[1], memo[2], memo[3] = r, g, b
    memo[4] = math_max(r * inverse_255, 0.0001) ^ 2.2
    memo[5] = math_max(g * inverse_255, 0.0001) ^ 2.2
    memo[6] = math_max(b * inverse_255, 0.0001) ^ 2.2
  end

  return memo[4], memo[5], memo[6]
end

const linear_color = Shadow.linear_color

--- Sends the scanlines of a shape to c15 and c16 of a material, in the layout of
-- `shaders/scanlines.h`: the screen y axis in the frame of the shape divided by the spacing,
-- minus the phase divided by the spacing and the intensity, then the linear color. The phase
-- follows `RealTime()` and is wrapped by the spacing. Without scanlines the material gets
-- zeros, which costs nothing once they are sent. Draws without scanlines call this only for a
-- material that has an entry in `Shadow.effects_sent`; one that never had scanlines keeps the
-- constants it was created with, which draw none.
-- @warning [Internal]
-- @param material [IMaterial]
-- @param scanlines [Boolean/Map the `scanlines` option: true, or Map spacing = 3,
--   intensity = 0.35, speed = 20, color = black; nil for none]
-- @param center_y [Number screen y where the y of the frame of the shape is 0]
-- @param sin [Number sine of the rotation of the shape, 0 when it is not turned]
-- @param cos [Number cosine of the rotation of the shape, 1 when it is not turned]
function Shadow.set_scanlines(material, scanlines, center_y, sin, cos)
  if !scanlines then
    send(effects_sent, '$invviewprojmat', material, 0, 0, 0, 0, 0, 0, 0, 0)
    return
  end

  local spacing, intensity = defaults.scanlines_spacing, defaults.scanlines_intensity
  local speed, color = defaults.scanlines_speed, nil
  local r, g, b = 0, 0, 0

  if scanlines != true then
    spacing, intensity = scanlines.spacing or spacing, scanlines.intensity or intensity
    speed, color = scanlines.speed or speed, scanlines.color
  end

  if color then
    r, g, b = linear_color(scanlines_memo, color)
    intensity *= color.a * inverse_255
  end

  if spacing <= 0 then
    send(effects_sent, '$invviewprojmat', material, 0, 0, 0, 0, 0, 0, 0, 0)
    return
  end

  local inverse_spacing = 1 / spacing

  send(effects_sent, '$invviewprojmat', material, sin * inverse_spacing, cos * inverse_spacing,
    -((RealTime() * speed - center_y) % spacing) * inverse_spacing, intensity, r, g, b, 0)
end

const set_scanlines = Shadow.set_scanlines

--- Binds a texture as `$texture1` of a material of a textured shader, unless it is bound there
-- already. An IMaterial stands for its `$basetexture`. What each object stands for is cached
-- for as long as the object lives, in a table with weak keys whose entries never reference
-- their key: `true` for an ITexture, which stands for itself, and the `$basetexture` of an
-- IMaterial that has one.
-- @warning [Internal]
-- @param material [IMaterial a material made with a `$texture1`]
-- @param texture [ITexture/IMaterial]
-- @return [Boolean false when an IMaterial has no `$basetexture`]
function Shadow.set_texture(material, texture)
  local resolved = resolved_textures[texture]

  if !resolved then
    if type(texture) == 'IMaterial' then
      resolved = texture:GetTexture('$basetexture')

      if !resolved then return false end
    else
      resolved = true
    end

    resolved_textures[texture] = resolved
  end

  if resolved == true then
    resolved = texture
  end

  if bound_textures[material] != resolved then
    material:SetTexture('$texture1', resolved)
    bound_textures[material] = resolved
  end

  return true
end

const set_texture = Shadow.set_texture

local function load_box_materials()
  box_material = Shadow.create_material('box', shape_parameters)
  plain_box_material = Shadow.create_material('box_plain', shape_parameters)
  round_box_material = Shadow.create_material('box_round', shape_parameters)
  shadow_material = Shadow.create_material('shadow', shape_parameters)

  return box_material
end

local function has_effects(options)
  return options.border and options.border > 0 or options.shadow or options.inset_shadow or options.glow
    or options.blur or options.scanlines or options.texture
end

--- Draws a box with `draw.RoundedBoxEx` while the shaders are unavailable: the outer box in the
-- border color and the inner box in the fill color, with the largest corner radius on every
-- rounded corner. Draws nothing without a fill.
local function draw_fallback_box(x, y, w, h, color, tl, tr, br, bl, options)
  if options and options.fill == false then return end

  local border = options and options.border or 0

  local radius = math_max(tl, tr, br, bl)
  local round_tl, round_tr, round_br, round_bl = tl > 0, tr > 0, br > 0, bl > 0

  color = color or surface_get_draw_color()

  if border > 0 then
    draw_rounded_box_ex(radius, x, y, w, h, options.border_color, round_tl, round_tr, round_bl, round_br)

    x, y, w, h = x + border, y + border, w - border * 2, h - border * 2
    radius = math_max(radius - border, 0)

    if w <= 0 or h <= 0 then return end
  end

  draw_rounded_box_ex(radius, x, y, w, h, color, round_tl, round_tr, round_bl, round_br)
end

--- Puts the corners of a quad centered on a point and turned like the current shape into the
-- vertices of `poly`, with u and v going from 0 to 1 along its width and height.
-- @param center_x [Number]
-- @param center_y [Number]
-- @param w [Number width]
-- @param h [Number height]
local function set_poly(center_x, center_y, w, h)
  local along_x, along_y = shape_cos * w * 0.5, shape_sin * w * 0.5
  local across_x, across_y = -shape_sin * h * 0.5, shape_cos * h * 0.5
  local top_left, top_right, bottom_right, bottom_left = poly[1], poly[2], poly[3], poly[4]

  top_left.x, top_left.y = center_x - along_x - across_x, center_y - along_y - across_y
  top_right.x, top_right.y = center_x + along_x - across_x, center_y + along_y - across_y
  bottom_right.x, bottom_right.y = center_x + along_x + across_x, center_y + along_y + across_y
  bottom_left.x, bottom_left.y = center_x - along_x + across_x, center_y - along_y + across_y
end

--- Draws a quad of a material centered on a point, turned like the current shape. Quads are one
-- unit larger than their shape on every side, so that the antialiased edge is drawn whole.
-- A turned quad is a polygon, whose vertices the surface library places at fractional
-- positions exactly.
-- @param material [IMaterial a material without `$basetexture`]
-- @param center_x [Number]
-- @param center_y [Number]
-- @param w [Number width]
-- @param h [Number height]
local function draw_quad(material, center_x, center_y, w, h)
  surface_set_material(material)

  if shape_turned then
    set_poly(center_x, center_y, w, h)
    surface_draw_poly(poly)
  else
    surface_draw_textured_rect_uv(center_x - w * 0.5, center_y - h * 0.5, w, h, uv_low, uv_low, uv_high, uv_high)
  end
end

--- Draws the drop or inset shadow, or the glow, of the current shape.
-- @param offset_x [Number offset of the shadow shape along the screen x axis]
-- @param offset_y [Number offset of the shadow shape along the screen y axis]
-- @param blur [Number width of the falloff on either side of the edge of the shadow shape]
-- @param spread [Number how far the shadow shape is grown (shrunk for an inset shadow)]
-- @param color [Color, nil for the current surface draw color]
-- @param intensity [Number multiplier of the alpha]
-- @param inset [Boolean whether to draw the inset shadow]
local function draw_shadow(offset_x, offset_y, blur, spread, color, intensity, inset)
  local half_w, half_h = shape_w * 0.5, shape_h * 0.5
  local local_x = offset_x * shape_cos + offset_y * shape_sin
  local local_y = offset_y * shape_cos - offset_x * shape_sin
  local center_x, center_y, w, h = shape_x, shape_y, shape_w, shape_h

  if inset then
    w, h = w + 2, h + 2

    send(sent, '$viewprojmat', shadow_material, w, h, -half_w - 1, -half_h - 1, half_w, half_h, local_x, local_y,
      shape_tl, shape_tr, shape_br, shape_bl, -spread, blur, 1, intensity)
  else
    local grow = blur + spread + 1

    w, h = w + grow * 2, h + grow * 2

    if w <= 0 or h <= 0 then return end

    center_x, center_y = center_x + offset_x, center_y + offset_y

    send(sent, '$viewprojmat', shadow_material, w, h, local_x - w * 0.5, local_y - h * 0.5, half_w, half_h,
      local_x, local_y, shape_tl, shape_tr, shape_br, shape_bl, spread, blur, 0, intensity)
  end

  if color then surface_set_draw_color(color) end

  draw_quad(shadow_material, center_x, center_y, w, h)
end

--- Draws the fill of the current shape when it has no border, scanlines or texture, through
-- the lean variants of the box shader: `box_round` when the four radii are equal, with the
-- radius folded into the half size, `box_plain` otherwise. Each material keeps its own last
-- constants, so a shape that switches between them and the full shader resends nothing.
-- @param color [Color fill color, nil for the current surface draw color]
local function draw_plain_fill(color)
  local half_w, half_h, radius = shape_w * 0.5, shape_h * 0.5, shape_tl

  if color then surface_set_draw_color(color) end

  if radius == shape_tr and radius == shape_br and radius == shape_bl then
    send(sent, '$viewprojmat', round_box_material, half_w - radius, half_h - radius, 0.5 + radius, 0,
      0, 0, 0, 0, 0, 0, 0, 0, shape_w + 2, shape_h + 2, -half_w - 1, -half_h - 1)
    draw_quad(round_box_material, shape_x, shape_y, shape_w + 2, shape_h + 2)
  else
    send(sent, '$viewprojmat', plain_box_material, half_w, half_h, 0, 1, shape_tl, shape_tr, shape_br, shape_bl,
      0, 0, 0, 0, shape_w + 2, shape_h + 2, -half_w - 1, -half_h - 1)
    draw_quad(plain_box_material, shape_x, shape_y, shape_w + 2, shape_h + 2)
  end
end

--- Draws the current shape with its options in the order blur, drop shadow, glow, fill and
-- border, inset shadow. Every layer sets the surface draw color it needs: with a fill, or with
-- a color and a border or an inset shadow, the draw color is left at the fill color, otherwise
-- at the color of the last effect drawn. A nil color with a fill or a glow and an effect reads
-- the draw color back first, which allocates a color. The blur is fully opaque, except with
-- `fill = false` and a color, where the alpha of the color is its opacity.
-- @param color [Color fill color, nil for the current surface draw color]
-- @param options [Map the option keys of `Shadow.box`, or nil]
local function draw_layers(color, options)
  local border, fill, scanlines, texture = 0, true, nil, nil
  local shadow, inset_shadow, glow, blur

  if options then
    border, fill, scanlines, texture = options.border or 0, options.fill != false, options.scanlines, options.texture
    shadow, inset_shadow, glow, blur = options.shadow, options.inset_shadow, options.glow, options.blur
  end

  local blur_alpha = (!fill and color) ? color.a : 255

  if !color and (fill or glow) and (blur or shadow or glow or inset_shadow) then
    color = surface_get_draw_color()
  end

  if blur then
    local blur_material = Shadow.bind_blur(blur, blur_alpha)

    if blur_material then
      send(sent, '$viewprojmat', blur_material, shape_w * 0.5, shape_h * 0.5, 0, 0,
        shape_tl, shape_tr, shape_br, shape_bl)
      draw_quad(blur_material, shape_x, shape_y, shape_w + 2, shape_h + 2)
    end
  end

  if shadow then
    draw_shadow(shadow.x or defaults.shadow_x, shadow.y or defaults.shadow_y, shadow.blur or defaults.shadow_blur,
      shadow.spread or defaults.shadow_spread, shadow.color or defaults.shadow_color, 1, false)
  end

  if glow then
    draw_shadow(0, 0, glow.size or defaults.glow_size, 0, glow.color or color,
      glow.intensity or defaults.glow_intensity, false)
  end

  if fill and border <= 0 and !scanlines and !texture then
    draw_plain_fill(color)
  elseif fill or border > 0 then
    local border_r, border_g, border_b, border_a = 0, 0, 0, 0

    if border > 0 then
      local border_color = options.border_color

      border_r, border_g, border_b = linear_color(border_memo, border_color)
      border_a = border_color.a * surface_get_alpha_multiplier() * inverse_255
    end

    local material = box_material

    if texture and fill then
      textured_box_material = textured_box_material or Shadow.create_material('box_tex', textured_parameters)

      if textured_box_material and set_texture(textured_box_material, texture) then
        material = textured_box_material
      end
    end

    if color then surface_set_draw_color(color) end

    send(sent, '$viewprojmat', material, shape_w * 0.5, shape_h * 0.5, math_max(border, 0), fill ? 1 : 0,
      shape_tl, shape_tr, shape_br, shape_bl, border_r, border_g, border_b, border_a,
      shape_w + 2, shape_h + 2, -shape_w * 0.5 - 1, -shape_h * 0.5 - 1)

    if scanlines or effects_sent[material] then
      set_scanlines(material, scanlines, shape_y, shape_sin, shape_cos)
    end

    draw_quad(material, shape_x, shape_y, shape_w + 2, shape_h + 2)
  end

  if inset_shadow then
    draw_shadow(inset_shadow.x or defaults.shadow_x, inset_shadow.y or defaults.shadow_y,
      inset_shadow.blur or defaults.shadow_blur, inset_shadow.spread or defaults.shadow_spread,
      inset_shadow.color or defaults.shadow_color, 1, true)

    if color then surface_set_draw_color(color) end
  end
end

--- Draws a rounded box with its options.
-- @param x [Number]
-- @param y [Number]
-- @param w [Number width]
-- @param h [Number height]
-- @param color [Color fill color, nil for the current surface draw color]
-- @param radius [Number corner radius]
-- @param options [Map the option keys of `Shadow.box`, or nil]
local function draw_box(x, y, w, h, color, radius, options)
  if w <= 0 or h <= 0 then return end

  local tl, tr, br, bl = radius, radius, radius, radius

  if options then
    tl, tr = options.tl or radius, options.tr or radius
    br, bl = options.br or radius, options.bl or radius
  end

  local limit = math_min(w, h) * 0.5

  tl, tr = math_min(math_max(tl, 0), limit), math_min(math_max(tr, 0), limit)
  br, bl = math_min(math_max(br, 0), limit), math_min(math_max(bl, 0), limit)

  if tl + tr + br + bl == 0 and (!options or !has_effects(options)) then
    if options and options.fill == false then return end

    if color then surface_set_draw_color(color) end

    surface_draw_rect(x, y, w, h)

    return
  end

  if !box_material and !load_box_materials() then
    draw_fallback_box(x, y, w, h, color, tl, tr, br, bl, options)
    return
  end

  shape_x, shape_y, shape_w, shape_h = x + w * 0.5, y + h * 0.5, w, h
  shape_turned, shape_sin, shape_cos = false, 0, 1
  shape_tl, shape_tr, shape_br, shape_bl = tl, tr, br, bl

  draw_layers(color, options)
end

--- Draws a box from a table of its fields and options. Radii are clamped to half of the smaller
-- side; the inner edge of a border has the radius of the corner minus the border width. The
-- layers are drawn in the order blur, drop shadow, glow, fill and border, inset shadow. Build
-- the table once and assign the fields that change before the draw.
-- ```
-- local card = {
--   x = 0, y = 0, w = 0, h = 0, color = Color(20, 20, 20, 200), radius = 12, bl = 0, br = 0,
--   border = 1, border_color = Color(255, 255, 255, 30), shadow = { y = 4, blur = 16 }
-- }
--
-- function PANEL:Paint(w, h)
--   card.w, card.h = w, h
--   Shadow.box(card)
-- end
-- ```
-- @param data [Map with x, y, w, h (Number), color (Color, nil for the current surface draw color),
--   radius (Number corner radius, default 0) and the options:
--   tl, tr, br, bl (Number radius of one corner, default the radius),
--   fill (Boolean, default true; false draws no fill, only the border and the effects),
--   border (Number width of a border inside the edge, default 0) and border_color (Color, required
--     with border),
--   texture (ITexture, or IMaterial standing for its `$basetexture`; stretched over the bounds of
--     the shape, multiplies the fill color and alpha),
--   scanlines (true, or Map spacing = 3, intensity = 0.35, speed = 20, color = black; lines
--     scrolling down over the fill and the border),
--   shadow (Map x = 0, y = 0, blur = 8, spread = 0, color = Color(0, 0, 0, 128); outside the shape:
--     the shape grown by spread and moved by x and y, fading out over blur on either side of its
--     edge),
--   inset_shadow (Map, the fields and defaults of shadow; inside the shape: what lies outside of
--     the shape shrunk by spread and moved by x and y is shaded),
--   glow (Map size = 8, color = the fill color, intensity = 1; a halo reaching size beyond the edge
--     of the shape, its alpha multiplied by intensity),
--   blur (Number size, or Map size = 8, live = false, fps = nil; the screen behind the shape,
--     blurred by size screen pixels, stronger up to about 20 and costing more passes per refresh
--     the larger it is; fully opaque under a fill or without a color, as opaque as the alpha of
--     color with fill = false and a color);
--   see the reference in README.md]
function Shadow.box(data)
  draw_box(data.x, data.y, data.w, data.h, data.color, data.radius or 0, data)
end

--- Draws a rounded box. Without rounding and options this is `surface.SetDrawColor` and
-- `surface.DrawRect`. Radii are clamped to half of the smaller side; the inner edge of a border
-- has the radius of the corner minus the border width.
-- ```
-- local framed = { border = 1, border_color = Color(255, 255, 255, 40) }
--
-- function PANEL:Paint(w, h)
--   Shadow.rounded_box(0, 0, w, h, self.color, 6, framed)
-- end
-- ```
-- @param x [Number]
-- @param y [Number]
-- @param w [Number width]
-- @param h [Number height]
-- @param color [Color, nil for the current surface draw color]
-- @param rounding=0 [Number corner radius]
-- @param opts=nil [Map the options, nil for none:
--   tl, tr, br, bl (Number radius of one corner, default the radius),
--   fill (Boolean, default true; false draws no fill, only the border and the effects),
--   border (Number width of a border inside the edge, default 0) and border_color (Color, required
--     with border),
--   texture (ITexture, or IMaterial standing for its `$basetexture`; stretched over the bounds of
--     the shape, multiplies the fill color and alpha),
--   scanlines (true, or Map spacing = 3, intensity = 0.35, speed = 20, color = black; lines
--     scrolling down over the fill and the border),
--   shadow (Map x = 0, y = 0, blur = 8, spread = 0, color = Color(0, 0, 0, 128); outside the shape:
--     the shape grown by spread and moved by x and y, fading out over blur on either side of its
--     edge),
--   inset_shadow (Map, the fields and defaults of shadow; inside the shape: what lies outside of
--     the shape shrunk by spread and moved by x and y is shaded),
--   glow (Map size = 8, color = the fill color, intensity = 1; a halo reaching size beyond the edge
--     of the shape, its alpha multiplied by intensity),
--   blur (Number size, or Map size = 8, live = false, fps = nil; the screen behind the shape,
--     blurred by size screen pixels, stronger up to about 20 and costing more passes per refresh
--     the larger it is; fully opaque under a fill or without a color, as opaque as the alpha of
--     color with fill = false and a color);
--   see the reference in README.md]
function Shadow.rounded_box(x, y, w, h, color, rounding, opts)
  if !opts and (!rounding or rounding <= 0) then
    if color then surface_set_draw_color(color) end

    surface_draw_rect(x, y, w, h)

    return
  end

  draw_box(x, y, w, h, color, rounding or 0, opts)
end

--- Draws a line between the centers of two pixels, as `surface.DrawLine` addresses them: a 1
-- unit thick line from (10, 5) to (20, 5) covers the pixels 10 to 20 of row 5. The ends are
-- square and reach half the thickness past the points; `radius` rounds them, and a radius of
-- half the thickness gives round ends centered on the points. A line of no length is a dot.
-- The line is a rounded box of the length plus the thickness by the thickness, drawn turned,
-- so it takes every box option; shadow offsets are along the screen axes, a texture runs along
-- the length and scanlines stay horizontal on the screen. Every quad of a line (the line itself
-- and each of its blur, shadow, inset shadow and glow) is drawn with `surface.DrawPoly`, which
-- allocates 32 bytes inside the engine per call. Without the shaders the line is a plain
-- polygon, and nothing with `fill = false`.
-- ```
-- local hover_line = { radius = 1, glow = { size = 6, intensity = 0.5 } }
--
-- function ENT:DrawHover(x1, y1, x2, y2)
--   Shadow.line(x1, y1, x2, y2, self.accent_color, 2, hover_line)
-- end
-- ```
-- @param x1 [Number]
-- @param y1 [Number]
-- @param x2 [Number]
-- @param y2 [Number]
-- @param color [Color, nil for the current surface draw color]
-- @param thickness=1 [Number]
-- @param opts=nil [Map the options, nil for none: radius (Number radius of the ends, default 0, at
--   most half the thickness),
--   fill (Boolean, default true; false draws no fill, only the border and the effects),
--   border (Number width of a border inside the edge, default 0) and border_color (Color, required
--     with border),
--   texture (ITexture, or IMaterial standing for its `$basetexture`; stretched over the bounds of
--     the shape, multiplies the fill color and alpha),
--   scanlines (true, or Map spacing = 3, intensity = 0.35, speed = 20, color = black; lines
--     scrolling down over the fill and the border),
--   shadow (Map x = 0, y = 0, blur = 8, spread = 0, color = Color(0, 0, 0, 128); outside the shape:
--     the shape grown by spread and moved by x and y, fading out over blur on either side of its
--     edge),
--   inset_shadow (Map, the fields and defaults of shadow; inside the shape: what lies outside of
--     the shape shrunk by spread and moved by x and y is shaded),
--   glow (Map size = 8, color = the fill color, intensity = 1; a halo reaching size beyond the edge
--     of the shape, its alpha multiplied by intensity),
--   blur (Number size, or Map size = 8, live = false, fps = nil; the screen behind the shape,
--     blurred by size screen pixels, stronger up to about 20 and costing more passes per refresh
--     the larger it is; fully opaque under a fill or without a color, as opaque as the alpha of
--     color with fill = false and a color);
--   see the reference in README.md]
function Shadow.line(x1, y1, x2, y2, color, thickness, opts)
  thickness = thickness or 1

  if thickness <= 0 then return end

  local dx, dy = x2 - x1, y2 - y1
  local length = math_sqrt(dx * dx + dy * dy)
  local radius = 0

  shape_x, shape_y, shape_w, shape_h = (x1 + x2) * 0.5 + 0.5, (y1 + y2) * 0.5 + 0.5, length + thickness, thickness
  shape_turned = true

  if length > 0 then
    shape_sin, shape_cos = dy / length, dx / length
  else
    shape_sin, shape_cos = 0, 1
  end

  if !box_material and !load_box_materials() then
    if opts and opts.fill == false then return end

    if color then surface_set_draw_color(color) end

    draw_no_texture()
    set_poly(shape_x, shape_y, shape_w, shape_h)
    surface_draw_poly(poly)

    return
  end

  if opts and opts.radius then
    radius = math_min(math_max(opts.radius, 0), thickness * 0.5)
  end

  shape_tl, shape_tr, shape_br, shape_bl = radius, radius, radius, radius

  draw_layers(color, opts)
end
