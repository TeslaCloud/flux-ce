--- The `fl_item_tooltip` panel is the card that describes an item while the cursor is over it:
-- a strip in the special or the background color of the item (or the accent color of the theme)
-- next to its name, the amount of a stack, its category and whether it is equipped, and its
-- description, wrapped to the width of the card. While a shift key is held the card also shows
-- the details of the item, which depend on who looks:
--
-- - every player sees the fields of its custom data that the item names in `visible_data`
--   (see `ItemBase` and `Item.get_visible_fields`), each under the name and with the text that
--   the item gives it;
-- - a player with the `inspect_items` permission (`Item.can_inspect`) also sees every value of
--   the data (`ItemBase:get_data`) under its key, sorted, then the ID of the item and the id of
--   the instance.
--
-- A player whom the details hold nothing for gets no hint about them. The card is laid out
-- again when shift goes down or up, when the data of the item arrives anew, when the amount
-- changes and when the item is equipped or unequipped, so it can be read while it is open. The
-- whole data of an item still reaches every client that knows the item; what the card leaves
-- out is hidden from view, not kept secret.
--
-- A panel shows the card as its tooltip once `Item.set_tooltip` has been called for it, as the
-- slots of the inventories and of the hotbar and the icons of the items tab of the spawn menu
-- do. The game then creates the card in place of its own tooltip whenever the cursor rests on
-- the panel or one of its children, after the delay of the `tooltip_delay` console variable
-- (or the delay set with `Panel:SetTooltipDelay`), and closes it when the cursor leaves. The
-- card follows the cursor and is hidden while something is dragged. It stays within the screen:
-- contents that take up more than the height of the screen are cut off at the bottom, and a
-- category or ids that are wider than the card at its right edge.
--
-- Every size of the card, the weight of its border and of its lines included, is scaled with
-- `math.scale` when it is laid out, and its texts use the fonts of the theme, so that it takes
-- up the same share of the screen at any resolution.

local IsValid = IsValid
local isnumber = isnumber
local math_scale = math.scale
local math_max = math.max
local math_min = math.min
local math_clamp = math.Clamp
local text_size = util.text_size
local font_size = util.font_size
local wrap_text = util.wrap_text
local draw_simple_text = draw.SimpleText
local draw_rounded_box = draw.RoundedBox
local surface_set_draw_color = surface.SetDrawColor
local surface_draw_rect = surface.DrawRect
local is_key_down = input.IsKeyDown
local get_cursor_pos = input.GetCursorPos
local is_dragging = dragndrop.IsDragging
local get_color = Theme.get_color
local get_font = Theme.get_font
local get_option = Theme.get_option

const fade_time = 0.1
const screen_margin = 8

local tooltip_delay = GetConVar('tooltip_delay')

local fill_fallback = Color(22, 24, 33)
local border_fallback = Color(74, 80, 104)
local divider_fallback = Color(255, 255, 255, 28)
local text_fallback = Color(240, 242, 248)
local muted_fallback = Color(168, 176, 196)
local dim_fallback = Color(118, 126, 148)
local accent_fallback = Color(164, 174, 255)
local success_fallback = Color(98, 200, 130)

--- The characters that a value may be broken after, besides wherever a line is full.
local break_after = { [' '] = true, ['/'] = true, [','] = true, ['.'] = true, ['_'] = true, ['-'] = true }

--- Splits the text of a value into lines that fit into a width. Unlike `util.wrap_text`, which
-- hyphenates the words that are wider than a line, it breaks a value as it is written: after
-- the last space, slash, comma, dot, underscore or dash that fits, or else wherever the line
-- is full, so that a path or an identifier can be read across the break. A text that is not
-- valid UTF-8 is not split.
-- @param text [String]
-- @param font [String]
-- @param width [Number]
-- @return [List<String>]
local function wrap_value(text, font, width)
  if text_size(text, font) <= width then return { text } end

  local length = utf8.len(text)

  if !length then return { text } end

  local lines = {}
  local line_start, line_width, last_break = 1, 0, nil

  for i = 1, length do
    local char = text:utf8sub(i, i)
    local char_width = text_size(char, font)

    if line_width + char_width > width and i > line_start then
      local line_end = last_break or i - 1

      lines[#lines + 1] = text:utf8sub(line_start, line_end):gsub('%s+$', '')
      line_start = line_end + 1
      line_width = text_size(text:utf8sub(line_start, i - 1), font)
      last_break = nil
    end

    line_width += char_width

    if break_after[char] then
      last_break = i
    end
  end

  lines[#lines + 1] = text:utf8sub(line_start, length)

  return lines
end

--- Checks whether the card shows an item as equipped, which an item template never is.
-- @param item_obj [Item an instance or a template]
-- @return [Boolean]
local function is_equipped(item_obj)
  return isfunction(item_obj.is_equipped) and Item.is_instance(item_obj) and item_obj:is_equipped() == true
end

local PANEL = {}

--- Makes the card draw over every other panel and leaves the mouse and the keyboard to the
-- panels below it.
function PANEL:Init()
  self:SetDrawOnTop(true)
  self:SetMouseInputEnabled(false)
  self:SetKeyboardInputEnabled(false)
  self:SetAlpha(0)

  self.texts = {}
  self.text_count = 0
  self.dividers = {}
  self.divider_count = 0
  self.show_at = 0
end

--- Does nothing: the game sets the text of a tooltip when its panel has one, and the card
-- takes what it shows from the item.
-- @param _text [String]
function PANEL:SetText(_text)
end

--- Adds a text to what the card draws.
-- @param text [String]
-- @param font [String]
-- @param x [Number left edge of the text, or its right edge when align is TEXT_ALIGN_RIGHT]
-- @param y [Number top edge of the text]
-- @param color [Color]
-- @param align=TEXT_ALIGN_LEFT [Number]
function PANEL:add_text(text, font, x, y, color, align)
  local count = self.text_count + 1
  local entry = self.texts[count] or {}

  entry.text, entry.font, entry.x, entry.y, entry.color = text, font, x, y, color
  entry.align = align or TEXT_ALIGN_LEFT

  self.texts[count] = entry
  self.text_count = count
end

--- Adds the lines of a wrapped text to what the card draws, one below the other.
-- @param lines [List<String>]
-- @param font [String]
-- @param x [Number]
-- @param y [Number top edge of the first line]
-- @param color [Color]
-- @return [Number the bottom edge of the last line]
function PANEL:add_lines(lines, font, x, y, color)
  local line_height = font_size(font)

  for i = 1, #lines do
    self:add_text(lines[i], font, x, y, color)

    y += line_height
  end

  return y
end

--- Adds a horizontal line across the card to what it draws.
-- @param y [Number top edge of the line]
function PANEL:add_divider(y)
  local count = self.divider_count + 1

  self.dividers[count] = y
  self.divider_count = count
end

--- Starts a section of the card: adds a horizontal line below what has been added so far.
-- @param layout [Map see `PANEL:create_layout`]
-- @param y [Number bottom edge of the section above]
-- @return [Number the top edge of the contents of the section]
function PANEL:add_section(layout, y)
  local gap = layout.gap

  y += gap

  self:add_divider(y)

  return y + gap + layout.line_weight
end

--- Collects what the card shows of its item, translated, along with the sizes, the fonts and
-- the colors it is laid out with. The details are only part of it while the card is expanded,
-- and the hint about them only while it is not.
-- @return [Map]
function PANEL:create_layout()
  local item_obj, amount = self.item, self.amount
  local expanded = self.expanded == true
  local can_inspect = Item.can_inspect(PLAYER)
  local fields = Item.get_visible_fields(item_obj)
  local has_details = can_inspect or #fields > 0
  local shows_data = expanded and can_inspect
  local gap = math_scale(8)
  local strip_width = math_max(math_scale(3), 2)
  local separator = '  •  '
  local footer

  if shows_data then
    footer = item_obj.id..(Item.is_instance(item_obj) and separator..'#'..item_obj.instance_id or '')
  end

  return {
    padding = math_scale(12),
    gap = gap,
    row_gap = math_scale(2),
    strip_width = strip_width,
    line_weight = math_max(math_scale(1), 1),
    header_inset = strip_width + gap,
    max_content = math_scale(340),
    min_content = math_scale(190),
    name_font = get_font('tooltip_normal'),
    body_font = get_font('tooltip_small'),
    small_font = get_font('text_smallest'),
    text_color = get_color('text', text_fallback),
    muted_color = get_color('text_muted', muted_fallback),
    dim_color = get_color('text_dim', dim_fallback),
    accent_color = get_color('accent_light', accent_fallback),
    success_color = get_color('success', success_fallback),
    name = t(item_obj:get_name()),
    description = t(item_obj:get_description()),
    category = t(item_obj.category or 'item.category.other'),
    separator = separator,
    amount_text = (isnumber(amount) and amount != 1) and '×'..amount or nil,
    equipped_text = self.equipped and t'ui.item.tooltip.equipped' or nil,
    hint = (has_details and !expanded) and t'ui.item.tooltip.hint' or nil,
    fields = expanded and fields or {},
    data_title = shows_data and t'ui.item.tooltip.data' or nil,
    data_fields = shows_data and Item.get_data_fields(item_obj) or {},
    footer = footer
  }
end

--- Measures the header, the description, the hint, and the title and the footer of the data,
-- and stores the widths that the header is placed with in the layout.
-- @param layout [Map see `PANEL:create_layout`]
-- @return [Number the width of the widest of them]
function PANEL:measure_texts(layout)
  local name_font, body_font, small_font = layout.name_font, layout.body_font, layout.small_font
  local amount_text, equipped_text = layout.amount_text, layout.equipped_text
  local hint, data_title, footer = layout.hint, layout.data_title, layout.footer
  local header_inset = layout.header_inset
  local amount_width = amount_text and text_size(amount_text, name_font) + layout.gap or 0
  local name_width = text_size(layout.name, name_font)
  local category_width = text_size(layout.category, small_font)
  local separator_width = text_size(layout.separator, small_font)
  local meta_width = category_width + (equipped_text and separator_width + text_size(equipped_text, small_font) or 0)
  local flat_description = layout.description:gsub('\n', ' ')
  local description_width = text_size(flat_description, body_font)

  layout.amount_width, layout.category_width, layout.separator_width = amount_width, category_width, separator_width

  return math_max(
    header_inset + name_width + amount_width,
    header_inset + meta_width,
    description_width,
    hint and text_size(hint, small_font) or 0,
    data_title and text_size(data_title, small_font) or 0,
    footer and text_size(footer, small_font) or 0
  )
end

--- Measures the rows of the fields, the name in one column and the value in the other, and
-- stores the width of the column of the names in the layout, nil if no field has a name.
-- @param layout [Map see `PANEL:create_layout`]
-- @return [Number the width of the widest row]
function PANEL:measure_fields(layout)
  local body_font = layout.body_font
  local widest, label_column, has_labels = 0, 0, false

  for _, field in ipairs(layout.fields) do
    if field.label then
      has_labels = true
      label_column = math_max(label_column, text_size(field.label, body_font))
    elseif field.text then
      widest = math_max(widest, text_size(field.text, body_font))
    end
  end

  if !has_labels then return widest end

  label_column = math_min(label_column, math.floor(layout.max_content * 0.45))

  for _, field in ipairs(layout.fields) do
    if field.label then
      widest = math_max(widest, label_column + layout.gap + text_size(field.value, body_font))
    end
  end

  layout.label_column = label_column

  return widest
end

--- Measures the rows of the data, the key in one column and the value in the other, and stores
-- the width of the column of the keys in the layout.
-- @param layout [Map see `PANEL:create_layout`]
-- @return [Number the width of the widest row]
function PANEL:measure_data(layout)
  local body_font = layout.body_font
  local widest, key_column = 0, 0

  for _, field in ipairs(layout.data_fields) do
    key_column = math_max(key_column, text_size(field.key, body_font))
  end

  key_column = math_min(key_column, math.floor(layout.max_content * 0.4))

  for _, field in ipairs(layout.data_fields) do
    widest = math_max(widest, key_column + layout.gap + text_size(field.value, body_font))
  end

  layout.key_column = key_column

  return widest
end

--- Adds the header: the name with the amount at the right, the category and the equipped mark,
-- next to the strip.
-- @param layout [Map see `PANEL:create_layout`]
-- @param y [Number top edge of the header]
-- @return [Number the bottom edge of the header]
function PANEL:add_header(layout, y)
  local name_font, small_font = layout.name_font, layout.small_font
  local padding, content, accent_color = layout.padding, layout.content, layout.accent_color
  local amount_text, equipped_text = layout.amount_text, layout.equipped_text
  local category_width = layout.category_width
  local header_top, header_x = y, padding + layout.header_inset
  local name_width = content - layout.header_inset - layout.amount_width
  local name_lines = wrap_text(layout.name, name_font, name_width, 0) or { layout.name }

  if amount_text then
    self:add_text(amount_text, name_font, padding + content, y, accent_color, TEXT_ALIGN_RIGHT)
  end

  y = self:add_lines(name_lines, name_font, header_x, y, layout.text_color)
  y += layout.row_gap

  self:add_text(layout.category, small_font, header_x, y, accent_color)

  if equipped_text then
    self:add_text(layout.separator, small_font, header_x + category_width, y, layout.dim_color)
    self:add_text(equipped_text, small_font, header_x + category_width + layout.separator_width, y,
      layout.success_color)
  end

  y += font_size(small_font)

  local item_obj = self.item

  self.strip_x, self.strip_y = padding, header_top
  self.strip_width, self.strip_height = layout.strip_width, y - header_top
  self.strip_color = item_obj.special_color or item_obj.background_color or get_color('accent', accent_fallback)

  return y
end

--- Adds the description.
-- @param layout [Map see `PANEL:create_layout`]
-- @param y [Number bottom edge of the section above]
-- @return [Number the bottom edge of the section]
function PANEL:add_description(layout, y)
  local description, body_font = layout.description, layout.body_font
  local lines = wrap_text(description, body_font, layout.content, 0) or { description }

  return self:add_lines(lines, body_font, layout.padding, self:add_section(layout, y), layout.muted_color)
end

--- Adds the hint that tells how to see the details, if there is one.
-- @param layout [Map see `PANEL:create_layout`]
-- @param y [Number bottom edge of the section above]
-- @return [Number the bottom edge of the section]
function PANEL:add_hint(layout, y)
  if !layout.hint then return y end

  y = self:add_section(layout, y)

  self:add_text(layout.hint, layout.small_font, layout.padding, y, layout.dim_color)

  return y + font_size(layout.small_font)
end

--- Adds the fields that the item shows, if there are any: the name with the value next to it,
-- and the text of the field below them.
-- @param layout [Map see `PANEL:create_layout`]
-- @param y [Number bottom edge of the section above]
-- @return [Number the bottom edge of the section]
function PANEL:add_fields(layout, y)
  if #layout.fields == 0 then return y end

  local body_font = layout.body_font
  local padding, content, label_column = layout.padding, layout.content, layout.label_column
  local row_gap = layout.row_gap * 2

  y = self:add_section(layout, y)

  for _, field in ipairs(layout.fields) do
    if field.label then
      local label_lines = wrap_text(field.label, body_font, label_column, 0) or { field.label }
      local value_lines = wrap_value(field.value, body_font, content - label_column - layout.gap)
      local label_bottom = self:add_lines(label_lines, body_font, padding, y, layout.accent_color)
      local value_bottom = self:add_lines(value_lines, body_font, padding + label_column + layout.gap, y,
        layout.text_color)

      y = math_max(label_bottom, value_bottom)
    end

    if field.text then
      local text_lines = wrap_text(field.text, body_font, content, 0) or { field.text }

      y = self:add_lines(text_lines, body_font, padding, y, layout.muted_color)
    end

    y += row_gap
  end

  return y - row_gap
end

--- Adds the whole data of the item and its ids, for a player who may inspect items.
-- @param layout [Map see `PANEL:create_layout`]
-- @param y [Number bottom edge of the section above]
-- @return [Number the bottom edge of the section]
function PANEL:add_data(layout, y)
  if !layout.data_title then return y end

  local body_font, small_font = layout.body_font, layout.small_font
  local padding, key_column, row_gap = layout.padding, layout.key_column, layout.row_gap
  local value_width = layout.content - key_column - layout.gap

  y = self:add_section(layout, y)

  self:add_text(layout.data_title, small_font, padding, y, layout.accent_color)

  y += font_size(small_font) + row_gap * 2

  for _, field in ipairs(layout.data_fields) do
    local key_lines = wrap_text(field.key, body_font, key_column, 0) or { field.key }
    local value_lines = wrap_value(field.value, body_font, value_width)
    local key_bottom = self:add_lines(key_lines, body_font, padding, y, layout.dim_color)
    local value_bottom = self:add_lines(value_lines, body_font, padding + key_column + layout.gap, y,
      layout.text_color)

    y = math_max(key_bottom, value_bottom) + row_gap
  end

  if #layout.data_fields == 0 then
    self:add_text(t'ui.item.tooltip.no_data', body_font, padding, y, layout.muted_color)

    y += font_size(body_font)
  end

  y += row_gap * 2

  self:add_text(layout.footer, small_font, padding, y, layout.dim_color)

  return y + font_size(small_font)
end

--- Lays the card out for the item of its panel: measures and wraps its texts, places them and
-- sizes the card around them, at most as high as the screen leaves room for. With `expanded`
-- set, the details of the item are listed as well: the fields that the item shows to everyone
-- and, for a player who may inspect items, its whole data and its ids. Does nothing without an
-- item.
function PANEL:refresh()
  local target = self.target
  local item_obj = IsValid(target) and target.tooltip_item or nil

  if !item_obj then return end

  self.is_laid_out = false
  self.item, self.amount, self.data = item_obj, target.tooltip_amount, item_obj.data
  self.equipped = is_equipped(item_obj)
  self.text_count, self.divider_count = 0, 0

  local layout = self:create_layout()
  local padding = layout.padding
  local content = math_max(
    layout.min_content,
    self:measure_texts(layout),
    self:measure_fields(layout),
    self:measure_data(layout)
  )

  content = math_min(content, layout.max_content)
  layout.content = content

  local y = self:add_header(layout, padding)

  y = self:add_description(layout, y)
  y = self:add_hint(layout, y)
  y = self:add_fields(layout, y)
  y = self:add_data(layout, y)

  self.radius = get_option('corner_radius', math_scale(6))
  self.fill_color = ColorAlpha(get_color('surface_sunken', fill_fallback), 248)
  self.border_color = get_color('border', border_fallback)
  self.divider_color = get_color('border_light', divider_fallback)
  self.divider_x, self.divider_width = padding, content
  self.line_weight = layout.line_weight

  self:SetSize(content + padding * 2, math_min(y + padding, ScrH() - math_scale(screen_margin) * 2))

  self.is_laid_out = true
end

--- Moves the card next to the cursor: below it and to its right, or on the other side where
-- it would leave the screen, and never past the edges of the screen.
function PANEL:position()
  local x, y = get_cursor_pos()
  local w, h = self:GetSize()
  local scrw, scrh = ScrW(), ScrH()
  local offset = math_scale(18)
  local margin = math_scale(screen_margin)
  local pos_x, pos_y = x + offset, y + offset

  if pos_x + w > scrw - margin then
    pos_x = x - offset - w
  end

  if pos_y + h > scrh - margin then
    pos_y = y - offset - h
  end

  self:SetPos(
    math_clamp(pos_x, margin, math_max(scrw - w - margin, margin)),
    math_clamp(pos_y, margin, math_max(scrh - h - margin, margin))
  )
end

--- Called by the game when the cursor has come to rest on a panel that shows the card.
-- Lays the card out for the item of the panel and shows it after the tooltip delay.
-- @param panel [Panel the panel that `Item.set_tooltip` has been called for]
function PANEL:OpenForPanel(panel)
  local delay = isnumber(panel.numTooltipDelay) and panel.numTooltipDelay
    or tooltip_delay and tooltip_delay:GetFloat() or 0.5

  self.target = panel
  self.expanded = is_key_down(KEY_LSHIFT) or is_key_down(KEY_RSHIFT)
  self.show_at = RealTime() + delay

  self:refresh()
  self:position()
end

--- Called by the game when the cursor has left the panel of the card. Removes the card.
function PANEL:Close()
  self:Remove()
end

--- Keeps the card up to date while it is open: closes it once its panel is gone or shows no
-- item any more, lays it out again when a shift key has gone down or up, or the item, its data,
-- its amount or whether it is equipped have changed, fades it in after the delay, hides it while
-- something is dragged and moves it with the cursor.
function PANEL:Think()
  local target = self.target
  local item_obj = IsValid(target) and target.tooltip_item or nil

  if !item_obj then
    self:Close()

    return
  end

  local expanded = is_key_down(KEY_LSHIFT) or is_key_down(KEY_RSHIFT)

  if expanded != self.expanded or item_obj != self.item or item_obj.data != self.data
  or target.tooltip_amount != self.amount or is_equipped(item_obj) != self.equipped then
    self.expanded = expanded

    self:refresh()
  end

  local alpha = 0

  if !is_dragging() then
    alpha = math_clamp((RealTime() - self.show_at) / fade_time, 0, 1) * 255
  end

  self:SetAlpha(alpha)
  self:position()
end

--- Draws the card: its bordered background, the strip, the lines between its sections and its
-- texts, as `PANEL:refresh` has laid them out. Nothing is drawn unless the card has been laid
-- out completely.
-- @param w [Number]
-- @param h [Number]
function PANEL:Paint(w, h)
  if !self.is_laid_out then return end

  local radius = self.radius
  local line_weight = self.line_weight

  draw_rounded_box(radius, 0, 0, w, h, self.border_color)
  draw_rounded_box(math_max(radius - line_weight, 0), line_weight, line_weight, w - line_weight * 2,
    h - line_weight * 2, self.fill_color)
  draw_rounded_box(0, self.strip_x, self.strip_y, self.strip_width, self.strip_height, self.strip_color)

  surface_set_draw_color(self.divider_color)

  local dividers = self.dividers

  for i = 1, self.divider_count do
    surface_draw_rect(self.divider_x, dividers[i], self.divider_width, line_weight)
  end

  local texts = self.texts

  for i = 1, self.text_count do
    local entry = texts[i]

    draw_simple_text(entry.text, entry.font, entry.x, entry.y, entry.color, entry.align)
  end
end

vgui.Register('fl_item_tooltip', PANEL, 'Panel')
