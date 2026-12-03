--- Areas API lets staff mark out areas of the map and lets plugins react when players enter
-- or leave them.
-- An area is a set of polygons with a height and a type; the `Areas` library creates areas
-- and registers area types. Every second the server checks which areas each player is in,
-- and runs the callback of an area's type on the server and on the player's client when
-- the player enters or leaves it. Staff draw areas with the Area Tool, whose modes each
-- create one type of area; plugins add modes from the `AddAreaToolModes` hook. The plugin
-- comes with the `area` type, which runs the `PlayerEnteredArea` and `PlayerLeftArea`
-- hooks, and with the `textarea` type and its tool mode, which shows the area's text on
-- the HUD of a player who enters it.
-- @module [Area]

PLUGIN:set_global('Area')

require_relative 'cl_hooks'
require_relative 'sv_hooks'

--- Registers the 'manage_areas' level design permission.
function Area:RegisterPermissions()
  Bolt:register_permission('manage_areas', nil, nil, 'permission.categories.level_design')
end

Area.tool_modes = {
  --- Adds a mode to the area tool and merges the mode's convars into the tool's convars.
  -- Meant to be called from the AddAreaToolModes hook as mode_list:Add(mode).
  -- ```
  -- function PLUGIN:AddAreaToolModes(mode_list)
  --   local mode = {}
  --   mode.title = 'tool.area.text_area'
  --   mode.area_type = 'textarea'
  --   mode.ClientConVar = { height = '512' }
  --
  --   function mode:OnLeftClick(tool, trace)
  --     tool.area = tool.area or Areas.create('my_area', 512, { type = self.area_type })
  --     tool.area:add_vertex(trace.HitPos)
  --
  --     return true
  --   end
  --
  --   mode_list:Add(mode)
  -- end
  -- ```
  -- @param list [Map the Area.tool_modes table the mode is appended to]
  -- @param data [Map mode definition: title (a phrase or plain text), area_type, ClientConVar
  --   and the optional functions OnLeftClick(mode, tool, trace), OnRightClick(mode, tool,
  --   trace), OnReload(mode, tool, trace) and BuildCPanel(mode, panel). The default OnReload
  --   removes the area of that type under the trace]
  Add = function(list, data)
    local vars = data.ClientConVar or data.ConVars or data.ClientConVars or data.ConVar
    local area_type = data.area_type or 'area'

    table.insert(list, {
      title = data.title or 'tool.area.unknown_mode',
      area_type = area_type,
      OnLeftClick = data.OnLeftClick,
      OnRightClick = data.OnRightClick,
      OnReload = data.OnReload or function(_mode, tool, trace)
        if SERVER and !Flux.check_data_loaded(tool:GetOwner()) then return false end

        local area = Areas.find_at(trace.HitPos, area_type)[1]

        if area then
          Areas.remove(area.id)

          return true
        end
      end,
      BuildCPanel = data.BuildCPanel,
      ClientConVar = vars
    })

    local tool = Flux.Tool:get('area')

    if IsValid(tool) and istable(vars) then
      table.Merge(tool.ClientConVar, vars)

      tool:CreateConVars()
    end
  end
}

--- Registers the area that the area tool is building and forgets it. An area that is refused,
-- such as one without a polygon of three vertices, is dropped, and the tool's owner is told why.
-- @param tool [Tool the area tool]
-- @return [Map the registered area, or nil if it was refused]
-- @see [Areas.register]
function Area:register_tool_area(tool)
  local area, reason = tool.area:register()

  tool.area = nil

  if !area and SERVER then
    tool:GetOwner():notify(reason or 'error.area.too_few_points', { max = Areas.max_id_length })
  end

  return area
end

--- Calls the AddAreaToolModes hook so that plugins can add their modes to the area tool.
function Area:ProjectLoaded()
  --- Called on both realms once the project has loaded. Add modes to the Area Tool here with
  -- `mode_list:Add(mode)`, where a mode is a table with a title, the area type it creates,
  -- its convars and its click handlers.
  -- @param mode_list [Map The `Area.tool_modes` table]
  Plugin.call('AddAreaToolModes', self.tool_modes)
end

--- Adds the built-in 'Text Area' mode to the area tool.
-- @param mode_list [Map the Area.tool_modes table; modes are added with mode_list:Add]
function Area:AddAreaToolModes(mode_list)
  local mode = {}
  mode.title = 'tool.area.text_area'
  mode.area_type = 'textarea'
  mode.ClientConVar = {
    height = '512',
    text = 'Sample Text'
  }

  --- Starts a new text area if needed and adds the aimed position as a vertex.
  -- @param tool [Tool the area tool]
  -- @param trace [Map trace result of the tool owner's aim]
  -- @return [Boolean true if a vertex was added, false if the area text is invalid]
  function mode:OnLeftClick(tool, trace)
    local text = tostring(tool:GetClientInfo('text'))
    local height = tonumber(tool:GetClientNumber('height'))
    local id = text:to_id()

    if !id or id == '' then return false end

    if !tool.area then
      tool.area = Areas.create(id, height, { type = self.area_type })
      tool.area.text = text
    end

    tool.area:add_vertex(trace.HitPos)

    return true
  end

  --- Registers the text area being built.
  -- @param tool [Tool the area tool]
  -- @param _trace [Map trace result of the tool owner's aim]
  -- @return [Boolean true if an area was registered, nil otherwise]
  function mode:OnRightClick(tool, _trace)
    if tool.area then
      Area:register_tool_area(tool)

      return true
    end
  end

  --- Adds the mode's text and height controls to the tool's settings panel.
  -- @param panel [Panel the tool's control panel]
  function mode:BuildCPanel(panel)
    panel:AddControl('Header', { Description = t'tool.area.desc' })
    panel:AddControl('TextBox', { Label = t'tool.area.text', Command = 'area_text' })
    panel:AddControl('Slider', {
      Label = t'tool.area.height',
      Command = 'area_height',
      Type = 'Float',
      Min = -2048,
      Max = 2048
    })
  end

  mode_list:Add(mode)
end

Areas.register_type(
  'textarea',
  'Text Area',
  'Displays text whenever a player enters the area.',
  Color(255, 0, 255),
  function(actor, area, has_entered, _pos, cur_time)
    actor.text_areas = actor.text_areas or {}

    if has_entered then
      local area_data = actor.text_areas[area.id]

      if istable(area_data) and area_data.reset_time > cur_time then
        return
      end

      actor.text_areas[area.id] = { text = area.text, end_time = cur_time + 10, reset_time = cur_time + 20 }
    end
  end
)
