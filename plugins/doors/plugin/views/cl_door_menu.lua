--- The door settings menu (`fl_door_menu`): a frame with a row for every door property that
-- defines create_panel, and a conditions editor for the door. The changes are sent to the
-- server when the menu is closed.

local PANEL = {}

--- Sets up the frame with the list of door properties and the conditions editor.
function PANEL:Init()
  self:SetSize(ScrW() * 0.25, ScrH() * 0.4)
  self:Center()
  self:SetTitle(t'ui.door.title')

  self:MakePopup()

  self.door_data = {}

  self.properties = vgui.Create('DProperties', self)
  self.properties:SetSize(self:GetWide() - 10, self:GetTall() * 0.5)
  self.properties:Dock(TOP)

  self.conditions = vgui.Create('fl_conditions', self)
  self.conditions:SetSize(self:GetWide() - 10, self:GetTall() - self.properties:GetTall() - 34)
  self.conditions:Dock(TOP)
  self.conditions:update()
end

--- Closes the menu when F3 is pressed.
-- @param key [Number key code]
function PANEL:OnKeyCodePressed(key)
  if key == KEY_F3 then
    self:safe_remove()
  end
end

--- Sends the changed properties and the conditions of the door to the server. A property with
-- a read function sends what it makes of the value of its row, and nothing when it gives nil.
function PANEL:OnRemove()
  CloseDermaMenus()

  local door = self:get_door()

  for property_id, value in pairs(self:get_door_data()) do
    local read = Doors.properties[property_id]?.read

    if read then
      value = read(door, value)
    end

    if value != nil then
      Cable.send('fl_send_door_data', door, property_id, value)
    end
  end

  Cable.send('fl_send_door_conditions', door, self.conditions:get_conditions())
end

--- Sets the door to edit, creates the rows for its properties
-- and fills the conditions editor.
-- @param entity [Entity the door]
-- @param conditions=nil [List condition nodes that are currently set on the door]
function PANEL:set_door(entity, conditions)
  self.door = entity

  for property_id, property in pairs(Doors.properties) do
    if property.create_panel then
      local value = property.get_save_data and property.get_save_data(entity)

      local row = property.create_panel(entity, self)

      if row then
        row:SetValue(value)
        row.DataChanged = function(_pnl, data)
          self.door_data[property_id] = data
        end
      end
    end
  end

  if conditions then
    self.conditions:set_conditions(self.conditions.root, conditions)
  end
end

--- Returns the door that is being edited.
-- @return [Entity the door, or nil if it has not been set yet]
function PANEL:get_door()
  return self.door
end

--- Returns the properties that were changed in the menu.
-- @return [Map changed values keyed by property id]
function PANEL:get_door_data()
  return self.door_data
end

vgui.Register('fl_door_menu', PANEL, 'DFrame')
