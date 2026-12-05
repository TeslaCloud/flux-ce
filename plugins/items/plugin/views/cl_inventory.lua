--- The `fl_inventory` panel displays an inventory as a grid of `fl_inventory_item` slots
-- and lets the player drag items around.
-- It is created with `Inventory:create_panel` and is rebuilt every time the inventory is
-- synchronized. Dropping an item onto a slot asks the server to move it there, or to combine it
-- with the item there if either of them can be used on the other (see `lib/sh_combine.lua`).
-- An entry of the hotbar dropped onto an item is combined with it the same way. The parent of
-- the panel is a background: dropping an item onto its thin air asks the server to drop it into
-- the world, and dropping it onto anything else on it, the parts of the panel around its slots
-- included, keeps it where it is (`Inventories.receive_item_on_background`). Pressing R rotates
-- the item that is being dragged.
-- Any other entry of the hotbar dropped onto the panel is taken off the hotbar if the inventory
-- is part of the storage of the local player and stays otherwise (see
-- `lib/cl_hotbar_input.lua`).

local IsValid = IsValid

local PANEL = {}
PANEL.title = nil
PANEL.slot_size = math.scale(64)
PANEL.slot_padding = math.scale(3)

--- Creates the scrollable grid of slots and makes it accept dragged items and entries of the
-- hotbar. The parent panel becomes a background for items: dropped onto its thin air they are
-- dropped into the world, and onto anything else on it they stay (see
-- `Inventories.receive_item_on_background`).
function PANEL:Init()
  self:RequestFocus()
  self.slot_panels = {}

  self:Receiver('fl_hotbar', Hotbar.receive_entry_on_inventory)

  self.horizontal_scroll = vgui.Create('DHorizontalScroller', self)
  self.horizontal_scroll.OnMouseWheeled = function(pnl, dlta)
    if !input.IsKeyDown(KEY_LSHIFT) then return false end

    pnl.OffsetX += dlta * -30
    pnl:InvalidateLayout(true)

    return true
  end

  self.scroll = vgui.Create('DScrollPanel', self)
  self.scroll:GetVBar().OnMouseWheeled = function(pnl, dlta)
    if input.IsKeyDown(KEY_LSHIFT) then return false end

    return pnl:AddScroll(dlta * -2)
  end

  self.scroll:GetCanvas():Receiver('fl_item', function(receiver, dropped, is_dropped, _menu_index, mouse_x, mouse_y)
    dropped = dropped[1]

    if dropped:IsVisible() then
      self:start_dragging(dropped)
    end

    if is_dropped then
      self:on_drop(dropped)
    else
      local slot_w, slot_h = dropped:get_item_size()
      local drop_slot = Flux.inventory_drop_slot
      local is_multislot = self:is_multislot()
      local slot_size = self:get_slot_size()
      local w, h = 0, 0

      if is_multislot and (slot_w > 1 or slot_h > 1) then
        w, h = (slot_w - 1) * 0.5 * slot_size, (slot_h - 1) * 0.5 * slot_size
      end

      local slot = receiver:GetClosestChild(mouse_x - w, mouse_y - h)

      slot.is_hovered = true

      if IsValid(drop_slot) then
        if slot != drop_slot then
          drop_slot.is_hovered = false
        else
          return
        end
      end

      local slot_x, slot_y = slot:get_item_pos()
      local inventory_width, inventory_height = self:get_inventory_size()

      if is_multislot then
        if slot_x + slot_w - 1 > inventory_width or slot_y + slot_h - 1 > inventory_height then
          slot.out_of_bounds = true
        else
          slot.out_of_bounds = false
        end
      end

      Flux.inventory_drop_slot = slot
    end
  end)

  self.horizontal_scroll:AddPanel(self.scroll)

  local parent = self:GetParent()

  if IsValid(parent) then
    parent:Receiver('fl_item', Inventories.receive_item_on_background)
  end
end

--- Rotates the item that is being dragged when R is pressed.
-- @param key [Number KEY_ enumerator]
function PANEL:OnKeyCodePressed(key)
  local droppable = dragndrop.GetDroppable('fl_item')

  if droppable then
    droppable = droppable[1]

    if key == KEY_R and IsValid(droppable) then
      droppable:turn()

      local drop_slot = Flux.inventory_drop_slot

      if IsValid(drop_slot) then
        drop_slot.is_hovered = false
        Flux.inventory_drop_slot = nil
      end
    end
  end
end

--- Resizes the scroll panels to fit the grid of slots.
-- @param w [Number]
-- @param h [Number]
function PANEL:PerformLayout(w, h)
  local slot_size, slot_padding = self:get_slot_size(), self:get_slot_padding()
  local width = (slot_size + slot_padding) * self:get_inventory_width() - slot_padding
  local height = (slot_size + slot_padding) * self:get_inventory_height() - slot_padding

  if height > h then
    width = width + math.scale_x(16) + slot_padding
  end

  self.scroll:SetWide(width)
  self.horizontal_scroll:SetSize(math.min(w, width), math.min(h, height))
end

--- Draws the background of the inventory using the theme.
-- @param w [Number]
-- @param h [Number]
function PANEL:Paint(w, h)
  Theme.hook('PaintInventoryBackground', self, w, h)
end

--- Draws over the inventory using the theme.
-- @param w [Number]
-- @param h [Number]
function PANEL:PaintOver(w, h)
  Theme.hook('PaintOverInventoryBackground', self, w, h)
end

--- Resizes the panel so that all slots of the inventory fit in it.
function PANEL:SizeToContents()
  local slot_size, slot_padding = self:get_slot_size(), self:get_slot_padding()
  local width = (slot_size + slot_padding) * self:get_inventory_width() - slot_padding
  local height = (slot_size + slot_padding) * self:get_inventory_height() - slot_padding

  self:SetSize(width, height)
end

--- Hides the item panel that is being dragged and puts empty slots in its place.
-- @param dropped [Panel the fl_inventory_item panel that is being dragged]
function PANEL:start_dragging(dropped)
  local w, h = dropped:get_item_size()
  local x, y = dropped:get_item_pos()
  local slot_size = self:get_slot_size()
  local slot_padding = self:get_slot_padding()
  local drag_inventory_id = dropped:get_inventory_id()
  local panel = self

  if drag_inventory_id != self:get_inventory_id() then
    panel = Inventories.find(drag_inventory_id).panel
  end

  dropped:SetVisible(false)

  for i = y, y + h - 1 do
    for k = x, x + w - 1 do
      if i == y and k == x then
        local slot = vgui.Create('fl_inventory_item', panel.scroll)
        slot:SetSize(slot_size, slot_size)
        slot:SetPos((k - 1) * (slot_size + slot_padding), (i - 1) * (slot_size + slot_padding))
        slot.slot_x = k
        slot.slot_y = i
        slot.inventory_id = panel:get_inventory_id()
        slot.multislot = panel:is_multislot()

        local icon = panel:get_icon()

        if icon then
          slot.icon = icon
        end

        if panel:is_disabled() then
          slot.disabled = true
        end
      elseif panel:is_multislot() then
        local slot = panel.slot_panels[i][k]
        slot:reset()
        slot:SetVisible(true)
      end
    end
  end
end

--- Finds the item that an item dropped onto the inventory is combined with instead of being
-- moved: the one item, other than the dragged ones, that the area it would take covers, the
-- first of its stack, if either of them can be used on the other (see `Item.find_combination`,
-- which is asked with the instance that the drop uses, see `fl_inventory_item:get_dragged_item`).
-- The slots ask it through `PANEL:get_hovered_combine_target` while an item is dragged over
-- them, to show the drop that would combine.
-- @param dropped [Panel the dropped fl_inventory_item panel]
-- @param drop_slot [Panel the fl_inventory_item slot it is dropped onto]
-- @return [Item, nil if there is none]
function PANEL:find_combine_target(dropped, drop_slot)
  local item_obj = dropped:get_dragged_item()
  local inventory = self:get_inventory()

  if !item_obj or !inventory then return end

  local x, y = drop_slot:get_item_pos()
  local w, h = 1, 1

  if self:is_multislot() then
    w, h = dropped:get_item_size()
  end

  local dragged = dropped.instance_ids
  local found_id = nil

  for row = y, math.min(y + h - 1, inventory.height) do
    for column = x, math.min(x + w - 1, inventory.width) do
      local stack = inventory:get_slot(column, row)
      local instance_id = stack and stack[1]

      if instance_id and !table.HasValue(dragged, instance_id) then
        if found_id and found_id != instance_id then return end

        found_id = instance_id
      end
    end
  end

  local target = found_id and Item.find_instance_by_id(found_id)

  if target and Item.find_combination(item_obj, target) then
    return target
  end
end

--- Returns what `PANEL:find_combine_target` returns for an item dragged over a slot, worked out
-- once per frame and drop slot for all the slots of the inventory that paint it.
-- @param dropped [Panel the dragged fl_inventory_item panel]
-- @param drop_slot [Panel the hovered fl_inventory_item slot]
-- @return [Item, nil if there is none]
function PANEL:get_hovered_combine_target(dropped, drop_slot)
  local frame = FrameNumber()

  if self.combine_frame != frame or self.combine_drop_slot != drop_slot then
    self.combine_frame = frame
    self.combine_drop_slot = drop_slot
    self.combine_target = self:find_combine_target(dropped, drop_slot)
  end

  return self.combine_target
end

--- Handles an item panel being dropped onto the inventory by asking the server to move
-- its items to the hovered slot, or to combine the last of them with the one item that it
-- would cover there (see `PANEL:find_combine_target`), which shows both items where they were
-- until the server tells otherwise. Holding CTRL moves half of the stack, SHIFT a single item.
-- @param dropped [Panel the fl_inventory_item panel that has been dropped]
function PANEL:on_drop(dropped)
  local drop_slot = Flux.inventory_drop_slot
  local target = self:find_combine_target(dropped, drop_slot)

  if target or drop_slot.out_of_bounds then
    if target then
      drop_slot.is_hovered = false
      Flux.inventory_drop_slot = nil

      Cable.send('fl_item_combine', dropped.instance_ids[#dropped.instance_ids], target.instance_id)
    end

    self:rebuild()

    local drag_slot = Flux.inventory_drag_slot

    if IsValid(drag_slot) then
      local drag_inventory_id = drag_slot:get_inventory_id()

      if drag_inventory_id != self:get_inventory_id() then
        local panel = Inventories.find(drag_inventory_id).panel

        if IsValid(panel) then
          panel:rebuild()
        end
      end
    end

    if target then
      Flux.inventory_drag_slot = nil
    end

    return
  end

  Flux.inventory_drag_slot = nil
  Flux.inventory_drop_slot = nil

  drop_slot.is_hovered = false

  local split = false

  if dropped.item_count > 1 then
    if input.IsKeyDown(KEY_LCONTROL) then
      split = {}

      local instance_ids = dropped.instance_ids

      for i2 = 1, dropped.item_count * 0.5 do
        split[#split + 1] = instance_ids[i2]
      end
    elseif input.IsKeyDown(KEY_LSHIFT) then
      split = { dropped.instance_ids[1] }
    end
  end

  local instance_ids = !split and dropped.instance_ids or split

  Cable.send(
    'fl_item_move',
    instance_ids,
    self:get_inventory_id(),
    drop_slot.slot_x,
    drop_slot.slot_y,
    dropped:was_rotated()
  )
end

--- Sets the inventory that the panel displays and rebuilds the panel.
-- @param inventory_id [Number id of the inventory]
function PANEL:set_inventory_id(inventory_id)
  self.inventory_id = inventory_id

  self:rebuild()
end

--- Recreates the slot panels based on the current contents of the inventory.
-- Runs the 'InventoryRebuilt' hook afterward.
function PANEL:rebuild()
  local scroll = self.scroll
  local slot_panels = self.slot_panels
  local inventory = self:get_inventory()

  dragndrop.Clear()
  scroll:Clear()

  local slot_size = self:get_slot_size()
  local slot_padding = self:get_slot_padding()
  local slot_step = slot_size + slot_padding
  local width, height = inventory:get_size()
  local inventory_id = self:get_inventory_id()
  local multislot = inventory:is_multislot()
  local disabled = inventory:is_disabled()
  local icon = self:get_icon()

  for i = 1, height do
    slot_panels[i] = {}
  end

  for i = 1, height do
    local row = slot_panels[i]

    for k = 1, width do
      local slot = vgui.Create('fl_inventory_item', scroll)
      slot:SetSize(slot_size, slot_size)
      slot:SetPos((k - 1) * slot_step, (i - 1) * slot_step)
      slot.slot_x = k
      slot.slot_y = i
      slot.inventory_id = inventory_id
      slot.multislot = multislot

      if icon then
        slot.icon = icon
      end

      if disabled then
        slot.disabled = true
      end

      if row[k] == false then
        slot:SetVisible(false)
      else
        local instance_ids = inventory:get_slot(k, i)

        if instance_ids and #instance_ids > 0 then
          if #instance_ids == 1 then
            slot:set_item(instance_ids[1])
          else
            slot:set_item_multi(instance_ids)
          end
        end

        if multislot and slot:IsVisible() then
          local w, h = slot:get_item_size()

          if w > 1 or h > 1 then
            for m = 1, h do
              local covered_row = slot_panels[i + m - 1]

              for n = 1, w do
                covered_row[k + n - 1] = false
              end
            end

            slot:SetSize(slot_step * w - slot_padding, slot_step * h - slot_padding)
            slot:rebuild()
          end
        end
      end

      row[k] = slot
      scroll:AddItem(slot)
    end
  end

  --- Called on the client when an `fl_inventory` panel has recreated its slots, which
  -- happens when it is set up and every time its inventory is synchronized. Handlers
  -- can use it to resize the panel or to attach their own panels to it.
  -- @param panel [Panel The `fl_inventory` panel that has been rebuilt]
  hook.Run('InventoryRebuilt', self)
end

--- Sets the size of a single slot.
-- @param size [Number size in pixels]
function PANEL:set_slot_size(size)
  self.slot_size = size
end

--- Sets the gap between the slots.
-- @param padding [Number gap in pixels]
function PANEL:set_slot_padding(padding)
  self.slot_padding = padding
end

--- Sets the icon that is drawn in the slots of the inventory.
-- @param icon [String FontAwesome icon id ('fa-...') or path to a material; nil for no icon]
function PANEL:set_icon(icon)
  self.icon = icon
end

--- Returns the inventory that the panel displays.
-- @return [Inventory]
function PANEL:get_inventory()
  return Inventories.find(self:get_inventory_id())
end

--- Returns the id of the inventory that the panel displays.
-- @return [Number]
function PANEL:get_inventory_id()
  return self.inventory_id
end

--- Returns the width of the inventory in a number of slots.
-- @return [Number]
function PANEL:get_inventory_width()
  return self:get_inventory():get_width()
end

--- Returns the height of the inventory in a number of slots.
-- @return [Number]
function PANEL:get_inventory_height()
  return self:get_inventory():get_height()
end

--- Returns the size of the inventory in a number of slots.
-- @return [Number width, Number height]
function PANEL:get_inventory_size()
  return self:get_inventory():get_size()
end

--- Returns the type of the inventory.
-- @return [String]
function PANEL:get_inventory_type()
  return self:get_inventory():get_type()
end

--- Returns the slots grid of the inventory.
-- @return [Map slots, indexed by y and then by x; every slot is an array of instance ids]
function PANEL:get_slots()
  return self:get_inventory():get_slots()
end

--- Returns the instance ids of the items located in the specified slot of the inventory.
-- @param x [Number]
-- @param y [Number]
-- @return [List<Number> instance ids, or nil if the slot is out of the inventory bounds]
function PANEL:get_slot(x, y)
  return self:get_inventory():get_slot(x, y)
end

--- Returns the entity that the inventory belongs to.
-- @return [Entity]
function PANEL:get_owner()
  return self:get_inventory():get_owner()
end

--- Returns the size of a single slot.
-- @return [Number size in pixels]
function PANEL:get_slot_size()
  return self.slot_size
end

--- Returns the gap between the slots.
-- @return [Number gap in pixels]
function PANEL:get_slot_padding()
  return self.slot_padding
end

--- Checks if the inventory is multislot.
-- @return [Boolean]
function PANEL:is_multislot()
  return self:get_inventory():is_multislot()
end

--- Checks if the inventory is disabled.
-- @return [Boolean]
function PANEL:is_disabled()
  return self:get_inventory():is_disabled()
end

--- Returns the icon that is drawn in the slots of the inventory.
-- @return [String FontAwesome icon id or path to a material, or nil if there is no icon]
function PANEL:get_icon()
  return self.icon
end

vgui.Register('fl_inventory', PANEL, 'fl_base_panel')
