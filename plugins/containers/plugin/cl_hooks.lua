--- Client side of the Containers plugin: draws the name and the description of containers and
-- adds the 'open' option to their interaction menu. A container that was given a name of its
-- own shows that name instead of the name of its model.

local target_fade = 255 / 300
local target_desc_color = Color(255, 255, 255)
local target_outline_color = Color(0, 0, 0)

--- Draws the name and the description of the container that the local player is looking at,
-- and records their area with `Flux.TargetID:set_area`.
-- @param entity [Entity]
-- @param x [Number screen position]
-- @param y [Number screen position]
-- @param dist [Number distance between the local player and the entity]
function Containers:DrawEntityTargetID(entity, x, y, dist)
  if dist < 300 then
    local container_data = self:find(entity:GetModel())

    if container_data then
      local title, is_custom = self:get_container_name(entity)
      local alpha = 255 - dist * target_fade
      local top, half_width = y, 0

      target_desc_color.a = alpha
      target_outline_color.a = alpha

      if title and !is_custom then
        title = t(title)
      end

      if title then
        local font = Theme.get_font('tooltip_large')
        local text_w, text_h = util.text_size(title, font)

        draw.SimpleTextOutlined(
          title,
          font,
          x - text_w * 0.5,
          y,
          Theme.get_color('accent_light'):alpha(alpha),
          nil,
          nil,
          1,
          target_outline_color
        )

        half_width = text_w * 0.5
        y = y + text_h + 4
      end

      local desc = t(container_data.desc)

      if desc then
        local font = Theme.get_font('tooltip_normal')
        local text_w, text_h = util.text_size(desc, font)

        draw.SimpleTextOutlined(
          desc,
          font,
          x - text_w * 0.5,
          y,
          target_desc_color,
          nil,
          nil,
          1,
          target_outline_color
        )

        half_width = math.max(half_width, text_w * 0.5)
        y += text_h
      end

      Flux.TargetID:set_area(entity, -half_width, 0, half_width, y - top)
    end
  end
end

--- Prevents opening the menu of items that are stored inside of containers.
-- @param item_obj [Item]
-- @return [Boolean false to prevent the menu from opening, nil otherwise]
function Containers:CanItemMenuOpen(item_obj)
  if item_obj.inventory_type == 'container' then
    return false
  end
end

--- Returns the name of the container: its custom name, or the translated name of its model.
-- @param entity [Entity]
-- @return [String name, or nil if the entity is not a container]
function Containers:GetEntityName(entity)
  local container_data = self:find(entity:GetModel())

  if container_data then
    local name, is_custom = self:get_container_name(entity)

    return is_custom and name or t(name)
  end
end

--- Adds the 'open' option to the interactions of the container props. The option has a lock
-- for an icon if the container asks for a password.
-- @param options [List<Map> options of the interaction menu, changed in place]
-- @param entity [Entity]
function Containers:AdjustEntityInteractions(options, entity)
  local container_data = self:find(entity:GetModel())

  if container_data and entity:GetClass() == 'prop_physics' then
    options[#options + 1] = {
      id = 'open_container',
      text = t'ui.container.open',
      icon = self:has_container_password(entity) ? 'icon16/lock.png' : 'icon16/box.png',
      callback = function()
        Cable.send('fl_container_open', entity)
      end
    }
  end
end
