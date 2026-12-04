--- The tab menu (`fl_tab_menu`): the full screen menu that opens in place of the scoreboard,
-- with a bar of buttons at the top and one content panel open at a time.
-- The gamemode creates it through the theme's 'tab_menu' panel when the scoreboard key is
-- pressed. Plugins add their entries in the `AddTabMenuItems` hook by calling `add_menu_item`
-- with the class of the panel to open. When an entry is clicked the menu creates that panel,
-- sizes it with the panel's `get_menu_size`, calls its `rebuild` and runs the
-- `MenuPanelOpened` hook. The panel that was open when the menu closed is opened again the
-- next time. `open_panel` switches to another entry and `close_menu` closes the menu, which
-- runs the `TabMenuClosed` hook. `set_faded` fades the menu out of the way, so that the
-- world behind it can be seen while something is dragged out of it. Code that wants the menu
-- opened or closed goes through `Flux.TabMenu`.

local IsValid = IsValid

local PANEL = {}
PANEL.menu_items = {}
PANEL.buttons = {}
PANEL.active_panel = nil

--- Builds the full screen tab menu: slides the button bar in, collects the menu items
-- through the AddTabMenuItems hook, creates a button for each of them and opens the panel
-- that was open last time, or the default one.
function PANEL:Init()
  local scrw, scrh = ScrW(), ScrH()

  Shadow.set_blur_fps(0)
  self.blur_alpha = 0
  self.blur_target = 1

  self:SetPos(0, 0)
  self:SetSize(scrw, scrh)

  --- Asks where the buttons of the tab menu's button bar start.
  -- Called on the client while the tab menu is being built, before its buttons are created.
  -- @param menu [Panel The `fl_tab_menu` being built]
  -- @return [Number X position of the first button in the bar; 0 when nothing is returned,
  --   Number Y position of the buttons; 0 when nothing is returned]
  local cur_x, cur_y = hook.Run('GetTabMenuButtonPosition', self)
  local offset = math.scale(16)
  local gap = math.scale(6)
  local bar_height = Theme.get_option('tab_menu_bar_height', math.scale(64))
  local button_height = Theme.get_option('tab_menu_button_height', math.scale(40))
  local button_y = math.floor(bar_height * 0.5 - button_height * 0.5)
  local icon_size = math.scale(18)
  local font = Theme.get_font('main_menu_normal')

  self.button_panel = vgui.Create('EditablePanel', self)
  self.button_panel:SetPos(0, -bar_height)
  self.button_panel:SetSize(scrw, bar_height)
  self.button_panel.Paint = function(_p, w, h)
    Theme.hook('PaintTabMenuButtonPanel', self, w, h)
  end

  self.button_panel:MoveTo(0, 0, Theme.get_option('menu_anim_duration'), 0, 0.5)

  cur_x = cur_x or offset
  cur_y = cur_y or button_y

  self.close_button = vgui.Create('fl_button', self.button_panel)
  self.close_button:SetPos(cur_x, cur_y)
  self.close_button:SetDrawBackground(true)
  self.close_button:set_draw_outline(true)
  self.close_button:SetFont(font)
  self.close_button:set_text(t'ui.tab_menu.close_menu')
  self.close_button:set_icon('fa-times')
  self.close_button:set_icon_size(icon_size)
  self.close_button:set_centered(true)
  self.close_button:set_text_offset(offset)
  self.close_button:SizeToContentsX()
  self.close_button:SetTall(button_height)
  self.close_button.DoClick = function(_btn)
    self:close_menu()
  end

  cur_x = cur_x + self.close_button:GetWide() + offset * 2

  self.menu_items = {}
  self.buttons = {}

  --- Called on the client every time the tab menu is opened, to collect its items.
  -- Handlers register their buttons and panels with the menu's `add_menu_item`.
  -- @param menu [Panel The `fl_tab_menu` being built]
  hook.Run('AddTabMenuItems', self)

  for _, menu_item in ipairs(self.menu_items) do
    local button = vgui.Create('fl_button', self.button_panel)
    button:SetTall(button_height)
    button:SetDrawBackground(true)
    button:SetPos(cur_x, cur_y)
    button:SetTooltip(menu_item.title)
    button:SetFont(font)
    button:set_text_offset(offset)
    button:set_text(menu_item.title)
    button:set_icon(menu_item.icon)
    button:set_centered(true)
    button:set_icon_size(icon_size)
    button:set_background_color(nil)
    button:SizeToContentsX()

    button.DoClick = function(btn)
      if IsValid(self.active_panel) and menu_item.id == self.active_panel.id then return end

      if menu_item.override then
        menu_item.override(self, btn)

        return
      end

      if menu_item.panel then
        surface.PlaySound('garrysmod/ui_hover.wav')

        if IsValid(self.active_panel) then
          if self.active_panel.on_change then
            self.active_panel:on_change()
          end

          self.active_panel:safe_remove()

          self.active_button:set_active(false)
        end

        self.active_panel = vgui.Create(menu_item.panel, self)

        if !IsValid(self.active_panel) then
          ErrorNoHalt("The '"..tostring(menu_item.id).."' tab menu item has an unknown panel class '"..
            tostring(menu_item.panel).."'!\n")

          return
        end

        if self.active_panel.get_menu_size then
          self.active_panel:SetSize(self.active_panel:get_menu_size())
        else
          self.active_panel:SetSize(scrw * 0.5, scrh * 0.5)
        end

        self.active_button = btn
        self.active_button:set_active(true)

        if self.active_panel.rebuild then
          self.active_panel:rebuild()
        end

        self.active_panel.id = menu_item.id

        --- Called on the client when a panel of the tab menu is opened, after the panel has
        -- been created, sized and rebuilt.
        -- The gamemode centers the panel in the menu.
        -- @param menu_panel [Panel The `fl_tab_menu`]
        -- @param active_panel [Panel The panel that has been opened]
        hook.Run('MenuPanelOpened', self, self.active_panel)
      end

      if menu_item.callback then
        menu_item.callback(self, button)
      end
    end

    cur_x = cur_x + button:GetWide() + gap

    if cur_x >= scrw - button:GetWide() then
      cur_y = cur_y + button_height + gap
      cur_x = offset
    end

    self.buttons[menu_item.id] = button

    if menu_item.default and !self.default_panel then
      self.default_panel = menu_item.id
    end
  end

  if !self:open_panel(PLAYER.tab_panel) then
    self:open_panel(self.default_panel)
  end
end

--- Shows the panel of a menu item, as if its button had been clicked.
-- @param id [String ID the item was added under with add_menu_item]
-- @return [Boolean false if the menu has no such item]
function PANEL:open_panel(id)
  local button = id != nil and self.buttons[id]

  if !IsValid(button) then return false end

  button:DoClick()

  return true
end

--- Deactivates the active button once its panel is gone.
function PANEL:Think()
  if !IsValid(self.active_panel) and IsValid(self.active_button) then
    self.active_button:set_active(false)
  end
end

--- Closes the menu when the key bound to the scoreboard (`+showscores`, TAB if it is not
-- bound) is pressed.
-- @param key [Number key code, one of the KEY_ enums]
function PANEL:OnKeyCodePressed(key)
  if key == input.GetKeyCode(input.LookupBinding('+showscores') or 'tab') then
    self:close_menu()
  end
end

--- Delegates drawing of the menu to the active theme's PaintTabMenu hook.
-- @param w [Number panel width]
-- @param h [Number panel height]
function PANEL:Paint(w, h)
  Theme.hook('PaintTabMenu', self, w, h)
end

--- Registers an item in the tab menu: a button that can open a panel. Meant to be called
-- from the AddTabMenuItems hook; buttons are ordered by ascending priority.
-- The opened panel may define get_menu_size, rebuild, on_change and on_close, which the
-- menu calls when appropriate.
-- ```
-- function Items:AddTabMenuItems(menu)
--   menu:add_menu_item('inventory', {
--     title = 'Inventory',
--     panel = 'fl_inventory_menu',
--     icon = 'fa-briefcase',
--     default = true,
--     priority = 30,
--     callback = function(menu_panel, button)
--       local inv = menu_panel.active_panel
--       inv:SetTitle('Inventory')
--     end
--   })
-- end
-- ```
-- @param id [String unique ID of the item]
-- @param data [Map item options: priority (Number buttons are ordered by ascending priority,
--   50 by default), title (String), icon (String FontAwesome ID), panel (String VGUI class to
--   open on click),
--   default (Boolean the item with the lowest priority that sets it opens when none was
--   open before),
--   callback (Function(menu_panel, button) called after the click was handled),
--   override (Function(menu_panel, button) called instead of opening a panel)]
-- @param _index=nil [Number unused]
function PANEL:add_menu_item(id, data, _index)
  data.id = id
  data.title = data.title or 'error'
  data.icon = data.icon or false
  data.priority = tonumber(data.priority) or 50

  table.insert(self.menu_items, data)
  table.sort(self.menu_items, |a, b| -> a.priority < b.priority)
end

--- Fades the whole menu out, its blur and tint included, so that the world behind it can be
-- seen, or fades it back in. The menu keeps taking the mouse while it is faded: panels fade
-- it while something is dragged out of them onto the world, and the drop still reaches the
-- receivers of the menu. Does nothing while the menu is closing.
-- @param faded [Boolean true to fade the menu out, false to bring it back]
function PANEL:set_faded(faded)
  faded = faded == true

  if self.closing or self:is_faded() == faded then return end

  self.faded = faded
  self.blur_target = faded ? 0 : 1

  self:Stop()
  self:AlphaTo(faded ? 0 : 255, Theme.get_option('menu_anim_duration') * 0.5, 0)
end

--- Checks whether the menu has been faded out with set_faded.
-- @return [Boolean]
function PANEL:is_faded()
  return self.faded == true
end

--- Closes the menu: ends a drag that started in the menu, or the wait for one, without dropping
-- what is dragged, takes the mouse capture from its panel and gives the mouse and the keyboard
-- back to the game at once, so that the cursor hides and keys reach their binds during the
-- closing animation. Then fades the active panel out, remembers it for the next time the menu
-- opens, calls its on_close method, slides the button bar away before removing the menu and
-- runs the TabMenuClosed hook. Does nothing if the menu is closing already.
function PANEL:close_menu()
  if self.closing then return end

  self.closing = true
  self.blur_target = 0

  local drag_source = dragndrop.m_DraggingMain or dragndrop.m_DragWatch

  if IsValid(drag_source) and drag_source:HasParent(self) then
    dragndrop.StopDragging()
    drag_source:MouseCapture(false)
  end

  self:SetMouseInputEnabled(false)
  self:SetKeyboardInputEnabled(false)

  if IsValid(self.active_panel) then
    self.active_panel:AlphaTo(0, Theme.get_option('menu_anim_duration'), 0)

    PLAYER.tab_panel = self.active_panel.id

    if self.active_panel.on_close then
      self.active_panel:on_close()
    end
  end

  self.button_panel:MoveTo(0, -self.button_panel:GetTall(), Theme.get_option('menu_anim_duration'), 0, 0.5, function()
    self:safe_remove()

    if Flux.tab_menu == self or !IsValid(Flux.tab_menu) then
      Shadow.set_blur_fps()
    end
  end)

  --- Called on the client when the tab menu starts to close, whether the player closed it or
  -- code did, after the `on_close` method of its open panel has been called. The menu is
  -- still valid at that point: it is removed once its closing animation has finished.
  -- @param menu [Panel The tab menu that is closing]
  hook.Run('TabMenuClosed', self)
end

vgui.Register('fl_tab_menu', PANEL, 'EditablePanel')
