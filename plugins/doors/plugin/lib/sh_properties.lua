--- Registers the door properties that come with the Doors plugin ('name', 'title_type',
-- 'skin', 'bodygroups', 'locked', 'ownable' and 'price'), each stored in the column of the
-- `doors` table named after it, and the 'center' title type.

if !Doors then
  PLUGIN:set_global('Doors')
end

--- The most characters the name of a door may have.
const name_length = 64

local title_white = Color(255, 255, 255)
local title_outline = Color(0, 0, 0)
local title_background = Color(0, 0, 0)

Doors:register_property('name', {
  column = 'name',
  --- Returns the name of the door.
  -- @param entity [Entity the door]
  -- @return [String the name, or an empty string if the door has no name]
  get_save_data = entity -> entity:get_nv('fl_name', ''),
  --- Sets the networked name of the door.
  -- @param entity [Entity the door]
  -- @param data [String the name]
  on_load = function(entity, data)
    entity:set_nv('fl_name', data)
  end,
  --- Accepts a name that is valid UTF-8 text of at most 64 characters.
  -- @param _entity [Entity the door]
  -- @param data [Any the name sent by the door menu]
  -- @return [Boolean]
  validate = function(_entity, data)
    local length = isstring(data) and utf8.len(data)

    return isnumber(length) and length <= name_length
  end,
  --- Creates the text row for the name of the door in the door menu.
  -- @param _entity [Entity the door]
  -- @param panel [Panel the fl_door_menu panel]
  -- @return [Panel the created property row]
  create_panel = function(_entity, panel)
    local name = panel.properties:CreateRow(t'door.categories.general', t'door.properties.name')
    name:Setup('Generic')

    return name
  end
})

Doors:register_property('title_type', {
  column = 'title_type',
  --- Returns the id of the title type of the door.
  -- @param entity [Entity the door]
  -- @return [String the title type id, or nil if it has never been set]
  get_save_data = entity -> entity:get_nv('fl_title_type'),
  --- Sets the networked title type of the door.
  -- @param entity [Entity the door]
  -- @param data [String title type id, an empty string to disable the title]
  on_load = function(entity, data)
    entity:set_nv('fl_title_type', data)
  end,
  --- Accepts the id of a registered title type, or an empty string.
  -- @param _entity [Entity the door]
  -- @param data [Any the title type id sent by the door menu]
  -- @return [Boolean]
  validate = |_entity, data| -> isstring(data) and (data == '' or Doors.title_types[data] != nil),
  --- Creates the combo box row with all registered title types in the door menu.
  -- @param _entity [Entity the door]
  -- @param panel [Panel the fl_door_menu panel]
  -- @return [Panel the created property row]
  create_panel = function(_entity, panel)
    local title_type = panel.properties:CreateRow(t'door.categories.general', t'door.properties.title_type.name')
    title_type:Setup('Combo', { text = t'door.properties.title_type.select' })

    for type_id, type_data in pairs(Doors.title_types) do
      title_type:AddChoice(t(type_data.name), type_id)
    end

    title_type:AddChoice(t'door.title_type.none', '')

    return title_type
  end
})

Doors:register_property('skin', {
  column = 'skin',
  --- Returns the skin of the door.
  -- @param entity [Entity the door]
  -- @return [Number the skin index]
  get_save_data = entity -> entity:GetSkin(),
  --- Sets the skin of the door.
  -- @param entity [Entity the door]
  -- @param data [Number the skin index]
  on_load = function(entity, data)
    entity:SetSkin(data)
  end,
  --- Accepts a skin index that the model of the door has.
  -- @param entity [Entity the door]
  -- @param data [Any the skin index sent by the door menu]
  -- @return [Boolean]
  validate = |entity, data| -> isnumber(data) and data >= 0 and data < entity:SkinCount() and data == math.floor(data)
})

Doors:register_property('bodygroups', {
  column = 'bodygroups',
  --- Returns the bodygroups of the door.
  -- @param entity [Entity the door]
  -- @return [List the value of every bodygroup of the door, the first entry being that of
  --   bodygroup 0]
  get_save_data = function(entity)
    local values = {}

    for _, bodygroup in ipairs(entity:GetBodyGroups() or {}) do
      values[bodygroup.id + 1] = entity:GetBodygroup(bodygroup.id)
    end

    return values
  end,
  --- Sets the bodygroups of the door with Entity:SetBodygroup.
  -- @param entity [Entity the door]
  -- @param data [List the bodygroups that were saved by get_save_data; entries that are not
  --   numbers are skipped]
  on_load = function(entity, data)
    if !istable(data) then return end

    for index, value in ipairs(data) do
      if isnumber(value) then
        entity:SetBodygroup(index - 1, value)
      end
    end
  end
})

Doors:register_property('locked', {
  column = 'locked',
  --- Returns whether the door is locked: the networked value, which changes as soon as the
  -- door is locked or unlocked, or, on the server, the state of the door while the value has
  -- never been set, as the map has left it.
  -- @param entity [Entity the door]
  -- @return [Boolean]
  get_save_data = function(entity)
    local locked = entity:get_nv('fl_locked')

    if locked == nil and SERVER then
      locked = entity:GetInternalVariable('m_bLocked')
    end

    return locked
  end,
  --- Locks or unlocks the door and networks its new state. Serverside only.
  -- @param entity [Entity the door]
  -- @param data [Boolean true to lock the door; other values are converted with tobool]
  on_load = function(entity, data)
    data = tobool(data)

    entity:Fire(data ? 'Lock' : 'Unlock')

    entity:set_nv('fl_locked', data)
  end,
  --- Creates the checkbox row for the lock state of the door in the door menu.
  -- @param _entity [Entity the door]
  -- @param panel [Panel the fl_door_menu panel]
  -- @return [Panel the created property row]
  create_panel = function(_entity, panel)
    local locked = panel.properties:CreateRow(t'door.categories.general', t'door.properties.locked')
    locked:Setup('Boolean')

    return locked
  end
})

Doors:register_property('ownable', {
  column = 'ownable',
  --- Returns whether the door can be owned.
  -- @param entity [Entity the door]
  -- @return [Boolean]
  get_save_data = entity -> entity:get_nv('fl_door_ownable', false),
  --- Makes the door, and the doors linked with it, ownable or not. The owner of a door that
  -- stops being ownable loses it. Serverside only.
  -- @param entity [Entity the door]
  -- @param data [Boolean true to let characters own the door; other values are converted
  --   with tobool]
  on_load = function(entity, data)
    Doors:set_ownable(entity, tobool(data))
  end,
  --- Creates the checkbox row that makes the door ownable in the door menu.
  -- @param _entity [Entity the door]
  -- @param panel [Panel the fl_door_menu panel]
  -- @return [Panel the created property row]
  create_panel = function(_entity, panel)
    local ownable = panel.properties:CreateRow(t'door.categories.ownership', t'door.properties.ownable')
    ownable:Setup('Boolean')

    return ownable
  end
})

Doors:register_property('price', {
  column = 'price',
  --- Returns the price that staff have set for the door, a whole amount of the smallest unit of
  -- the default currency.
  -- @param entity [Entity the door]
  -- @return [Number/String the price on the server, nil if the door has none; on the client the
  --   price as a person reads it (see `Currencies:format_amount`), an empty string if the door
  --   has none]
  get_save_data = function(entity)
    local price = entity:get_nv('fl_door_price')

    if SERVER then
      return price
    end

    local currency = Currencies and Currencies:get_default_currency()

    if !price or !currency then
      return ''
    end

    return Currencies:format_amount(currency, price)
  end,
  --- Sets the price of the door and of the doors linked with it. Serverside only.
  -- @param entity [Entity the door]
  -- @param data [Number/String the price; anything that is not a number makes the door
  --   cost what the doors_price config says]
  on_load = function(entity, data)
    Doors:set_price(entity, tonumber(data))
  end,
  --- Accepts an empty string for the default price, or a price that `Doors:is_valid_price`
  -- accepts.
  -- @param _entity [Entity the door]
  -- @param data [Any the price sent by the door menu]
  -- @return [Boolean]
  validate = |_entity, data| -> data == '' or Doors:is_valid_price(data),
  --- Reads the price that has been typed into the door menu with `Currencies:parse`, in the
  -- default currency, and tells the local player when it is not an amount of that currency.
  -- Clientside only.
  -- @param _entity [Entity the door]
  -- @param text [String what has been typed]
  -- @return [Number/String the whole price, an empty string for the default price; nil if the
  --   text is not an amount]
  read = function(_entity, text)
    if !isstring(text) then return end
    if text:Trim() == '' then return '' end

    local currency = Currencies and Currencies:get_default_currency()
    local price = currency and Currencies:parse(currency, text)

    if !price then
      PLAYER:notify('error.invalid_amount')
    end

    return price
  end,
  --- Creates the text row for the price of the door in the door menu.
  -- @param _entity [Entity the door]
  -- @param panel [Panel the fl_door_menu panel]
  -- @return [Panel the created property row]
  create_panel = function(_entity, panel)
    local price = panel.properties:CreateRow(t'door.categories.ownership', t'door.properties.price')
    price:Setup('Generic')

    return price
  end
})

Doors:register_title_type('center', {
  name = 'door.title_type.center',
  --- Draws the name of the door on a background box with white bars above and below it,
  -- a quarter of the door's height away from the center of the door, and the status of the
  -- door (see `Doors:get_status_text`) in a smaller font below it. A door without a name
  -- only gets its status drawn, and nothing is drawn if it has no status either.
  -- @param entity [Entity the door]
  -- @param _w [Number width of the door face in drawing units]
  -- @param h [Number height of the door face in drawing units]
  -- @param alpha [Number opacity that fades with distance, up to 255]
  draw = function(entity, _w, h, alpha)
    local text = entity:get_nv('fl_name', '')
    local status = Doors:get_status_text(entity)
    local font = Theme.get_font('text_3d2d')
    local has_text = text != ''

    if !has_text and !status then return end

    local text_w, text_h = util.text_size(text, font)
    local quarter_h = -h * 0.25
    local box_x, box_y = -text_w * 0.55, quarter_h - text_h * 0.55
    local box_w, box_h = text_w * 1.1, text_h * 1.1
    local status_y = quarter_h
    local white = title_white
    local outline = title_outline

    white.a = alpha
    outline.a = alpha

    if has_text then
      local background = Theme.get_color('background')

      title_background.r, title_background.g, title_background.b = background.r, background.g, background.b
      title_background.a = alpha

      Shadow.rounded_box(box_x, box_y, box_w, box_h, title_background)
      Shadow.rounded_box(box_x - 4, box_y, box_w + 8, 4, white, 2)
      Shadow.rounded_box(box_x - 4, box_y + box_h, box_w + 8, 4, white, 2)

      draw.SimpleTextOutlined(
        text,
        font,
        -text_w * 0.5,
        quarter_h - text_h * 0.5,
        white,
        nil,
        nil,
        1,
        outline
      )

      status_y = box_y + box_h + 16
    end

    if status then
      local status_font = font and Font.size(font, 128) or font
      local status_w, _status_h = util.text_size(status, status_font)

      draw.SimpleTextOutlined(
        status,
        status_font,
        -status_w * 0.5,
        status_y,
        white,
        nil,
        nil,
        1,
        outline
      )
    end
  end
})
