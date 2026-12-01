--- Reads the subset of SVG that icons use and flattens it into polygons. The elements are
-- `svg` (`viewBox`, `width`, `height`; a nested `svg` counts as a `g`), `g`, `path`, `rect`
-- (with `rx` and `ry`), `circle`, `ellipse`, `line`, `polyline` and `polygon`. The properties
-- are `fill`, `stroke`, `stroke-width`, `opacity`, `fill-opacity`, `stroke-opacity`, `fill-rule`
-- and the `transform` attribute (`matrix`, `translate`, `scale` and `rotate`, in lists), read
-- from presentation attributes, from the style sheets of the document and from the `style`
-- attribute, and inherited through groups. The opacity of a group multiplies into the shapes
-- inside it. Colors are `#rgb`, `#rrggbb`, `rgb(r, g, b)` with numbers or percentages, `none`,
-- `currentColor` (which is white, so that a tint can replace it) and the named colors black,
-- white, red, green, blue, yellow, cyan, magenta, gray, grey, orange, purple and transparent.
-- Path data takes every command in both cases with implicit repeats and compact numbers such
-- as `1.5.5-2`. Curves and arcs become line segments that stay within a tolerance of the curve.
--
-- The style sheets are the text of every `style` element, wherever it is (inside of `defs`
-- too) and in document order, with CDATA sections unwrapped and XML comments left out; they
-- are read once per parse, before the shapes. A CSS comment counts as a space and quoted
-- strings are stepped over. A rule applies through a selector that is a class (`.name`), an id
-- (`#name`) or an element type (`path`) with an ASCII name, alone or in a list (`.a, .b`); an
-- element with several classes (`class="a b"`) takes the rules of each. Other selectors of a
-- list (combinators, compound selectors, pseudo-classes, attribute selectors, `*`, names with
-- escapes or other than ASCII characters), at-rules with their blocks, and declarations whose
-- property or value is not understood are left out: a value marked with `!` (`!important`),
-- one with anything after its number and unit, and the keywords `inherit`, `initial` and
-- `unset` among them. An id rule beats a class rule, which beats a type rule, and among equals
-- the later rule wins; the `style` attribute beats the sheets, which beat the presentation
-- attributes. A block that is not closed runs to the end of the sheet.
--
-- Every other element is skipped together with its children (`defs`, gradients, `text`,
-- `use`, clip paths, masks, filters), a paint that is not understood (such as
-- `url(#gradient)`) counts as not set, which leaves a declaration of lower precedence or the
-- inherited paint in place, and the fill of a shape that sets none is black. Malformed input
-- never raises an error: reading stops where the input stops making sense and returns what
-- was read up to there. Every loop is bounded by the length of the input, curves by a number
-- of segments and a document by a number of points; reading the style sheets takes time
-- linear in their length, and applying them a few steps per class of an element.
-- @module [Shadow::Svg]

mod 'Shadow::Svg'

const find = string.find
const sub = string.sub
const match = string.match
const gmatch = string.gmatch
const lower = string.lower
const concat = table.concat
const tonumber = tonumber
const sqrt = math.sqrt
const abs = math.abs
const max = math.max
const sin = math.sin
const cos = math.cos
const acos = math.acos
const atan2 = math.atan2
const ceil = math.ceil
const rad = math.rad
const huge = math.huge
const pi = math.pi
const Color = Color

const max_segments = 256
const max_points = 100_000
const default_width = 300
const default_height = 150
const identity = { 1, 0, 0, 1, 0, 0 }
const white = { 255, 255, 255 }

const named_colors = {
  black   = { 0, 0, 0 },
  white   = white,
  red     = { 255, 0, 0 },
  green   = { 0, 128, 0 },
  blue    = { 0, 0, 255 },
  yellow  = { 255, 255, 0 },
  cyan    = { 0, 255, 255 },
  magenta = { 255, 0, 255 },
  gray    = { 128, 128, 128 },
  grey    = { 128, 128, 128 },
  orange  = { 255, 165, 0 },
  purple  = { 128, 0, 128 }
}

const argument_counts = {
  M = 2, L = 2, H = 1, V = 1, C = 6, S = 4, Q = 4, T = 2, A = 7, Z = 0,
  m = 2, l = 2, h = 1, v = 1, c = 6, s = 4, q = 4, t = 2, a = 7, z = 0
}

local budget = 0
local arguments = {}

--- Moves past whitespace and commas.
-- @param text [String]
-- @param i [Number position to start at]
-- @return [Number position of the first other character]
local function skip_separators(text, i)
  local _, finish = find(text, '^[%s,]*', i)

  return finish + 1
end

--- Reads a number in the SVG grammar: an optional sign, digits with an optional fraction or
-- a fraction alone, and an optional exponent. A second dot starts the next number.
-- @param text [String]
-- @param i [Number position of the first character of the number]
-- @return [Number the value, Number the position after it; nothing when no finite number
--   starts there]
local function read_number(text, i)
  local start, finish = find(text, '^[%+%-]?%d+%.?%d*', i)

  if !start then
    start, finish = find(text, '^[%+%-]?%.%d+', i)

    if !start then return end
  end

  local _, exponent_end = find(text, '^[eE][%+%-]?%d+', finish + 1)

  if exponent_end then
    finish = exponent_end
  end

  local value = tonumber(sub(text, start, finish))

  if !value or value != value or abs(value) == huge then return end

  return value, finish + 1
end

--- Reads the numbers of a list separated by whitespace or commas.
-- @param text [String]
-- @param out [List<Number> receives the numbers from index 1]
-- @param limit [Number most numbers to read]
-- @return [Number how many numbers were read]
local function read_numbers(text, out, limit)
  local count, i = 0, 1

  while count < limit do
    local value, next_i = read_number(text, skip_separators(text, i))

    if !value then break end

    count += 1
    out[count] = value
    i = next_i
  end

  return count
end

--- Reads a length attribute, ignoring its unit. Percentages are not understood.
-- @param text [String/Nil]
-- @return [Number/Nil]
local function read_length(text)
  if !text or find(text, '%', 1, true) then return end

  return (read_number(text, skip_separators(text, 1)))
end

--- Reads a color component of `rgb()`, a number from 0 to 255 or a percentage.
-- @param text [String]
-- @param i [Number position to start at]
-- @return [Number the component from 0 to 255, Number the position after it; nothing when
--   there is none]
local function read_component(text, i)
  local value, next_i = read_number(text, skip_separators(text, i))

  if !value then return end

  if sub(text, next_i, next_i) == '%' then
    value *= 2.55
    next_i += 1
  end

  return math.Clamp(value, 0, 255), next_i
end

--- Removes the whitespace around a text, in time linear in its length.
-- @param text [String]
-- @return [String]
local function trim(text)
  if !find(text, '%S') then
    return ''
  end

  return match(text, '^%s*(.*%S)')
end

--- Reads a paint: a color, `none` or `currentColor`.
-- @param text [String]
-- @return [List<Number> red, green and blue from 0 to 255, false for no paint, or nil when
--   the value is not understood]
local function read_paint(text)
  text = lower(trim(text))

  if text == 'none' or text == 'transparent' then
    return false
  elseif text == 'currentcolor' then
    return white
  end

  local named = named_colors[text]

  if named then return named end

  local digits = match(text, '^#(%x+)$')

  if digits and #digits == 3 then
    return {
      tonumber(sub(digits, 1, 1), 16) * 17,
      tonumber(sub(digits, 2, 2), 16) * 17,
      tonumber(sub(digits, 3, 3), 16) * 17
    }
  elseif digits and #digits == 6 then
    return {
      tonumber(sub(digits, 1, 2), 16),
      tonumber(sub(digits, 3, 4), 16),
      tonumber(sub(digits, 5, 6), 16)
    }
  end

  local inner = match(text, '^rgb%((.*)%)$')

  if inner then
    local red, i = read_component(inner, 1)

    if !red then return end

    local green, j = read_component(inner, i)

    if !green then return end

    local blue = read_component(inner, j)

    if blue then
      return { red, green, blue }
    end
  end
end

--- Reads an opacity, a number or a percentage clamped to 0..1. Anything after it other than
-- whitespace makes the value not understood.
-- @param text [String]
-- @return [Number/Nil]
local function read_opacity(text)
  local value, next_i = read_number(text, skip_separators(text, 1))

  if !value then return end

  if sub(text, next_i, next_i) == '%' then
    value /= 100
    next_i += 1
  end

  if !find(text, '^%s*$', next_i) then return end

  return math.Clamp(value, 0, 1)
end

--- Multiplies two affine matrices stored as `{ a, b, c, d, e, f }`, which map a point to
-- `(a * x + c * y + e, b * x + d * y + f)`.
-- @param m [List<Number> the outer transform]
-- @param n [List<Number> the inner transform, applied first]
-- @return [List<Number>]
local function multiply(m, n)
  return {
    m[1] * n[1] + m[3] * n[2],
    m[2] * n[1] + m[4] * n[2],
    m[1] * n[3] + m[3] * n[4],
    m[2] * n[3] + m[4] * n[4],
    m[1] * n[5] + m[3] * n[6] + m[5],
    m[2] * n[5] + m[4] * n[6] + m[6]
  }
end

--- Builds the matrix of one transform function.
-- @param name [String matrix, translate, scale or rotate]
-- @param values [List<Number> its arguments]
-- @param count [Number how many arguments were given]
-- @return [List<Number>/Nil nil for an unknown function or missing arguments]
local function transform_function(name, values, count)
  if count < 1 then return end

  if name == 'matrix' and count == 6 then
    return { values[1], values[2], values[3], values[4], values[5], values[6] }
  elseif name == 'translate' then
    return { 1, 0, 0, 1, values[1], count > 1 ? values[2] : 0 }
  elseif name == 'scale' then
    return { values[1], 0, 0, count > 1 ? values[2] : values[1], 0, 0 }
  elseif name == 'rotate' then
    local angle = rad(values[1])
    local c, s = cos(angle), sin(angle)
    local x, y = 0, 0

    if count >= 3 then
      x, y = values[2], values[3]
    end

    return { c, s, -s, c, x - c * x + s * y, y - s * x - c * y }
  end
end

--- Reads a `transform` attribute. Unknown functions are skipped.
-- @param text [String]
-- @return [List<Number> the matrix of the whole list]
local function read_transform(text)
  local m = identity
  local values = {}
  local i = 1

  while true do
    local _, finish, name = find(text, '^[%s,]*(%a+)%s*%(', i)

    if !finish then break end

    local closing = find(text, ')', finish + 1, true)

    if !closing then break end

    local n = transform_function(name, values, read_numbers(sub(text, finish + 1, closing - 1), values, 6))

    if n then
      m = multiply(m, n)
    end

    i = closing + 1
  end

  return m
end

--- Reads a stroke width, a length that is not negative, ignoring its unit. A percentage or
-- anything after the unit other than whitespace makes the value not understood.
-- @param text [String]
-- @return [Number/Nil]
local function read_stroke_width(text)
  local width, next_i = read_number(text, skip_separators(text, 1))

  if !width or width < 0 or !find(text, '^%a*%s*$', next_i) then return end

  return width
end

--- Reads a fill rule.
-- @param text [String]
-- @return [String/Nil `evenodd` or `nonzero`]
local function read_fill_rule(text)
  local rule = match(text, '^%s*(%a+)%s*$')

  if rule == 'evenodd' or rule == 'nonzero' then
    return rule
  end
end

--- The properties by name: the field of the state that each one sets and the reader of its
-- value, which returns nil for a value it does not understand.
const properties = {
  fill = { 'fill', read_paint },
  stroke = { 'stroke', read_paint },
  ['stroke-width'] = { 'stroke_width', read_stroke_width },
  opacity = { 'own_opacity', read_opacity },
  ['fill-opacity'] = { 'fill_opacity', read_opacity },
  ['stroke-opacity'] = { 'stroke_opacity', read_opacity },
  ['fill-rule'] = { 'fill_rule', read_fill_rule }
}

--- The patterns that find the end of a quoted CSS string, by its quote: the quote, an escape
-- or a line break.
const string_ends = { ['"'] = '["\\\n]', ['\''] = '[\'\\\n]' }

--- Finds the end of a quoted CSS string, which is its closing quote or a line break.
-- @param css [String]
-- @param start [Number position of the opening quote]
-- @return [Number/Nil the position after the string, nil when it runs to the end]
local function string_end(css, start)
  local ends = string_ends[sub(css, start, start)]
  local i = start + 1

  while true do
    local position = find(css, ends, i)

    if !position then return end

    if sub(css, position, position) != '\\' then
      return position + 1
    end

    i = position + 2
  end
end

--- Finds the next character of a set in CSS text, stepping over quoted strings.
-- @param css [String]
-- @param set [String a pattern of one character class that holds the characters and both quotes]
-- @param i [Number position to search from]
-- @return [Number/Nil the position of the character, nil when there is none outside of strings]
local function find_outside_strings(css, set, i)
  while true do
    local position = find(css, set, i)

    if !position or !string_ends[sub(css, position, position)] then
      return position
    end

    i = string_end(css, position)

    if !i then return end
  end
end

--- Reads a list of declarations, as in a `style` attribute or a block of a style sheet.
-- Unknown properties, values that are not understood and values marked with `!` (such as
-- `!important`) are left out; of a property declared twice, the later declaration counts.
-- @param text [String]
-- @return [Map field of the state to its value]
local function read_declarations(text)
  local declarations = {}
  local i, length = 1, #text

  while i <= length do
    local finish = find_outside_strings(text, '[;"\']', i) or length + 1
    local _, colon, name = find(text, '^%s*([%w%-]+)%s*:', i)
    local property = (colon and colon < finish) ? properties[lower(name)] : nil

    if property then
      local value_text = sub(text, colon + 1, finish - 1)
      local value = !find(value_text, '!', 1, true) ? property[2](value_text) : nil

      if value != nil then
        declarations[property[1]] = value
      end
    end

    i = finish + 1
  end

  return declarations
end

--- Applies the declarations of a bucket of a style sheet that outrank the declarations of the
-- sheet applied before them.
-- @param state [Map the state of the element]
-- @param ranks [Map field to the rank of the declaration that set it]
-- @param bucket [Map/Nil the bucket, with `values` and `orders` by field]
-- @param offset [Number added to the order of the rules of the bucket, by specificity]
local function cascade(state, ranks, bucket, offset)
  if !bucket then return end

  local orders = bucket.orders

  for field, value in pairs(bucket.values) do
    local rank = offset + orders[field]

    if rank > (ranks[field] or 0) then
      ranks[field] = rank
      state[field] = value
    end
  end
end

--- Applies the rules of a style sheet that select an element, by specificity (id over class
-- over type) and, within one, by the order of the rules.
-- @param state [Map the state of the element]
-- @param sheet [Map the style sheet]
-- @param name [String the name of the element]
-- @param attributes [Map]
local function apply_style_sheet(state, sheet, name, attributes)
  local ranks = {}
  local count = sheet.count

  cascade(state, ranks, sheet.types[name], 0)

  if attributes.class then
    for class_name in gmatch(attributes.class, '%S+') do
      cascade(state, ranks, sheet.classes[class_name], count)
    end
  end

  if attributes.id then
    cascade(state, ranks, sheet.ids[attributes.id], 2 * count)
  end
end

const root_state = {
  fill = named_colors.black,
  stroke = false,
  stroke_width = 1,
  opacity = 1,
  fill_opacity = 1,
  stroke_opacity = 1,
  fill_rule = 'nonzero',
  matrix = identity
}

--- Computes the state of an element from the state of its parent, its attributes and the
-- style sheet: the `style` attribute wins over the sheet, which wins over the presentation
-- attributes.
-- @param parent [Map]
-- @param name [String the name of the element]
-- @param attributes [Map]
-- @param sheet [Map/Nil the style sheet of the document]
-- @return [Map]
local function element_state(parent, name, attributes, sheet)
  local state = {
    fill = parent.fill,
    stroke = parent.stroke,
    stroke_width = parent.stroke_width,
    fill_opacity = parent.fill_opacity,
    stroke_opacity = parent.stroke_opacity,
    fill_rule = parent.fill_rule,
    own_opacity = 1,
    matrix = parent.matrix
  }

  for property_name, property in pairs(properties) do
    local text = attributes[property_name]
    local value = text and property[2](text)

    if value != nil then
      state[property[1]] = value
    end
  end

  if sheet then
    apply_style_sheet(state, sheet, name, attributes)
  end

  if attributes.style then
    for field, value in pairs(read_declarations(attributes.style)) do
      state[field] = value
    end
  end

  if attributes.transform then
    state.matrix = multiply(parent.matrix, read_transform(attributes.transform))
  end

  state.opacity = parent.opacity * state.own_opacity

  return state
end

--- Appends a point that is already transformed, skipping repeats and non-finite values.
-- @param poly [List<Number>]
-- @param x [Number]
-- @param y [Number]
local function add_raw(poly, x, y)
  if budget <= 0 or x != x or y != y or abs(x) == huge or abs(y) == huge then return end

  local count = #poly

  if count > 0 and poly[count - 1] == x and poly[count] == y then return end

  budget -= 1
  poly[count + 1] = x
  poly[count + 2] = y
end

--- Appends a point given in the coordinates of the element.
-- @param poly [List<Number>]
-- @param m [List<Number> the transform of the element]
-- @param x [Number]
-- @param y [Number]
local function add_point(poly, m, x, y)
  add_raw(poly, m[1] * x + m[3] * y + m[5], m[2] * x + m[4] * y + m[6])
end

--- Rounds a segment count up and keeps it between 1 and the maximum, also for NaN.
-- @param n [Number]
-- @return [Number]
local function clamp_segments(n)
  n = ceil(n)

  if n != n or n < 1 then
    return 1
  end

  return n > max_segments ? max_segments : n
end

--- Counts the segments that keep an arc of a circle within the tolerance.
-- @param radius [Number radius after the transform]
-- @param sweep [Number angle of the arc in radians]
-- @param tolerance [Number]
-- @return [Number]
local function arc_segments(radius, sweep, tolerance)
  local step = radius > tolerance ? 2 * acos(1 - tolerance / radius) : pi * 0.5

  return clamp_segments(abs(sweep) / step)
end

--- The largest factor by which a matrix stretches a length.
-- @param m [List<Number>]
-- @return [Number]
local function matrix_scale(m)
  local a, b, c, d = m[1], m[2], m[3], m[4]
  local sum = a * a + b * b + c * c + d * d
  local determinant = a * d - b * c

  return sqrt((sum + sqrt(max(sum * sum - 4 * determinant * determinant, 0))) * 0.5)
end

--- Appends the points of an arc of an ellipse.
-- @param poly [List<Number>]
-- @param m [List<Number> the transform of the element]
-- @param cx [Number center]
-- @param cy [Number]
-- @param rx [Number radii]
-- @param ry [Number]
-- @param cos_phi [Number cosine of the rotation of the ellipse]
-- @param sin_phi [Number sine of the rotation]
-- @param theta [Number start angle in radians]
-- @param delta [Number angle of the arc, negative for the other direction]
-- @param tolerance [Number]
-- @param first [Number 0 to include the start point, 1 to leave it out]
local function add_ellipse(poly, m, cx, cy, rx, ry, cos_phi, sin_phi, theta, delta, tolerance, first)
  local n = arc_segments(max(rx, ry) * matrix_scale(m), delta, tolerance)

  for k = first, n do
    local angle = theta + delta * k / n
    local ex, ey = rx * cos(angle), ry * sin(angle)

    add_point(poly, m, cx + cos_phi * ex - sin_phi * ey, cy + sin_phi * ex + cos_phi * ey)
  end
end

--- Appends an elliptical arc given by its end points, as the `A` path command describes it.
-- @param poly [List<Number>]
-- @param m [List<Number> the transform of the element]
-- @param x1 [Number start point]
-- @param y1 [Number]
-- @param rx [Number radii]
-- @param ry [Number]
-- @param angle [Number rotation of the ellipse in degrees]
-- @param large [Boolean whether the arc is the longer one]
-- @param sweep [Boolean whether the arc runs in the direction of growing angles]
-- @param x2 [Number end point]
-- @param y2 [Number]
-- @param tolerance [Number]
local function add_arc(poly, m, x1, y1, rx, ry, angle, large, sweep, x2, y2, tolerance)
  if x1 == x2 and y1 == y2 then return end

  rx, ry = abs(rx), abs(ry)

  if rx == 0 or ry == 0 then
    add_point(poly, m, x2, y2)

    return
  end

  local phi = rad(angle % 360)
  local cos_phi, sin_phi = cos(phi), sin(phi)
  local dx, dy = (x1 - x2) * 0.5, (y1 - y2) * 0.5
  local x1p = cos_phi * dx + sin_phi * dy
  local y1p = cos_phi * dy - sin_phi * dx
  local lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)

  if lambda > 1 then
    local scale = sqrt(lambda)

    rx *= scale
    ry *= scale
  end

  local rx2, ry2 = rx * rx, ry * ry
  local cross = rx2 * y1p * y1p + ry2 * x1p * x1p
  local coefficient = sqrt(max((rx2 * ry2 - cross) / cross, 0))

  if large == sweep then
    coefficient = -coefficient
  end

  local cxp = coefficient * rx * y1p / ry
  local cyp = -coefficient * ry * x1p / rx
  local theta = atan2((y1p - cyp) / ry, (x1p - cxp) / rx)
  local delta = atan2((-y1p - cyp) / ry, (-x1p - cxp) / rx) - theta

  if sweep and delta < 0 then
    delta += 2 * pi
  elseif !sweep and delta > 0 then
    delta -= 2 * pi
  end

  add_ellipse(poly, m, cos_phi * cxp - sin_phi * cyp + (x1 + x2) * 0.5, sin_phi * cxp + cos_phi * cyp + (y1 + y2) * 0.5,
    rx, ry, cos_phi, sin_phi, theta, delta, tolerance, 1)
end

--- Appends a cubic Bézier curve whose control points are already transformed. The number of
-- segments follows from the bound on the distance between a curve and its chords.
-- @param poly [List<Number>]
-- @param x0 [Number start point]
-- @param y0 [Number]
-- @param x1 [Number first control point]
-- @param y1 [Number]
-- @param x2 [Number second control point]
-- @param y2 [Number]
-- @param x3 [Number end point]
-- @param y3 [Number]
-- @param tolerance [Number]
local function add_cubic(poly, x0, y0, x1, y1, x2, y2, x3, y3, tolerance)
  local ax, ay = x0 - 2 * x1 + x2, y0 - 2 * y1 + y2
  local bx, by = x1 - 2 * x2 + x3, y1 - 2 * y2 + y3
  local n = clamp_segments(sqrt(0.75 * sqrt(max(ax * ax + ay * ay, bx * bx + by * by)) / tolerance))

  for k = 1, n do
    local t = k / n
    local u = 1 - t
    local w0, w1, w2, w3 = u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t

    add_raw(poly, w0 * x0 + w1 * x1 + w2 * x2 + w3 * x3, w0 * y0 + w1 * y1 + w2 * y2 + w3 * y3)
  end
end

--- Appends a quadratic Bézier curve whose control points are already transformed.
-- @param poly [List<Number>]
-- @param x0 [Number start point]
-- @param y0 [Number]
-- @param x1 [Number control point]
-- @param y1 [Number]
-- @param x2 [Number end point]
-- @param y2 [Number]
-- @param tolerance [Number]
local function add_quadratic(poly, x0, y0, x1, y1, x2, y2, tolerance)
  local ax, ay = x0 - 2 * x1 + x2, y0 - 2 * y1 + y2
  local n = clamp_segments(sqrt(0.25 * sqrt(ax * ax + ay * ay) / tolerance))

  for k = 1, n do
    local t = k / n
    local u = 1 - t
    local w0, w1, w2 = u * u, 2 * u * t, t * t

    add_raw(poly, w0 * x0 + w1 * x1 + w2 * x2, w0 * y0 + w1 * y1 + w2 * y2)
  end
end

--- Keeps a subpath that has at least two points.
-- @param polygons [List<List<Number>>]
-- @param poly [List<Number>/Nil]
-- @param closed [Boolean]
local function finish_polygon(polygons, poly, closed)
  if poly and #poly >= 4 then
    poly.closed = closed
    polygons[#polygons + 1] = poly
  end
end

--- Reads the arguments of a path command into `arguments`. The two flags of an arc are
-- single characters that need no separator.
-- @param d [String path data]
-- @param i [Number position to start at]
-- @param count [Number how many arguments the command takes]
-- @param arc [Boolean whether the command is an arc]
-- @return [Number/Nil the position after the arguments, nil when they are incomplete]
local function read_arguments(d, i, count, arc)
  for k = 1, count do
    i = skip_separators(d, i)

    if arc and (k == 4 or k == 5) then
      local flag = sub(d, i, i)

      if flag != '0' and flag != '1' then return end

      arguments[k] = flag == '1'
      i += 1
    else
      local value, next_i = read_number(d, i)

      if !value then return end

      arguments[k] = value
      i = next_i
    end
  end

  return i
end

--- Flattens path data into its subpaths.
-- @param d [String path data]
-- @param m [List<Number> the transform of the element]
-- @param tolerance [Number]
-- @return [List<List<Number>> the subpaths]
local function path_polygons(d, m, tolerance)
  local polygons = {}
  local length = #d
  local i = 1
  local command, poly
  local x, y, start_x, start_y = 0, 0, 0, 0
  local control_x, control_y, control_kind = 0, 0, nil
  local args = arguments

  while true do
    i = skip_separators(d, i)

    if i > length then break end

    local char = sub(d, i, i)

    if argument_counts[char] then
      command = char
      i += 1
    elseif !command then
      break
    end

    local upper = string.upper(command)
    local relative = command != upper
    local base_x, base_y = relative ? x : 0, relative ? y : 0

    if upper == 'Z' then
      finish_polygon(polygons, poly, true)
      poly = nil
      x, y = start_x, start_y
      control_kind = nil
      command = nil

      continue
    end

    i = read_arguments(d, i, argument_counts[command], upper == 'A')

    if !i then break end

    if upper == 'M' then
      finish_polygon(polygons, poly, false)
      poly = {}
      x, y = base_x + args[1], base_y + args[2]
      start_x, start_y = x, y
      add_point(poly, m, x, y)
      command = relative ? 'l' : 'L'
      control_kind = nil

      continue
    end

    if !poly then
      poly = {}
      add_point(poly, m, x, y)
    end

    local kind

    if upper == 'L' then
      x, y = base_x + args[1], base_y + args[2]
      add_point(poly, m, x, y)
    elseif upper == 'H' then
      x = base_x + args[1]
      add_point(poly, m, x, y)
    elseif upper == 'V' then
      y = base_y + args[1]
      add_point(poly, m, x, y)
    elseif upper == 'C' or upper == 'S' then
      local x1, y1, rest = x, y, 0

      if upper == 'C' then
        x1, y1, rest = base_x + args[1], base_y + args[2], 2
      elseif control_kind == 'C' then
        x1, y1 = 2 * x - control_x, 2 * y - control_y
      end

      local x2, y2 = base_x + args[rest + 1], base_y + args[rest + 2]
      local x3, y3 = base_x + args[rest + 3], base_y + args[rest + 4]

      add_cubic(poly, m[1] * x + m[3] * y + m[5], m[2] * x + m[4] * y + m[6],
        m[1] * x1 + m[3] * y1 + m[5], m[2] * x1 + m[4] * y1 + m[6],
        m[1] * x2 + m[3] * y2 + m[5], m[2] * x2 + m[4] * y2 + m[6],
        m[1] * x3 + m[3] * y3 + m[5], m[2] * x3 + m[4] * y3 + m[6], tolerance)
      x, y, control_x, control_y, kind = x3, y3, x2, y2, 'C'
    elseif upper == 'Q' or upper == 'T' then
      local x1, y1, rest = x, y, 0

      if upper == 'Q' then
        x1, y1, rest = base_x + args[1], base_y + args[2], 2
      elseif control_kind == 'Q' then
        x1, y1 = 2 * x - control_x, 2 * y - control_y
      end

      local x2, y2 = base_x + args[rest + 1], base_y + args[rest + 2]

      add_quadratic(poly, m[1] * x + m[3] * y + m[5], m[2] * x + m[4] * y + m[6],
        m[1] * x1 + m[3] * y1 + m[5], m[2] * x1 + m[4] * y1 + m[6],
        m[1] * x2 + m[3] * y2 + m[5], m[2] * x2 + m[4] * y2 + m[6], tolerance)
      x, y, control_x, control_y, kind = x2, y2, x1, y1, 'Q'
    else
      local x2, y2 = base_x + args[6], base_y + args[7]

      add_arc(poly, m, x, y, args[1], args[2], args[3], args[4], args[5], x2, y2, tolerance)
      x, y = x2, y2
    end

    control_kind = kind
  end

  finish_polygon(polygons, poly, false)

  return polygons
end

--- Reads the coordinate list of a `polyline` or `polygon`.
-- @param attributes [Map]
-- @param m [List<Number> the transform of the element]
-- @param closed [Boolean]
-- @return [List<List<Number>>]
local function point_list_polygons(attributes, m, closed)
  local polygons = {}
  local values = {}
  local count = read_numbers(attributes.points or '', values, max_points)
  local poly = {}

  for k = 1, count - 1, 2 do
    add_point(poly, m, values[k], values[k + 1])
  end

  finish_polygon(polygons, poly, closed)

  return polygons
end

--- Builds the polygons of an ellipse, closed.
-- @param m [List<Number> the transform of the element]
-- @param cx [Number/Nil center]
-- @param cy [Number/Nil]
-- @param rx [Number/Nil radii]
-- @param ry [Number/Nil]
-- @param tolerance [Number]
-- @return [List<List<Number>> empty unless both radii are positive]
local function ellipse_polygons(m, cx, cy, rx, ry, tolerance)
  local polygons = {}

  if rx and ry and rx > 0 and ry > 0 then
    local poly = {}

    add_ellipse(poly, m, cx or 0, cy or 0, rx, ry, 1, 0, 0, 2 * pi, tolerance, 0)
    finish_polygon(polygons, poly, true)
  end

  return polygons
end

--- Builds the polygon of a `rect`, with rounded corners when `rx` or `ry` is set. A radius
-- that is missing takes the value of the other, and both are limited to half of the side.
-- @param attributes [Map]
-- @param m [List<Number> the transform of the element]
-- @param tolerance [Number]
-- @return [List<List<Number>>]
local function rect_polygons(attributes, m, tolerance)
  local polygons = {}
  local x, y = read_length(attributes.x) or 0, read_length(attributes.y) or 0
  local w, h = read_length(attributes.width), read_length(attributes.height)

  if !w or !h or w <= 0 or h <= 0 then
    return polygons
  end

  local rx, ry = read_length(attributes.rx), read_length(attributes.ry)

  rx = (rx and rx >= 0) ? rx : nil
  ry = (ry and ry >= 0) ? ry : nil
  rx = math.min(rx or ry or 0, w * 0.5)
  ry = math.min(ry or rx, h * 0.5)

  local poly = {}

  if rx > 0 and ry > 0 then
    local quarter = pi * 0.5

    add_ellipse(poly, m, x + w - rx, y + ry, rx, ry, 1, 0, -quarter, quarter, tolerance, 0)
    add_ellipse(poly, m, x + w - rx, y + h - ry, rx, ry, 1, 0, 0, quarter, tolerance, 0)
    add_ellipse(poly, m, x + rx, y + h - ry, rx, ry, 1, 0, quarter, quarter, tolerance, 0)
    add_ellipse(poly, m, x + rx, y + ry, rx, ry, 1, 0, pi, quarter, tolerance, 0)
  else
    add_point(poly, m, x, y)
    add_point(poly, m, x + w, y)
    add_point(poly, m, x + w, y + h)
    add_point(poly, m, x, y + h)
  end

  finish_polygon(polygons, poly, true)

  return polygons
end

--- Builds the polygons of a shape element, by element name.
const shape_builders = {
  path = |attributes, m, tolerance| -> path_polygons(attributes.d or '', m, tolerance),
  rect = rect_polygons,
  circle = function(attributes, m, tolerance)
    local r = read_length(attributes.r)

    return ellipse_polygons(m, read_length(attributes.cx), read_length(attributes.cy), r, r, tolerance)
  end,
  ellipse = function(attributes, m, tolerance)
    return ellipse_polygons(m, read_length(attributes.cx), read_length(attributes.cy), read_length(attributes.rx),
      read_length(attributes.ry), tolerance)
  end,
  line = function(attributes, m)
    local polygons, poly = {}, {}

    add_point(poly, m, read_length(attributes.x1) or 0, read_length(attributes.y1) or 0)
    add_point(poly, m, read_length(attributes.x2) or 0, read_length(attributes.y2) or 0)
    finish_polygon(polygons, poly, false)

    return polygons
  end,
  polyline = |attributes, m| -> point_list_polygons(attributes, m, false),
  polygon = |attributes, m| -> point_list_polygons(attributes, m, true)
}

const containers = { svg = true, g = true }

--- Makes the color of a paint at an opacity.
-- @param paint [List<Number>/Boolean]
-- @param opacity [Number 0 to 1]
-- @return [Color/Nil nil for no paint or an invisible one]
local function paint_color(paint, opacity)
  local alpha = math.Round(opacity * 255)

  if !paint or alpha <= 0 then return end

  return Color(paint[1], paint[2], paint[3], alpha)
end

--- Finds the end of a tag, skipping over `>` inside of quoted attribute values.
-- @param source [String]
-- @param i [Number position inside of the tag]
-- @return [Number/Nil position of the `>`]
local function find_tag_end(source, i)
  while true do
    local position = find(source, '[>"\']', i)

    if !position then return end

    local char = sub(source, position, position)

    if char == '>' then
      return position
    end

    local closing = find(source, char, position + 1, true)

    if !closing then return end

    i = closing + 1
  end
end

--- Finds the next element tag, skipping comments, CDATA sections, declarations and
-- processing instructions.
-- @param source [String]
-- @param i [Number position to search from]
-- @return [Number position after the tag, Boolean whether it is a closing tag, String the
--   name without a namespace prefix, String the text between the name and the end, Boolean
--   whether it closes itself; nothing when there is no further tag]
local function next_tag(source, i)
  while true do
    local start = find(source, '<', i, true)

    if !start then return end

    local second = sub(source, start + 1, start + 1)
    local terminator, skip_from = '>', start + 2

    if sub(source, start + 1, start + 3) == '!--' then
      terminator, skip_from = '-->', start + 4
    elseif sub(source, start + 1, start + 8) == '![CDATA[' then
      terminator, skip_from = ']]>', start + 9
    elseif second == '?' then
      terminator = '?>'
    elseif second != '!' then
      local finish = find_tag_end(source, start + 1)

      if !finish then return end

      local closing = second == '/'
      local _, name_end, name = find(source, '^([%w_:%-%.]+)', closing ? start + 2 : start + 1)

      if name then
        return finish + 1, closing, match(name, '[^:]*$'), sub(source, name_end + 1, finish - 1),
          sub(source, finish - 1, finish - 1) == '/'
      end

      terminator, skip_from = nil, finish + 1
    end

    if terminator then
      local _, finish = find(source, terminator, skip_from, true)

      if !finish then return end

      skip_from = finish + 1
    end

    i = skip_from
  end
end

--- Reads the attributes of a tag, in time linear in its length: every name followed by `=` and
-- a quoted value. A name without one is passed over.
-- @param body [String the text of the tag after its name]
-- @return [Map attribute name to value]
local function read_attributes(body)
  local attributes = {}
  local i = 1

  while true do
    local _, name_end, name = find(body, '([%w_:%-%.]+)', i)

    if !name_end then break end

    local _, quote_at, quote = find(body, '^%s*=%s*(["\'])', name_end + 1)

    if quote_at then
      local closing = find(body, quote, quote_at + 1, true)

      if closing then
        attributes[name] = sub(body, quote_at + 1, closing - 1)
        i = closing + 1
      else
        i = quote_at + 1
      end
    else
      i = name_end + 1
    end
  end

  return attributes
end

--- Replaces each comment of a style sheet with a space, leaving quoted strings as they are; an
-- unterminated comment runs to the end.
-- @param css [String]
-- @return [String]
local function strip_css_comments(css)
  if !find(css, '/*', 1, true) then
    return css
  end

  local parts, i, from = {}, 1, 1

  while true do
    local start = find_outside_strings(css, '[/"\']', i)

    if !start then
      parts[#parts + 1] = sub(css, from)

      break
    end

    if sub(css, start + 1, start + 1) == '*' then
      parts[#parts + 1] = sub(css, from, start - 1)

      local _, finish = find(css, '*/', start + 2, true)

      if !finish then break end

      from = finish + 1
      i = from
    else
      i = start + 1
    end
  end

  return concat(parts, ' ')
end

--- Finds the end of a block of a style sheet, counting the blocks nested in it and stepping
-- over quoted strings.
-- @param css [String]
-- @param i [Number position after the `{` that opens the block]
-- @return [Number position of the `}` that closes it, or one past the end of the text for a
--   block that is not closed]
local function block_end(css, i)
  local depth = 1

  while true do
    local position = find_outside_strings(css, '[{}"\']', i)

    if !position then
      return #css + 1
    end

    if sub(css, position, position) == '{' then
      depth += 1
    else
      depth -= 1

      if depth == 0 then
        return position
      end
    end

    i = position + 1
  end
end

--- The buckets of a style sheet by the first character of a selector.
const selector_buckets = { ['.'] = 'classes', ['#'] = 'ids', [''] = 'types' }

--- Adds a rule to a style sheet. Each selector of the list that is a class, an id or a type
-- gets the declarations of the rule in its bucket; other selectors are left out. A rule counts
-- in the order of the sheet only when it has such a selector and a declaration.
-- @param sheet [Map]
-- @param selectors [String the selector list]
-- @param declarations [Map field to value]
local function add_rule(sheet, selectors, declarations)
  if next(declarations) == nil then return end

  local order = sheet.count + 1

  for selector in gmatch(selectors, '[^,]+') do
    local kind, name = match(selector, '^%s*([%.#]?)([%a_%-][%w_%-]*)%s*$')

    if kind then
      sheet.count = order

      local buckets = sheet[selector_buckets[kind]]
      local bucket = buckets[name]

      if !bucket then
        bucket = { values = {}, orders = {} }
        buckets[name] = bucket
      end

      local values, orders = bucket.values, bucket.orders

      for field, value in pairs(declarations) do
        values[field] = value
        orders[field] = order
      end
    end
  end
end

--- Reads the rules of a style sheet into a sheet. At-rules are skipped, with their blocks;
-- quoted strings are stepped over.
-- @param sheet [Map]
-- @param css [String]
local function read_rules(sheet, css)
  css = strip_css_comments(css)

  local i = 1

  while true do
    local start = find(css, '%S', i)

    if !start then break end

    if sub(css, start, start) == '@' then
      local position = find_outside_strings(css, '[;{"\']', start)

      if !position then break end

      i = sub(css, position, position) == ';' ? position + 1 : block_end(css, position + 1) + 1
    else
      local open = find_outside_strings(css, '[{"\']', start)

      if !open then break end

      local close = block_end(css, open + 1)

      add_rule(sheet, sub(css, start, open - 1), read_declarations(sub(css, open + 1, close - 1)))
      i = close + 1
    end
  end
end

--- Reads the character data of an element: CDATA sections give their contents and comments
-- are left out.
-- @param text [String the text between the tags of the element]
-- @return [String]
local function character_data(text)
  if !find(text, '<!', 1, true) then
    return text
  end

  local parts, i = {}, 1

  while true do
    local start = find(text, '<!', i, true)

    if !start then
      parts[#parts + 1] = sub(text, i)

      break
    end

    parts[#parts + 1] = sub(text, i, start - 1)

    if sub(text, start + 2, start + 8) == '[CDATA[' then
      local close = find(text, ']]>', start + 9, true)

      if !close then break end

      parts[#parts + 1] = sub(text, start + 9, close - 1)
      i = close + 3
    elseif sub(text, start + 2, start + 3) == '--' then
      local _, close = find(text, '-->', start + 4, true)

      if !close then break end

      i = close + 1
    else
      parts[#parts + 1] = '<!'
      i = start + 2
    end
  end

  return concat(parts)
end

--- Finds the closing tag of a `style` element, stepping over CDATA sections and comments.
-- @param source [String]
-- @param i [Number position after the opening tag]
-- @return [Number position of the `<` of the closing tag, Number the position after it;
--   nothing when the element is not closed]
local function style_end(source, i)
  while true do
    local start = find(source, '<', i, true)

    if !start then return end

    if sub(source, start + 1, start + 8) == '![CDATA[' then
      local close = find(source, ']]>', start + 9, true)

      if !close then return end

      i = close + 3
    elseif sub(source, start + 1, start + 3) == '!--' then
      local _, close = find(source, '-->', start + 4, true)

      if !close then return end

      i = close + 1
    else
      local _, finish, name = find(source, '^</([%w_:%-%.]+)%s*>', start)

      if finish and match(name, '[^:]*$') == 'style' then
        return start, finish + 1
      end

      i = start + 1
    end
  end
end

--- Reads the style sheets of a document, the contents of all of its `style` elements in
-- document order, into one sheet: buckets of declarations by type, class and id, with the
-- order of the rule that set each field last.
-- @param source [String SVG source text]
-- @return [Map/Nil the sheet, nil when no rule has both a class, id or type selector and a
--   declaration the reader takes]
local function read_style_sheet(source)
  local sheet = { count = 0, types = {}, classes = {}, ids = {} }
  local i = 1

  while true do
    local next_i, closing, name, _, self_closing = next_tag(source, i)

    if !next_i then break end

    i = next_i

    if name == 'style' and !closing and !self_closing then
      local finish

      finish, i = style_end(source, next_i)

      if !finish then break end

      read_rules(sheet, character_data(sub(source, next_i, finish - 1)))
    end
  end

  return sheet.count > 0 ? sheet : nil
end

--- Reads the view box of an `svg` element: its `viewBox`, else `0 0 width height`, else
-- `0 0 300 150`.
-- @param attributes [Map]
-- @return [Number x, Number y, Number width, Number height]
local function view_box_of(attributes)
  local values = {}

  if attributes.viewBox and read_numbers(attributes.viewBox, values, 4) == 4 and values[3] > 0 and values[4] > 0 then
    return values[1], values[2], values[3], values[4]
  end

  local w, h = read_length(attributes.width), read_length(attributes.height)

  return 0, 0, (w and w > 0) ? w : default_width, (h and h > 0) ? h : default_height
end

--- Reads the view box of a document without reading its shapes.
-- @param source [String SVG source text]
-- @return [Number x, Number y, Number width, Number height]
function Shadow.Svg.read_view_box(source)
  local i = 1

  while true do
    local next_i, closing, name, body = next_tag(source, i)

    if !next_i then break end

    if !closing and name == 'svg' then
      return view_box_of(read_attributes(body))
    end

    i = next_i
  end

  return 0, 0, default_width, default_height
end

--- Reads a document into shapes. Each shape holds `polygons`, a list of flat lists of
-- coordinates (`{ x1, y1, x2, y2, ... }`) in the user units of the root `svg` element with
-- every transform applied, each with the field `closed` set when the subpath was closed;
-- `fill` and `stroke`, a `Color` with the opacities multiplied into its alpha or nil;
-- `stroke_width` in the same units; and `fill_rule`. The view box is that of the first `svg`
-- element.
-- ```
-- local document = Shadow.Svg.parse('<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="10"/></svg>', 0.05)
-- print(#document.shapes, document.view_w)
-- ```
-- @param source [String SVG source text]
-- @param tolerance=0.1 [Number largest distance between a curve and its segments, in user units]
-- @return [Map with view_x, view_y, view_w, view_h (Number) and shapes (List<Map>)]
function Shadow.Svg.parse(source, tolerance)
  tolerance = (tolerance and tolerance > 0) ? tolerance : 0.1
  budget = max_points

  local shapes = {}
  local stack = { root_state }
  local skip = 0
  local i = 1
  local view_x, view_y, view_w, view_h
  local sheet = find(source, 'style', 1, true) ? read_style_sheet(source) : nil

  while true do
    local next_i, closing, name, body, self_closing = next_tag(source, i)

    if !next_i then break end

    i = next_i

    if closing then
      if skip > 0 then
        skip -= 1
      elseif #stack > 1 then
        stack[#stack] = nil
      end
    elseif skip > 0 then
      if !self_closing then
        skip += 1
      end
    elseif containers[name] then
      local attributes = read_attributes(body)

      if name == 'svg' and !view_w then
        view_x, view_y, view_w, view_h = view_box_of(attributes)
      end

      if !self_closing then
        stack[#stack + 1] = element_state(stack[#stack], name, attributes, sheet)
      end
    elseif shape_builders[name] then
      local attributes = read_attributes(body)
      local state = element_state(stack[#stack], name, attributes, sheet)
      local m = state.matrix
      local fill = paint_color(state.fill, state.opacity * state.fill_opacity)
      local stroke_width = state.stroke_width * sqrt(abs(m[1] * m[4] - m[2] * m[3]))
      local stroke = stroke_width > 0 and paint_color(state.stroke, state.opacity * state.stroke_opacity) or nil

      if fill or stroke then
        local polygons = shape_builders[name](attributes, m, tolerance)

        if polygons[1] then
          shapes[#shapes + 1] = {
            polygons = polygons,
            fill = fill,
            stroke = stroke,
            stroke_width = stroke_width,
            fill_rule = state.fill_rule
          }
        end
      end

      if !self_closing then
        skip = 1
      end
    elseif !self_closing then
      skip = 1
    end
  end

  if !view_w then
    view_x, view_y, view_w, view_h = 0, 0, default_width, default_height
  end

  return { view_x = view_x, view_y = view_y, view_w = view_w, view_h = view_h, shapes = shapes }
end
