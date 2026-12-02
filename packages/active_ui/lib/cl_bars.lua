--- HUD bars: horizontal progress bars such as a respawn timer or a "getting up" timer. A bar
-- is a table of settings registered under an ID with `Flux.Bars:register`: its text, color,
-- value and maximum, position and size, and optionally a `callback` that returns its current
-- value. The `type` of a bar, one of the enumerators defined here, decides how it is laid
-- out. `BAR_TOP` bars are stacked from the top left corner of the screen in order of their
-- `priority` and are drawn together by `Flux.Bars:draw_top_bars`, which the gamemode calls
-- while it paints the HUD of a living player. Bars of the other types (`BAR_MANUAL`,
-- `BAR_HIDDEN`) keep the position they were registered with and are drawn by their owner with
-- `Flux.Bars:draw`, usually from a HUD paint hook.
--
-- The position, size and spacing a bar is registered without come from the defaults, which a
-- theme sets for the top bars with its `top_bar_x`, `top_bar_y`, `top_bar_width`,
-- `top_bar_height` and `top_bar_spacing` options (in pixels at the current resolution); the
-- bars are laid out again whenever a theme is loaded, which includes every change of the
-- screen resolution. A bar registered with `vital` set shows a vital, such as health, and is
-- drawn only while the `vitals_display` option of the theme is 'bars' (see
-- `Flux.Bars:shows_vitals`) and its value is below its `display` value, as the info display
-- icons are; otherwise the info display shows the vitals as icons and the callback of the bar
-- is not called. A bar registered with a `phrase` has its text translated again whenever the
-- language changes.
--
-- Every `LazyTick` the top bars are repositioned and the bars that have a callback get their
-- value refreshed; other bars are updated with `Flux.Bars:set_value`, which animates the fill
-- toward the new value. Part of a bar can be blocked off with `Flux.Bars:hinder_value`. A bar
-- is only drawn while its value is inside its display range (above `min_display` and not above
-- `display`). The drawing itself is done by the active theme through the `PaintBarBackground`,
-- `PaintBarFill`, `PaintBarHindrance` and `PaintBarTexts` theme hooks, and plugins can step in
-- with the bar hooks (`ShouldDrawBar`, `PreDrawBar`, `GetBarOffset`, `AdjustBarInfo` and so
-- on).
-- @module [Flux.Bars]

if !Theme then require_relative 'cl_theme' end

mod 'Flux::Bars'

enumerate 'BAR_TOP BAR_MANUAL BAR_HIDDEN'

local theme_hook          = Theme.hook
local math_clamp          = math.Clamp
local math_round          = math.Round

local stored              = Flux.Bars.stored or {}
local sorted              = Flux.Bars.sorted or {}
local priority_order      = {}
Flux.Bars.stored          = stored
Flux.Bars.sorted          = sorted

--- Sets the default position, size and spacing of the bars for the current resolution.
function Flux.Bars:set_defaults()
  self.default_x       = math.scale_x(8)
  self.default_y       = math.scale(8)
  self.default_w       = math.scale_width(312)
  self.default_h       = math.scale(18)
  self.default_spacing = math.scale(6)
end

Flux.Bars:set_defaults()

--- Scales a size given for a 1080p screen, leaving a missing one alone.
-- @param size [Number size at 1080p, or nil]
-- @param scale=math.scale [Function the scaling function]
-- @return [Number the scaled size, or nil]
local function scaled(size, scale)
  if !isnumber(size) then return size end

  return (scale or math.scale)(size)
end

--- Sets the position, size and spacing of a bar from the ones it was registered with and,
-- for what these leave out, from the defaults, which the top bar options of the theme
-- override for a top bar.
-- @param bar [Map bar data with its registered sizes in `layout`]
function Flux.Bars:apply_layout(bar)
  local layout = bar.layout
  local x, width, height, spacing = self.default_x, self.default_w, self.default_h, self.default_spacing

  if bar.type == BAR_TOP then
    x       = Theme.get_option('top_bar_x', x)
    width   = Theme.get_option('top_bar_width', width)
    height  = Theme.get_option('top_bar_height', height)
    spacing = Theme.get_option('top_bar_spacing', spacing)
  end

  bar.x             = layout.x or x
  bar.y             = layout.y or self.default_y
  bar.width         = scaled(layout.width, math.scale_x) or width
  bar.height        = scaled(layout.height) or height
  bar.corner_radius = scaled(layout.corner_radius) or 0
  bar.spacing       = scaled(layout.spacing) or spacing
  bar.text_offset   = scaled(layout.text_offset or 1)
  bar.offset_x      = nil
end

--- Registers a HUD bar. If a bar with this ID already exists it is returned untouched,
-- unless force is set or Flux runs in development mode. The width, height, spacing, text
-- offset and corner radius are given for a 1080p screen and scaled to the current one; the
-- position is in actual screen pixels.
-- ```
-- Flux.Bars:register('getup', {
--   text = t'ui.hud.bar_text.getup',
--   color = Color(50, 200, 50),
--   max_value = 100,
--   x = ScrW() * 0.5 - Flux.Bars.default_w * 0.5,
--   y = ScrH() * 0.5 - math.scale(8),
--   height = 20,
--   type = BAR_MANUAL
-- })
-- ```
-- @param id [String unique bar ID]
-- @param data [Map bar settings such as text, phrase (String phrase ID that the text is
--   translated from, again whenever the language changes), color, value, max_value, display,
--   min_display, x, y, width, height, spacing, priority, type (BAR_TOP, BAR_MANUAL or
--   BAR_HIDDEN), font, vital (Boolean drawn only while the theme shows the vitals as bars, and
--   like an info display icon only while its value is below `display`, not at it) and callback
--   (receives the bar, returns its new value; not called for a vital while the vitals are shown
--   as icons); missing keys get defaults]
-- @param force=false [Boolean overwrite an existing bar with the same ID]
-- @return [Map the stored bar, or nil if no data was given]
function Flux.Bars:register(id, data, force)
  if !data then return end

  force = force or Flux.development

  if stored[id] and !force then
    return stored[id]
  end

  local bar = {
    id = id,
    text = data.phrase and t(data.phrase) or data.text or '',
    phrase = data.phrase,
    color = data.color or Color(200, 90, 90),
    max_value = data.max_value or 100,
    hinder_color = data.hinder_color or Color(255, 0, 0),
    hinder_text = data.hinder_text or '',
    display = data.display or 100,
    min_display = data.min_display or 0,
    hinder_display = data.hinder_display or false,
    value = data.value or 0,
    hinder_value = data.hinder_value or 0,
    priority = data.priority or table.Count(stored),
    type = data.type or BAR_TOP,
    font = data.font or 'text_bar',
    vital = data.vital or false,
    callback = data.callback,
    layout = {
      x = data.x,
      y = data.y,
      width = data.width,
      height = data.height,
      corner_radius = data.corner_radius,
      spacing = data.spacing,
      text_offset = data.text_offset
    }
  }

  self:apply_layout(bar)

  stored[id] = bar

  --- Called on the client after a HUD bar has been registered or overwritten with
  -- `Flux.Bars:register`. Not called when a bar with this ID already exists and is kept.
  -- @param bar [Map the stored bar, with the defaults filled in]
  -- @param id [String bar ID]
  -- @param force [Boolean true if an existing bar with this ID was allowed to be overwritten,
  --   which is always the case in development mode]
  hook.Run('BarRegistered', stored[id], id, force)

  return stored[id]
end

--- Returns the bar registered under the specified ID.
-- @param id [String bar ID]
-- @return [Map the bar, or false if it does not exist]
function Flux.Bars:get(id)
  if stored[id] then
    return stored[id]
  end

  return false
end

--- Sets the value of a bar, clamped between 0 and its max value, and starts the fill
-- animation toward it. Calls the 'PreSetBarValue' theme hook first.
-- @param id [String bar ID]
-- @param new_value [Number]
function Flux.Bars:set_value(id, new_value)
  local bar = self:get(id)

  if bar then
    theme_hook('PreSetBarValue', bar, bar.value, new_value)

    local clamped = math_clamp(new_value, 0, bar.max_value)

    if bar.value != clamped then
      if bar.hinder_display and bar.hinder_value then
        bar.value = math_clamp(new_value, 0, bar.max_value - bar.hinder_value + 2)
      end

      bar.interpolated = util.cubic_ease_in_out_t(150, bar.value, clamped)
      bar.cur_i = 1
      bar.value = clamped
    end
  end
end

--- Sets the hindrance value of a bar (the part of it that is blocked off), clamped between
-- 0 and its max value. Calls the 'PreSetBarHinderValue' theme hook first.
-- @param id [String bar ID]
-- @param new_value [Number]
function Flux.Bars:hinder_value(id, new_value)
  local bar = self:get(id)

  if bar then
    theme_hook('PreSetBarHinderValue', bar, bar.hinder_value, new_value)

    if bar.hinder_value != new_value then
      bar.hinder_value = math_clamp(new_value, 0, bar.max_value)
    end
  end
end

--- Rebuilds the list of top bars grouped by priority. Bars that the 'ShouldDrawBar' hook
-- returns false for are left out.
-- @return [Map priority mapped to a List<String> of bar IDs]
function Flux.Bars:prioritize()
  sorted = {}
  Flux.Bars.sorted = sorted

  for _, bar in pairs(stored) do
    if hook.Run('ShouldDrawBar', bar) == false then
      continue
    end

    --- Called on the client for every bar that passes `ShouldDrawBar`, right before the bar is
    -- sorted into the prioritized list of top bars. This happens every `LazyTick` and is the
    -- place to change the `priority` of a bar.
    -- @param bar [Map bar data]
    hook.Run('PrePrioritizeBar', bar)

    local priority = bar.priority
    local ids = sorted[priority]

    if !ids then
      ids = {}
      sorted[priority] = ids
    end

    if bar.type == BAR_TOP then
      ids[#ids + 1] = bar.id
    end
  end

  priority_order = table.GetKeys(sorted)
  table.sort(priority_order)

  return sorted
end

--- Recalculates the positions of all top bars, stacking them vertically in order of priority
-- from the `top_bar_y` option of the theme, or the default y position. Plugins can offset each
-- bar through the 'GetBarOffset' hook.
function Flux.Bars:position()
  self:prioritize()

  local last_y = Theme.get_option('top_bar_y', self.default_y)

  for _, priority in ipairs(priority_order) do
    local ids = sorted[priority]

    for i = 1, #ids do
      local bar = self:get(ids[i])

      if bar and bar.type == BAR_TOP then
        --- Lets plugins offset a top bar while the bars are being stacked. Called on the
        -- client for every `BAR_TOP` bar each time the bars are repositioned, which happens
        -- every `LazyTick`. The vertical offset is added to the bar's place in the stack, the
        -- horizontal offset to the x position of the bar; the offset of the previous call is
        -- taken back first, so it does not add up from call to call.
        -- @param bar [Map bar data]
        -- @return [Number horizontal offset in pixels, Number vertical offset in pixels; each
        --   is 0 when nothing is returned]
        local off_x, off_y = hook.Run('GetBarOffset', bar)
        off_x = off_x or 0
        off_y = off_y or 0

        bar.y = last_y + off_y
        bar.x = bar.x - (bar.offset_x or 0) + off_x
        bar.offset_x = off_x
        last_y = last_y + bar.height + bar.spacing
      end
    end
  end
end

--- Draws the bar with the specified ID using the active theme. Does nothing if the bar does
-- not exist or the 'ShouldDrawBar' hook returns false for it.
-- @param id [String bar ID]
function Flux.Bars:draw(id)
  local bar_info = self:get(id)

  if bar_info then
    --- Called on the client when a bar is about to be drawn, before the `PrePaintBar` theme
    -- hook and before `ShouldDrawBar` is asked. Flux's own handler works out the fill width of
    -- the bar here (advancing its value animation) and converts its texts to upper case.
    -- @param bar_info [Map bar data]
    hook.Run('PreDrawBar', bar_info)
    theme_hook('PrePaintBar', bar_info)

    --- Asks whether a HUD bar should be drawn. Called on the client by `Flux.Bars:draw` every
    -- time a bar is drawn, and by `Flux.Bars:prioritize` for every registered bar when the top
    -- bars are sorted. The bar is drawn unless a handler returns false. Flux's own handler
    -- returns false while the value of the bar is above its `display` setting (or, for a
    -- `vital`, at it) or not above its `min_display` setting, or while the bar is a `vital`
    -- and the theme shows the vitals as icons, and nothing otherwise, which leaves the
    -- decision to the handlers that run after it.
    -- @param bar_info [Map bar data]
    -- @return [Boolean Return false to hide the bar]
    if hook.Run('ShouldDrawBar', bar_info) == false then
      return
    end

    theme_hook('PaintBarBackground', bar_info)

    --- Asks whether the fill of a bar should be drawn. Called on the client every time a bar
    -- is drawn, after its background. The fill is always drawn when the value of the bar is
    -- not 0.
    -- @param bar_info [Map bar data]
    -- @return [Boolean Return true to draw the fill even though the value of the bar is 0]
    if hook.Run('ShouldFillBar', bar_info) or bar_info.value != 0 then
      theme_hook('PaintBarFill', bar_info)
    end

    if bar_info.hinder_display and bar_info.hinder_display <= bar_info.hinder_value then
      theme_hook('PaintBarHindrance', bar_info)
    end

    theme_hook('PaintBarTexts', bar_info)

    --- Called on the client after a bar has been drawn, before the `PostPaintBar` theme hook.
    -- Not called for bars that `ShouldDrawBar` has hidden.
    -- @param bar_info [Map bar data]
    hook.Run('PostDrawBar', bar_info)
    theme_hook('PostPaintBar', bar_info)
  end
end

--- Draws every bar from the prioritized list of top bars. The gamemode calls it every frame
-- while it paints the HUD of a living player, along with the info displays.
function Flux.Bars:draw_top_bars()
  for _, priority in ipairs(priority_order) do
    local ids = sorted[priority]

    for i = 1, #ids do
      self:draw(ids[i])
    end
  end
end

--- Merges the specified settings into an existing bar.
-- @param id [String bar ID]
-- @param data [Map bar settings to overwrite, same keys as in Flux.Bars#register]
function Flux.Bars:adjust(id, data)
  local bar = self:get(id)

  if bar then
    table.Merge(bar, data)
  end
end

--- Checks whether the vitals (health, armor, stamina and every other bar or info display icon
-- registered as `vital`) are shown as top bars, which the `vitals_display` option of the
-- active theme decides: 'bars' for top bars, 'icons' (or no option) for the round icons of
-- the info display.
-- @return [Boolean true while the vitals are shown as top bars]
function Flux.Bars:shows_vitals()
  return Theme.get_option('vitals_display') == 'bars'
end

do
  --- Hook handlers of the bars library, registered as `Bars`: they keep the bars
  -- positioned and up to date, animate their fill and hide them outside their display range.
  local Bars = {}
  local upper_texts = setmetatable({}, { __mode = 'k' })
  local upper_hinder_texts = setmetatable({}, { __mode = 'k' })

  --- Repositions the top bars and refreshes the value of every bar that has a callback,
  -- except the vitals while the theme shows the vitals as icons.
  function Bars:LazyTick()
    if IsValid(PLAYER) then
      Flux.Bars:position()

      local shows_vitals = Flux.Bars:shows_vitals()

      for id, bar in pairs(stored) do
        if bar.callback and (shows_vitals or !bar.vital) then
          Flux.Bars:set_value(id, bar.callback(bar))
        end

        --- Called on the client for every registered bar each `LazyTick`, after the callback
        -- of the bar has refreshed its value. Handlers can change the settings of the bar in
        -- place.
        -- @param id [String bar ID]
        -- @param bar [Map bar data]
        hook.Run('AdjustBarInfo', id, bar)
      end
    end
  end

  --- Calculates the fill width of the bar, advancing its value animation, and converts
  -- its texts to upper case.
  -- @param bar [Map bar data]
  function Bars:PreDrawBar(bar)
    local cur_i = bar.cur_i or 1
    local interpolated = bar.interpolated

    bar.real_fill_width = bar.width * (bar.value / bar.max_value)

    if interpolated == nil then
      bar.cur_i = cur_i
      bar.fill_width = bar.real_fill_width
    elseif cur_i > 150 then
      bar.interpolated = nil
      bar.cur_i = 1
    else
      bar.fill_width = bar.width * (interpolated[math_round(cur_i)] / bar.max_value)
      bar.cur_i = cur_i + math_clamp(math_round(FrameTime() / 0.003), 2, 20)
    end

    if bar.text != upper_texts[bar] then
      bar.text = string.utf8upper(bar.text)
      upper_texts[bar] = bar.text
    end

    if bar.hinder_text != upper_hinder_texts[bar] then
      bar.hinder_text = string.utf8upper(bar.hinder_text)
      upper_hinder_texts[bar] = bar.hinder_text
    end
  end

  --- Hides the bar while its value is outside of its display range, a vital also at its
  -- `display` value, and a vital while the theme shows the vitals as icons.
  -- @param bar [Map bar data]
  -- @return [Boolean false if the bar should not be drawn, nothing otherwise]
  function Bars:ShouldDrawBar(bar)
    local value, display = bar.value, bar.display

    if display < value or bar.min_display >= value then
      return false
    end

    if bar.vital and (display == value or !Flux.Bars:shows_vitals()) then
      return false
    end
  end

  --- Lays every bar out again for the theme that has been loaded, which also happens after
  -- the screen resolution has changed, and stacks the top bars again.
  function Bars:ThemeLoaded()
    Flux.Bars:set_defaults()

    for _, bar in pairs(stored) do
      Flux.Bars:apply_layout(bar)
    end

    if IsValid(PLAYER) then
      Flux.Bars:position()
    end
  end

  --- Translates the text of every bar registered with a phrase again.
  function Bars:LanguageChanged()
    for _, bar in pairs(stored) do
      if bar.phrase then
        bar.text = t(bar.phrase)
      end
    end
  end

  --- Registers the respawn bar in the middle of the screen.
  -- @param force=false [Boolean replace the bar if it exists]
  local function register_respawn_bar(force)
    Flux.Bars:register('respawn', {
      text = t'ui.hud.bar_text.respawn',
      color = Color(50, 200, 50),
      max_value = 100,
      x = ScrW() * 0.5 - Flux.Bars.default_w * 0.5,
      y = ScrH() * 0.5 - math.scale(8),
      text_offset = 1,
      height = 16,
      type = BAR_MANUAL
    }, force)
  end

  --- Sets the defaults of the bars for the resolution the screen has changed to and places the
  -- respawn bar again.
  function Bars:ResolutionChanged()
    Flux.Bars:set_defaults()
    register_respawn_bar(true)
  end

  Plugin.add_hooks('Bars', Bars)

  register_respawn_bar()
end
