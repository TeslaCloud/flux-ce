--- The money panel (`fl_currencies`): lists how much of every currency an entity holds, with
-- buttons to give or drop the money of the local player, or to take money from another entity
-- such as a container. It is created with `Currencies:create_panel`.

local t = t
local cable_send = Cable.send

local PANEL = {}
PANEL.padding = math.scale(8)

--- Sets the default title of the panel.
function PANEL:Init()
  self.title = t'ui.currency.title'

  self:DockPadding(self.padding, self.padding, self.padding, self.padding)
end

--- Draws the card of the panel.
-- @param w [Number]
-- @param h [Number]
function PANEL:Paint(w, h)
  Theme.hook('PaintSurface', self, w, h)
end

--- Draws the translated title in a tag above the panel.
-- @param w [Number]
-- @param h [Number]
function PANEL:PaintOver(w, h)
  if self.title then
    Theme.hook('PaintSectionTitle', self, t(self.title), w, h)
  end
end

--- Resizes the panel to fit the currency lines created by the last rebuild.
function PANEL:SizeToContents()
  self:SetSize(self.max_w + self.padding * 2 + math.scale_x(4), self.max_h + self.padding * 2)
end

--- Sets the entity whose money the panel shows. Call rebuild afterward to update it.
-- @param entity [Entity]
function PANEL:set_entity(entity)
  self.entity = entity
end

local function create_line_button(line, size, icon, tooltip, callback)
  local button = vgui.Create('fl_button', line)
  button:SetSize(size, size)
  button:SetDrawBackground(false)
  button:SetTooltip(tooltip)
  button:set_icon(icon)
  button:set_icon_size(size * 0.7)
  button:set_centered(true)
  button:Dock(RIGHT)
  button:DockMargin(math.scale(4), 0, 0, 0)
  button.DoClick = callback

  return button
end

--- Asks the local player for an amount of a currency, read with `Currencies:parse`, and
-- passes it on if it is above 0; tells the player that the amount is invalid otherwise.
-- @param currency_id [String]
-- @param title [String]
-- @param message [String]
-- @param default [String the text the prompt starts with]
-- @param callback [Function called with the whole amount]
local function request_amount(currency_id, title, message, default, callback)
  Derma_StringRequest(title, message, default, function(text)
    local value = Currencies:parse(currency_id, text)

    if value and value > 0 then
      callback(value)
    else
      PLAYER:notify('error.invalid_amount')
    end
  end)
end

--- Recreates a line for every visible currency, with give and drop buttons for the local
-- player's own money or a take button for the money of another entity. A line reads the
-- balance as `Currencies:format` writes it, with the name of the currency in front unless the
-- pattern of the currency names it already.
function PANEL:rebuild()
  self.max_w = 0
  self.max_h = 0
  self:Clear()

  local client = PLAYER
  local font = Theme.get_font('text_normal')
  local line_height = math.scale(30)

  for _, currency_id in ipairs(Currencies:get_visible(self.entity)) do
    local currency_data = Currencies:find_currency(currency_id)
    local amount = self.entity:get_money(currency_id)

    local line = vgui.Create('DPanel', self)
    line:SetPaintBackground(false)

    local text = Currencies:format(currency_id, amount)

    if !Currencies:get_format(currency_id):find('{name}', 1, true) then
      text = t('ui.currency.balance', { currency = t(currency_data.name), amount = text })
    end

    local label = vgui.Create('DLabel', line)
    label:SetText(text)
    label:SetFont(font)
    label:SetTextColor(Theme.get_color('text'))
    label:SizeToContents()
    label:Dock(FILL)

    local button_size = line_height - math.scale(4)
    local w = label:GetWide() + math.scale(16)

    if amount > 0 then
      if self.entity == client then
        create_line_button(line, button_size, 'fa-hand-holding-usd', t'ui.currency.give.title', function()
          local target = client:GetEyeTraceNoCursor().Entity

          request_amount(
            currency_id,
            t'ui.currency.give.title',
            t('ui.currency.give.message', { currency = t(currency_data.name) }),
            '',
            function(value)
              cable_send('fl_currency_give', value, currency_id, target)
            end
          )
        end)

        create_line_button(line, button_size, 'coins', t'ui.currency.drop.title', function()
          request_amount(
            currency_id,
            t'ui.currency.drop.title',
            t('ui.currency.drop.message', { currency = t(currency_data.name) }),
            '',
            function(value)
              cable_send('fl_currency_drop', value, currency_id)
            end
          )
        end)

        w += (button_size + math.scale(4)) * 2
      else
        create_line_button(line, button_size, 'angle-double-left', t'ui.currency.take.title', function()
          request_amount(
            currency_id,
            t'ui.currency.take.title',
            t('ui.currency.take.message', { currency = t(currency_data.name) }),
            Currencies:format_amount(currency_id, amount),
            function(value)
              cable_send('fl_currency_take', self.entity, value, currency_id)
            end
          )
        end)

        w += button_size + math.scale(4)
      end
    end

    line:SetSize(w, line_height)
    line:Dock(TOP)

    if line:GetWide() > self.max_w then
      self.max_w = line:GetWide()
    end

    self.max_h += line:GetTall()
  end

  self:SizeToContents()
end

vgui.Register('fl_currencies', PANEL, 'fl_base_panel')
