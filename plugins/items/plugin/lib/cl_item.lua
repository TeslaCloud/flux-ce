--- Client side of the Item library: what the card that describes an item (`fl_item_tooltip`)
-- shows of the custom data of the item, the function that makes a panel show the card, and
-- the one that draws a count on the slot of an item.
-- @module [Item]

local istable = istable
local isstring = isstring
local isnumber = isnumber
local tostring = tostring

const max_value_length = 240
const max_value_depth = 3

local count_color = Color(225, 225, 225)

mod 'Item'

--- Orders the keys of a table by their text, so that numbers and strings can be mixed.
local function compare_keys(first, second)
  return tostring(first) < tostring(second)
end

--- Returns the keys of a table, sorted by their text.
-- @param tab [Map]
-- @return [List<Any>]
local function sorted_keys(tab)
  local keys = {}

  for key in pairs(tab) do
    keys[#keys + 1] = key
  end

  table.sort(keys, compare_keys)

  return keys
end

--- Turns a value of the data of an item into a text: a string as it is, quoted inside of a
-- table; a table as its values in braces, a list without its keys and a map with them, sorted;
-- anything else as `tostring` gives it. Tables nested deeper than three levels are left out.
-- @param value [Any]
-- @param depth [Number how many tables the value is inside of]
-- @return [String]
local function format_value(value, depth)
  if isstring(value) then
    return (depth > 0 or value == '') and '"'..value..'"' or value
  end

  if !istable(value) or IsColor(value) then
    return tostring(value)
  end

  if next(value) == nil then return '{}' end
  if depth >= max_value_depth then return '{…}' end

  local parts = {}
  local count = #value
  local is_list = count > 0

  for _, key in ipairs(sorted_keys(value)) do
    if !isnumber(key) or key < 1 or key > count or key % 1 != 0 then
      is_list = false

      break
    end
  end

  if is_list then
    for i = 1, count do
      parts[i] = format_value(value[i], depth + 1)
    end
  else
    for _, key in ipairs(sorted_keys(value)) do
      parts[#parts + 1] = tostring(key)..' = '..format_value(value[key], depth + 1)
    end
  end

  return '{ '..table.concat(parts, ', ')..' }'
end

--- Puts a text on one line, with a space in place of its line breaks and of any other run of
-- whitespace, and cuts it after 240 characters, or bytes if it is not valid UTF-8.
-- @param text [String]
-- @return [String]
local function shorten(text)
  text = text:gsub('%s+', ' ')

  local length = utf8.len(text)

  if (length or #text) <= max_value_length then return text end

  return (length and text:utf8sub(1, max_value_length) or text:sub(1, max_value_length))..'…'
end

--- Orders the fields that an item shows by their `order`, then by their key.
local function compare_fields(first, second)
  if first.order != second.order then
    return first.order < second.order
  end

  return first.key < second.key
end

--- Returns the definitions of the fields that an item shows by their data key. A key that is
-- listed without a definition gets true, unless it has a definition, or false, as well.
-- @param visible_data [Map]
-- @return [Map]
local function get_definitions(visible_data)
  local definitions = {}

  for key, definition in pairs(visible_data) do
    if isstring(key) then
      definitions[key] = definition
    elseif isstring(definition) and definitions[definition] == nil then
      definitions[definition] = true
    end
  end

  return definitions
end

--- Returns the fields of the data of an item that every player may see on its card, as the
-- `visible_data` of the item defines them (see `ItemBase`), ready to be shown. A field whose
-- value is not set is left out, and so is one whose `format` returns nil. The value is put on
-- one line and cut after 240 characters. Client-side only.
-- @param item_obj [Item an instance or a template]
-- @return [List<Map> key (String the data key), label (String the translated name, nil for a
--   field that only has a text), value (String the value as text) and text (String the
--   translated text of the field with the value put in, nil without one), in the order of the
--   `order` of the fields and then of their keys]
function Item.get_visible_fields(item_obj)
  local visible_data, data = item_obj.visible_data, item_obj.data
  local fields = {}

  if !istable(visible_data) or !istable(data) then return fields end

  for key, definition in pairs(get_definitions(visible_data)) do
    local value = data[key]

    if value != nil then
      if isstring(definition) then
        definition = { name = definition }
      elseif !istable(definition) then
        definition = definition ? {} : nil
      end

      local shown = value

      if definition and isfunction(definition.format) then
        shown = definition.format(item_obj, value)
      end

      if definition and shown != nil then
        local value_text = shorten(isstring(shown) and t(shown) or format_value(shown, 0))
        local text = definition.text and t(definition.text, { value = value_text }) or nil
        local label = definition.name and t(definition.name) or (!text and key or nil)

        fields[#fields + 1] = {
          key = key,
          order = tonumber(definition.order) or 0,
          label = label,
          value = value_text,
          text = text
        }
      end
    end
  end

  table.sort(fields, compare_fields)

  return fields
end

--- Returns every value of the data of an item as a text on one line, cut after 240 characters.
-- Client-side only.
-- @param item_obj [Item an instance or a template]
-- @return [List<Map> key (String the data key) and value (String the value as text), sorted by
--   the keys]
function Item.get_data_fields(item_obj)
  local data = item_obj.data
  local fields = {}

  if !istable(data) then return fields end

  for i, key in ipairs(sorted_keys(data)) do
    fields[i] = { key = tostring(key), value = shorten(format_value(data[key], 0)) }
  end

  return fields
end

--- Checks whether a player may inspect items: see the whole data of an item, the ID of the
-- item and the id of the instance on its card, which takes the `inspect_items` permission.
-- Everyone else sees the fields that the item shows (see `Item.get_visible_fields`).
-- Client-side only.
-- @param client [Player]
-- @return [Boolean]
function Item.can_inspect(client)
  return IsValid(client) and client:can('inspect_items') == true
end

--- Makes a panel show the card of an item as its tooltip (see `fl_item_tooltip`) in place of
-- a text, or stop showing one. The card reads the item and the amount from the panel while it
-- is open, so calling this again while the cursor is over the panel updates it. Client-side
-- only.
-- ```
-- Item.set_tooltip(icon, item_obj)
-- Item.set_tooltip(slot, item_obj, #instance_ids)
-- ```
-- @param panel [Panel]
-- @param item_obj [Item/Nil an instance or a template; nil takes the card off the panel]
-- @param amount=nil [Number how many of the item the panel stands for, shown next to the name
--   unless it is 1]
function Item.set_tooltip(panel, item_obj, amount)
  panel.tooltip_item = item_obj or nil
  panel.tooltip_amount = item_obj and amount or nil

  panel:SetTooltip(false)
  panel:SetTooltipPanelOverride(item_obj ? 'fl_item_tooltip' : nil)
end

--- Draws a count, such as the uses an item has left or the rounds it holds, at the top right
-- of the inventory or hotbar slot of the item; called from the `paint_over_slot` callback of
-- the item. Client-side only.
-- @param text [String]
-- @param w [Number width of the slot]
function Item.draw_slot_count(text, w)
  local font = Theme.get_font('text_smallest')
  local text_w, _text_h = util.text_size(text, font)

  draw.SimpleText(text, font, w - text_w - math.scale_x(4), math.scale(4), count_color)
end
