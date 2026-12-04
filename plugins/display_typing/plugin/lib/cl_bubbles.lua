--- The typing bubbles of the Display Typing plugin: one for every player nearby whom the
-- server has reported as typing.
-- A bubble shows three animated dots, the name of the player as the viewer knows it, the
-- kind of speech and, if the text may be shown, the last lines of the text. While the head
-- of the player is on screen the bubble sits above it; otherwise it is held at the edge of
-- the screen in the direction of the player, with a pointer that way, and a player who is
-- behind the viewer ends up at the bottom. Bubbles fade in and out, ease towards their place
-- and size, and are moved apart when several of them would overlap, and off the target ID
-- that the local player is shown. A bubble is hidden when the player is dead, not drawn or
-- out of range, and when a wall is in the way unless the 'display_typing_through_walls'
-- config is enabled.
--
-- Themes restyle the bubbles with the 'typing_bubble_name', 'typing_bubble_kind' and
-- 'typing_bubble_text' fonts, the 'typing_bubble_background', 'typing_bubble_text' and
-- 'typing_bubble_accent' colors, the 'typing_bubble_width' (of the live text),
-- 'typing_bubble_lines', 'typing_bubble_padding', 'typing_bubble_rounding',
-- 'typing_bubble_margin' (to the edges of the screen), 'typing_bubble_pointer',
-- 'typing_bubble_spacing', 'typing_bubble_gap' (between bubbles) and 'typing_bubble_dot'
-- options, or draw them entirely on their own from the `PaintTypingBubble` theme hook.

if !DisplayTyping then
  PLUGIN:set_global('DisplayTyping')
end

local max, min, abs, exp, sin = math.max, math.min, math.abs, math.exp, math.sin
local clamp, round, scale = math.Clamp, math.Round, math.scale
local get_text_size = surface.GetTextSize
local simple_text = draw.SimpleText
const rounded_box = Shadow.rounded_box
local get_font, get_color, get_option = Theme.get_font, Theme.get_color, Theme.get_option
local hop_scale = math.pi / 0.45

local bubbles = DisplayTyping.bubbles or {}
DisplayTyping.bubbles = bubbles

DisplayTyping.fade_start = 0.6
DisplayTyping.sight_grace = 0.6
DisplayTyping.sight_interval = 0.15
DisplayTyping.behind_bias = 0.5
DisplayTyping.tail_length = 200

local bubble_count = 0
local metrics = {}
local view = {}
local listed = {}
local triangle = { { x = 0, y = 0 }, { x = 0, y = 0 }, { x = 0, y = 0 } }
local ignored_first, ignored_second
local trace_result = {}
local metrics_dirty = true
local lifted_position = Vector()
local view_offset = Vector()
local accent_color = Color(255, 255, 255)
local text_color = Color(255, 255, 255)
local background_color = Color(0, 0, 0)
local dot_color = Color(255, 255, 255)
local caret_color = Color(255, 255, 255)

--- Decides whether an entity blocks the line of sight to a typing player. Players, NPCs,
-- ragdolls, weapons and the vehicles the two players sit in do not.
-- @param entity [Entity entity the trace has run into]
-- @return [Boolean true if the entity is in the way]
local function blocks_sight(entity)
  if entity == ignored_first or entity == ignored_second then
    return false
  end

  return !(entity:IsPlayer() or entity:IsNPC() or entity:IsRagdoll() or entity:IsWeapon())
end

local trace_data = {
  mask = MASK_VISIBLE,
  filter = blocks_sight,
  output = trace_result
}

--- Copies a color into one of the colors that are kept for drawing, at an opacity, so that
-- drawing a bubble does not create colors every frame.
-- @param target [Color color to write to]
-- @param source [Color color to copy]
-- @param alpha [Number opacity from 0 to 255]
-- @return [Color the target]
local function tint(target, source, alpha)
  target.r, target.g, target.b, target.a = source.r, source.g, source.b, alpha

  return target
end

--- Moves a value towards its goal by a share of the remaining difference that does not
-- depend on the frame rate.
-- @param value [Number current value]
-- @param goal [Number value to move towards]
-- @param delta [Number seconds since the last frame]
-- @param speed [Number how fast to move; about that many times per second the remaining
--   difference shrinks to a third]
-- @return [Number]
local function approach(value, goal, delta, speed)
  return value + (goal - value) * (1 - exp(-delta * speed))
end

--- Orders bubbles by age, so that the ones that have been around longer keep their place
-- when bubbles are moved apart.
-- @param a [Map bubble]
-- @param b [Map bubble]
-- @return [Boolean true if a was created before b]
local function by_order(a, b)
  return a.order < b.order
end

--- Draws a filled triangle.
-- @param x1 [Number x of the first corner]
-- @param y1 [Number y of the first corner]
-- @param x2 [Number x of the second corner, clockwise from the first]
-- @param y2 [Number y of the second corner]
-- @param x3 [Number x of the third corner]
-- @param y3 [Number y of the third corner]
-- @param color [Color]
local function draw_triangle(x1, y1, x2, y2, x3, y3, color)
  triangle[1].x, triangle[1].y = x1, y1
  triangle[2].x, triangle[2].y = x2, y2
  triangle[3].x, triangle[3].y = x3, y3

  surface.SetDrawColor(color.r, color.g, color.b, color.a)
  draw.NoTexture()
  surface.DrawPoly(triangle)
end

--- Wraps the end of a text into lines that fit a width, keeping only the last lines. The
-- sizes are measured directly rather than through `util.text_size`, which would remember
-- every state of a text that changes with each key press.
-- @param text [String text to wrap]
-- @param font [String font name]
-- @param width [Number maximum width of a line in pixels]
-- @param max_lines [Number how many lines to keep, counted from the end]
-- @return [List<Map> lines as { text, w } tables, or nil if there is nothing to show,
--   Number width of the widest line, Number height of a line]
local function wrap_tail(text, font, width, max_lines)
  local length = utf8.len(text)

  if !length or max_lines < 1 or width <= 0 then return end

  local cut = false
  local limit = DisplayTyping.tail_length

  if length > limit then
    text = text:utf8sub(length - limit + 1, length)
    cut = true
  end

  surface.SetFont(font)

  local pieces = {}
  local current = ''

  for word in text:gmatch('%S+') do
    local candidate = current == '' and word or current..' '..word

    if get_text_size(candidate) <= width then
      current = candidate
    else
      if current != '' then
        pieces[#pieces + 1] = current
      end

      current = word

      local current_width = get_text_size(current)

      while current_width > width do
        local keep = max(math.floor(utf8.len(current) * width / current_width), 1)
        local part = current:utf8sub(1, keep)

        while keep > 1 and get_text_size(part) > width do
          keep -= 1
          part = current:utf8sub(1, keep)
        end

        pieces[#pieces + 1] = part

        current = current:utf8sub(keep + 1)
        current_width = get_text_size(current)
      end
    end
  end

  if current != '' then
    pieces[#pieces + 1] = current
  end

  local piece_count = #pieces

  if piece_count == 0 then return end

  local first = max(piece_count - max_lines + 1, 1)

  if first > 1 or cut then
    pieces[first] = DisplayTyping.placeholder..pieces[first]
  end

  local lines = {}
  local widest, line_height = 0, 0

  for i = first, piece_count do
    local piece = pieces[i]
    local w, h = get_text_size(piece)

    lines[#lines + 1] = { text = piece, w = w }

    widest = max(widest, w)
    line_height = max(line_height, h)
  end

  return lines, widest, line_height
end

--- Creates or updates the typing bubble of a player with what the server has sent about
-- them. A bubble that was fading out comes back.
-- @param index [Number entity index of the typing player]
-- @param text [String the text being typed, or its outline]
-- @param exact [Boolean true if the text is what the player is typing rather than its
--   outline]
function DisplayTyping:update_bubble(index, text, exact)
  if !isnumber(index) or !isstring(text) then return end

  local bubble = bubbles[index]

  if !bubble then
    bubble_count += 1

    bubble = {
      index = index,
      order = bubble_count,
      alpha = 0,
      phase = math.Rand(0, 1)
    }

    bubbles[index] = bubble
  end

  bubble.text = text
  bubble.exact = exact == true
  bubble.typing = true
  bubble.stale = true
end

--- Marks the typing bubble of a player as finished, which makes it fade out and go away.
-- @param index [Number entity index of the player]
function DisplayTyping:stop_bubble(index)
  local bubble = bubbles[index]

  if bubble then
    bubble.typing = false
  end
end

--- Checks whether the local player has a clear line of sight to a typing player. The trace
-- is repeated every `sight_interval` seconds for each bubble, and a line of sight that has
-- been lost still counts for `sight_grace` seconds, so that bubbles do not flicker when
-- something passes in between. Always true if the 'display_typing_through_walls' config is
-- enabled.
-- @param bubble [Map the bubble of the typing player]
-- @param target [Player the typing player]
-- @param position [Vector position of the head of the typing player]
-- @param now [Number RealTime() of the frame]
-- @return [Boolean]
function DisplayTyping:has_sight(bubble, target, position, now)
  if Config.get('display_typing_through_walls') then
    return true
  end

  if now >= (bubble.next_trace or 0) then
    bubble.next_trace = now + self.sight_interval

    ignored_first = PLAYER:InVehicle() and PLAYER:GetVehicle() or nil
    ignored_second = target:InVehicle() and target:GetVehicle() or nil

    trace_data.start = view.eyes
    trace_data.endpos = position

    util.TraceLine(trace_data)

    if !trace_result.Hit then
      bubble.seen_at = now
    end
  end

  return bubble.seen_at != nil and now - bubble.seen_at <= self.sight_grace
end

--- Brings a bubble up to date with its player for the frame: finds the player, works out
-- the kind of speech again if the text has changed, refreshes the name and the position
-- of the head, and decides how visible the bubble should be.
-- @param bubble [Map]
-- @param now [Number RealTime() of the frame]
-- @return [Number opacity the bubble should have, from 0 (hidden) to 1; it falls off over
--   the last part of the range]
function DisplayTyping:watch_bubble(bubble, now)
  bubble.fresh = false

  local target = bubble.target

  if !IsValid(target) then
    target = Entity(bubble.index)

    if !IsValid(target) or !target:IsPlayer() then
      bubble.target = nil

      return 0
    end

    bubble.target = target
  end

  if bubble.stale then
    bubble.stale = false
    bubble.kind = self:get_kind(target, bubble.text)
    bubble.dirty = true
  end

  if now >= (bubble.next_name or 0) then
    bubble.next_name = now + 0.5

    bubble.name = tostring(target:name())
  end

  if !target:Alive() or target:IsDormant() then
    return 0
  end

  local ragdoll = self:get_ragdoll(target)

  if !ragdoll and target:GetNoDraw() then
    return 0
  end

  local head = ragdoll and ragdoll:WorldSpaceCenter() or target:EyePos()
  local distance = view.eyes:Distance(head)

  bubble.fresh = true
  bubble.head = head
  bubble.distance = distance
  bubble.lift = ragdoll ? 16 : 10 + distance * 0.02

  local kind = bubble.kind

  if !bubble.typing or !kind then
    return 0
  end

  local range = self:get_range() * kind.range

  if distance >= range or !self:has_sight(bubble, target, head, now) then
    return 0
  end

  local fade_from = range * self.fade_start

  if distance <= fade_from then
    return 1
  end

  return 1 - (distance - fade_from) / (range - fade_from)
end

--- Has the fonts, colors and sizes of the bubbles read from the theme again before the next
-- frame. The plugin does so when a theme has been loaded, the screen size has changed and
-- the live text setting or config has been switched.
function DisplayTyping:invalidate_metrics()
  metrics_dirty = true
end

--- Reads the fonts, colors and sizes of the bubbles from the active theme, falling back to
-- the general fonts and colors of the theme, and whether live text is shown. Done before the
-- first frame and again after `DisplayTyping:invalidate_metrics`, not every frame.
function DisplayTyping:update_metrics()
  metrics.name_font = get_font('typing_bubble_name', get_font('text_bar', 'flRoboto'))
  metrics.kind_font = get_font('typing_bubble_kind', get_font('text_smallest', 'flRoboto'))
  metrics.text_font = get_font('typing_bubble_text', get_font('text_small', 'flRoboto'))
  metrics.background = get_color('typing_bubble_background', ColorAlpha(get_color('background'), 230))
  metrics.text = get_color('typing_bubble_text', get_color('text'))
  metrics.accent = get_color('typing_bubble_accent', get_color('accent_light'))
  metrics.width = get_option('typing_bubble_width', scale(340))
  metrics.lines = get_option('typing_bubble_lines', 3)
  metrics.padding = get_option('typing_bubble_padding', scale(10))
  metrics.rounding = get_option('typing_bubble_rounding', scale(8))
  metrics.margin = get_option('typing_bubble_margin', scale(24))
  metrics.pointer = get_option('typing_bubble_pointer', scale(8))
  metrics.spacing = get_option('typing_bubble_spacing', scale(8))
  metrics.gap = get_option('typing_bubble_gap', scale(6))
  metrics.dot = get_option('typing_bubble_dot', scale(6))
  metrics.dot_gap = max(math.floor(metrics.dot * 0.5), 1)
  metrics.dots_width = metrics.dot * 3 + metrics.dot_gap * 2
  metrics.caret = max(scale(2), 1)
  metrics.live = self:live_text_allowed() and self:get_preference('display_typing_live_text')
end

--- Works out what a bubble shows and how large it has to be: the label and the color of the
-- kind of speech, the wrapped lines of the live text if it is shown, and the size the bubble
-- eases towards. The lines are only wrapped again when the text or the look has changed, and
-- the name and the label are only measured again when they or their fonts have changed.
-- @param bubble [Map]
function DisplayTyping:layout_bubble(bubble)
  local kind = bubble.kind

  if kind then
    bubble.label = kind.label
    bubble.color = kind.color
  end

  local live = kind != nil and kind.live and bubble.exact and metrics.live

  if live != bubble.live or bubble.wrap_font != metrics.text_font or bubble.wrap_width != metrics.width
  or bubble.wrap_lines != metrics.lines then
    bubble.dirty = true
  end

  if bubble.dirty then
    bubble.dirty = false
    bubble.live = live
    bubble.wrap_font = metrics.text_font
    bubble.wrap_width = metrics.width
    bubble.wrap_lines = metrics.lines
    bubble.lines, bubble.lines_width, bubble.line_height = nil, nil, nil

    if live then
      bubble.lines, bubble.lines_width, bubble.line_height =
        wrap_tail(bubble.text, metrics.text_font, metrics.width, metrics.lines)
    end
  end

  if bubble.measured_name != bubble.name or bubble.measured_name_font != metrics.name_font then
    bubble.measured_name = bubble.name
    bubble.measured_name_font = metrics.name_font
    bubble.name_width, bubble.name_height = util.text_size(bubble.name or '', metrics.name_font)
  end

  local label = bubble.label or ''

  if bubble.measured_label != label or bubble.measured_label_font != metrics.kind_font then
    bubble.measured_label = label
    bubble.measured_label_font = metrics.kind_font
    bubble.label_width, bubble.label_height = 0, 0

    if label != '' then
      bubble.label_width, bubble.label_height = util.text_size(label, metrics.kind_font)
    end
  end

  local name_width, name_height = bubble.name_width, bubble.name_height
  local label_width, label_height = bubble.label_width, bubble.label_height
  local width = metrics.dots_width + metrics.spacing + name_width
  local height = max(name_height, label_height, metrics.dot)

  if label_width > 0 then
    width = width + metrics.spacing + label_width
  end

  bubble.header_height = height

  if bubble.lines then
    width = max(width, bubble.lines_width + metrics.caret * 3)
    height = height + metrics.spacing * 0.5 + #bubble.lines * bubble.line_height
  end

  bubble.goal_w = width + metrics.padding * 2
  bubble.goal_h = height + metrics.padding * 2
end

--- Works out where a bubble wants to be on the screen. If the head of the player is on
-- screen the bubble goes above it, kept within the margins. Otherwise it goes to the edge of
-- the screen in the direction of the player as seen from the middle of the screen; a player
-- behind the viewer is pulled towards the bottom edge the further behind they are. A bubble
-- that is not tracking its player this frame keeps the place it had.
-- @param bubble [Map]
function DisplayTyping:aim_bubble(bubble)
  if !bubble.fresh then return end

  lifted_position:Set(bubble.head)
  lifted_position.z += bubble.lift
  view_offset:Set(lifted_position)
  view_offset:Sub(view.origin)

  local depth, side, rise = view_offset:Dot(view.forward), view_offset:Dot(view.right), view_offset:Dot(view.up)
  local w, h = bubble.goal_w, bubble.goal_h
  local half_w, half_h = w * 0.5, h * 0.5
  local view_w, view_h = view.w, view.h
  local margin = metrics.margin
  local pointer = metrics.pointer
  local inside = false
  local screen_x, screen_y

  if depth > 8 then
    local screen = lifted_position:ToScreen()
    local inset = margin + (bubble.edge and margin or 0)

    screen_x, screen_y = screen.x, screen.y
    inside = screen_x >= inset and screen_x <= view_w - inset and screen_y >= inset and screen_y <= view_h - inset
  end

  if inside then
    bubble.edge = false
    bubble.anchor_x, bubble.anchor_y = screen_x, screen_y
    bubble.direction_x, bubble.direction_y = 0, 1
    bubble.goal_x = clamp(screen_x, margin + half_w, view_w - margin - half_w)
    bubble.goal_y = clamp(screen_y - pointer - half_h, margin + half_h, view_h - margin - half_h)

    return
  end

  local direction_x, direction_y = side, -rise

  if depth < 0 then
    direction_y -= depth * self.behind_bias
  end

  local length = math.sqrt(direction_x * direction_x + direction_y * direction_y)

  if length < 0.001 then
    direction_x, direction_y, length = 0, 1, 1
  end

  direction_x, direction_y = direction_x / length, direction_y / length

  local center_x, center_y = view_w * 0.5, view_h * 0.5
  local reach_x = (center_x - margin - pointer - half_w) / max(abs(direction_x), 0.0001)
  local reach_y = (center_y - margin - pointer - half_h) / max(abs(direction_y), 0.0001)
  local reach = min(reach_x, reach_y)

  bubble.edge = true
  bubble.anchor_x, bubble.anchor_y = nil, nil
  bubble.direction_x, bubble.direction_y = direction_x, direction_y
  bubble.goal_x = center_x + direction_x * reach
  bubble.goal_y = center_y + direction_y * reach
end

--- Moves a box up or down until it is clear of another box, if the two overlap.
-- @param x [Number center x of the box]
-- @param y [Number center y of the box]
-- @param w [Number width of the box]
-- @param h [Number height of the box]
-- @param other_x [Number center x of the other box]
-- @param other_y [Number center y of the other box]
-- @param other_w [Number width of the other box]
-- @param other_h [Number height of the other box]
-- @param push [Number 1 to move the box down, -1 to move it up]
-- @param gap [Number space to keep between the boxes]
-- @return [Number center y of the box, Boolean true if it has been moved]
local function clear_box(x, y, w, h, other_x, other_y, other_w, other_h, push, gap)
  local clear_y = (h + other_h) * 0.5 + gap

  if abs(x - other_x) < (w + other_w) * 0.5 + gap and abs(y - other_y) < clear_y then
    return other_y + push * clear_y, true
  end

  return y, false
end

--- Moves a listed bubble from the place it wants up or down until it is clear of an area and
-- of the bubbles listed before it; a step of `DisplayTyping:arrange_bubbles`.
-- @param index [Number position of the bubble in the list of the frame]
-- @param push [Number 1 to move the bubble down, -1 to move it up]
-- @param gap [Number space to keep between boxes]
-- @param area_x [Number center x of the area to keep clear of, nil if there is none]
-- @param area_y [Number center y of the area]
-- @param area_w [Number width of the area]
-- @param area_h [Number height of the area]
-- @return [Number center y of the bubble]
local function clear_bubble(index, push, gap, area_x, area_y, area_w, area_h)
  local bubble = listed[index]
  local x, y = bubble.goal_x, bubble.goal_y
  local w, h = bubble.goal_w, bubble.goal_h

  for _pass = 1, index + 1 do
    local moved = false

    if area_x then
      y, moved = clear_box(x, y, w, h, area_x, area_y, area_w, area_h, push, gap)
    end

    for j = 1, index - 1 do
      local other = listed[j]
      local shifted

      y, shifted = clear_box(x, y, w, h, other.place_x, other.place_y, other.goal_w, other.goal_h, push, gap)
      moved = moved or shifted
    end

    if !moved then break end
  end

  return y
end

--- Moves bubbles apart so that they do not cover each other or the target ID that is shown
-- (`Flux.TargetID:get_area`), with room for the pointer of a bubble above the target ID.
-- The target ID and older bubbles keep their place; a newer bubble that would overlap is moved
-- up or down until it is clear of them. A bubble above a head moves up, away from the player,
-- unless it is close to the top of the screen; one at the edge moves towards the middle of the
-- screen. A bubble that would be moved up past the top margin moves down in the same frame,
-- and keeps moving down for as long as it has to move.
-- @param count [Number how many bubbles are listed for drawing this frame]
function DisplayTyping:arrange_bubbles(count)
  local gap = metrics.gap
  local margin = metrics.margin
  local view_h = view.h
  local left, top, right, bottom = Flux.TargetID:get_area(view.origin)
  local area_x, area_y, area_w, area_h

  if left then
    top -= metrics.pointer
    area_x, area_y = (left + right) * 0.5, (top + bottom) * 0.5
    area_w, area_h = right - left, bottom - top
  end

  for i = 1, count do
    local bubble = listed[i]
    local h = bubble.goal_h
    local low, high = margin + h * 0.5, view_h - margin - h * 0.5

    bubble.push = bubble.push or (bubble.goal_y < view_h * (bubble.edge ? 0.5 : 0.25) ? 1 : -1)

    local y = clear_bubble(i, bubble.push, gap, area_x, area_y, area_w, area_h)

    if y < low and bubble.push < 0 then
      bubble.push = 1
      y = clear_bubble(i, 1, gap, area_x, area_y, area_w, area_h)
    end

    if y == bubble.goal_y then
      bubble.push = nil
    end

    bubble.place_x = bubble.goal_x
    bubble.place_y = clamp(y, low, high)
  end
end

--- Eases a bubble towards its place and size. A bubble that has just appeared starts there.
-- A bubble above a head follows quickly, one at the edge of the screen glides.
-- @param bubble [Map]
-- @param delta [Number seconds since the last frame]
function DisplayTyping:move_bubble(bubble, delta)
  if !bubble.placed then
    bubble.placed = true
    bubble.x, bubble.y = bubble.place_x, bubble.place_y
    bubble.w, bubble.h = bubble.goal_w, bubble.goal_h

    return
  end

  local speed = bubble.edge ? 12 : 36

  bubble.x = approach(bubble.x, bubble.place_x, delta, speed)
  bubble.y = approach(bubble.y, bubble.place_y, delta, speed)
  bubble.w = approach(bubble.w, bubble.goal_w, delta, 20)
  bubble.h = approach(bubble.h, bubble.goal_h, delta, 20)
end

--- Draws a bubble: the box with its pointer, the animated dots, the name, the label of the
-- kind of speech and the live text with a blinking caret. The PaintTypingBubble theme hook
-- can take the drawing over.
-- @param bubble [Map]
-- @param now [Number RealTime() of the frame]
function DisplayTyping:draw_bubble(bubble, now)
  local fraction = bubble.alpha
  local alpha = fraction * 255
  local padding = metrics.padding
  local w, h = round(bubble.w), round(bubble.h)
  local x = round(bubble.x - w * 0.5)
  local y = round(bubble.y - h * 0.5 + (1 - fraction) * padding)

  --- Lets the active theme draw a typing bubble in place of the default drawing. Called on
  -- the client every frame for every visible bubble, from the HUDPaint hook.
  -- @param bubble [Map the bubble: target (Player), name (String name of the player as the
  --   viewer knows it), label (String label of the kind of speech), color (Color of the kind,
  --   or nil), kind (Map as returned by `DisplayTyping:get_kind`, or nil), lines (List of
  --   { text, w } lines of live text, or nil), line_height (Number), edge (Boolean true if
  --   the player is off screen), direction_x and direction_y (Numbers, unit vector on the
  --   screen pointing from the bubble towards the player), anchor_x and anchor_y (Numbers,
  --   screen position right above the head, nil at the edge), phase (Number 0 to 1, offset
  --   for animations)]
  -- @param x [Number left of the bubble]
  -- @param y [Number top of the bubble]
  -- @param w [Number width of the bubble]
  -- @param h [Number height of the bubble]
  -- @param alpha [Number opacity of the bubble from 0 to 255]
  -- @return [Any return anything but nil to skip the default drawing]
  if Theme.hook('PaintTypingBubble', bubble, x, y, w, h, alpha) != nil then return end

  local accent = bubble.color or metrics.accent
  local pointer = metrics.pointer
  local rounding = metrics.rounding

  tint(accent_color, accent, alpha)
  tint(text_color, metrics.text, alpha)
  tint(background_color, metrics.background, metrics.background.a * fraction)

  rounded_box(x, y, w, h, background_color, rounding)

  if bubble.edge then
    local direction_x, direction_y = bubble.direction_x, bubble.direction_y
    local reach = min(
      w * 0.5 / max(abs(direction_x), 0.0001),
      h * 0.5 / max(abs(direction_y), 0.0001)
    )
    local base_x = x + w * 0.5 + direction_x * reach
    local base_y = y + h * 0.5 + direction_y * reach
    local half = pointer * 0.7

    draw_triangle(
      base_x + direction_x * pointer, base_y + direction_y * pointer,
      base_x - direction_y * half, base_y + direction_x * half,
      base_x + direction_y * half, base_y - direction_x * half,
      accent_color
    )
  elseif bubble.anchor_y and bubble.anchor_y >= y + h and w > (rounding + pointer) * 2 then
    local tip_x = clamp(bubble.anchor_x, x + rounding + pointer, x + w - rounding - pointer)
    local bottom = y + h

    draw_triangle(tip_x - pointer, bottom, tip_x + pointer, bottom, tip_x, bottom + pointer, background_color)
  end

  local dot = metrics.dot
  local half_dot = dot * 0.5
  local dot_step = dot + metrics.dot_gap
  local left = x + padding
  local middle = y + padding + bubble.header_height * 0.5
  local dot_top = middle - half_dot
  local cycle_start = now * 1.3 + bubble.phase

  render.SetScissorRect(x, y, x + w, y + h, true)
    for i = 0, 2 do
      local cycle = (cycle_start - i * 0.16) % 1
      local hop = cycle < 0.45 and sin(cycle * hop_scale) or 0

      rounded_box(
        left + i * dot_step,
        dot_top - hop * dot * 0.6,
        dot,
        dot,
        tint(dot_color, accent, alpha * (0.45 + 0.55 * hop)),
        half_dot
      )
    end

    local name_x = left + metrics.dots_width + metrics.spacing

    simple_text(
      bubble.name or '', metrics.name_font, name_x, middle, text_color, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER
    )

    local label = bubble.label

    if label and label != '' then
      simple_text(
        label,
        metrics.kind_font,
        name_x + bubble.name_width + metrics.spacing,
        middle,
        accent_color,
        TEXT_ALIGN_LEFT,
        TEXT_ALIGN_CENTER
      )
    end

    local lines = bubble.lines

    if lines then
      local line_height = bubble.line_height
      local line_y = y + padding + bubble.header_height + metrics.spacing * 0.5
      local text_font = metrics.text_font
      local line_count = #lines
      local caret = metrics.caret

      for i = 1, line_count do
        simple_text(lines[i].text, text_font, left, line_y + (i - 1) * line_height, text_color)
      end

      rounded_box(
        left + lines[line_count].w + caret,
        line_y + (line_count - 1) * line_height + line_height * 0.15,
        caret,
        line_height * 0.7,
        tint(caret_color, accent, alpha * (0.5 + 0.5 * sin(now * 6 + bubble.phase)))
      )
    end
  render.SetScissorRect(0, 0, 0, 0, false)
end

--- Updates and draws all typing bubbles for the frame: fades each one towards the opacity
-- it should have, forgets the ones that have finished and faded out, then lays out, places,
-- moves and draws the rest. Nothing is shown while the player has typing bubbles turned off
-- in the client settings. If the bubbles have not been drawn for half a second, because
-- the HUD was hidden, they start over from invisible rather than from where they were left.
function DisplayTyping:draw_bubbles()
  if next(bubbles) == nil then return end

  local now = RealTime()
  local delta = min(RealFrameTime(), 0.1)
  local enabled = self:get_preference('display_typing_bubbles')
  local angles = EyeAngles()

  if now - (self.drawn_at or 0) > 0.5 then
    for _index, bubble in pairs(bubbles) do
      bubble.alpha = 0
      bubble.placed = false
    end
  end

  self.drawn_at = now

  view.w, view.h = ScrW(), ScrH()
  view.origin = EyePos()
  view.forward, view.right, view.up = angles:Forward(), angles:Right(), angles:Up()
  view.eyes = PLAYER:EyePos()

  if metrics_dirty then
    metrics_dirty = false

    self:update_metrics()
  end

  local count = 0

  for index, bubble in pairs(bubbles) do
    local goal = 0

    if enabled then
      goal = self:watch_bubble(bubble, now)
    else
      bubble.fresh = false
    end

    bubble.alpha = approach(bubble.alpha, goal, delta, 10)

    if goal == 0 and bubble.alpha < 0.01 then
      bubble.alpha = 0
      bubble.placed = false

      if !bubble.typing then
        bubbles[index] = nil
      end
    elseif bubble.goal_x or bubble.fresh then
      count += 1
      listed[count] = bubble
    end
  end

  for i = #listed, count + 1, -1 do
    listed[i] = nil
  end

  if count == 0 then return end

  table.sort(listed, by_order)

  for i = 1, count do
    self:layout_bubble(listed[i])
    self:aim_bubble(listed[i])
  end

  self:arrange_bubbles(count)

  for i = 1, count do
    self:move_bubble(listed[i], delta)
    self:draw_bubble(listed[i], now)
  end
end
