--- The Mapscene tool: left click adds a mapscene camera point at the user's eyes, and the
-- tool's settings panel lists the points and lets them be deleted.
-- The tool, adding a point and the list of points are all tied to the 'manage_map_scenes' permission.

TOOL.Category = 'Flux'
TOOL.Name = 'Mapscene tool'
TOOL.Command = nil
TOOL.ConfigName = ''
TOOL.permission = 'manage_map_scenes'

--- Adds a mapscene point at the owner's eye position, facing where they are looking.
-- @param _trace [Map trace result of the tool owner's aim]
-- @return [Boolean true if the point was added (always true clientside), false if the point
--   was refused, nil if the owner is not valid or lacks the 'manage_map_scenes' permission]
-- @see [MapScenes:add_point]
function TOOL:LeftClick(_trace)
  if CLIENT then return true end

  local owner = self:GetOwner()

  if !IsValid(owner) or !owner:can('manage_map_scenes') then return end
  if !Flux.check_data_loaded(owner) then return false end

  if !MapScenes:add_point(owner:EyePos(), owner:EyeAngles()) then return false end

  owner:notify('notification.mapscene.point_added')

  return true
end

--- Builds the tool's settings panel: a list of the mapscene points that can be deleted
-- through a right click. Adds nothing without the 'manage_map_scenes' permission.
-- @param CPanel [Panel the tool's control panel]
function TOOL.BuildCPanel(CPanel)
  if !can('manage_map_scenes') then return end

  local point_list = vgui.Create('DListView')
  point_list:SetSize(30, DermaScale.scale(90))
  point_list:AddColumn(t'ui.mapscene.title')
  point_list.Think = function(_panel)
    if #MapScenes.points != #point_list:GetLines() then
      point_list:Clear()

      for index, point in ipairs(MapScenes.points) do
        local line = point_list:AddLine(t('ui.mapscene.point', { index = index }))
        line.id = point.id
      end
    end
  end

  point_list.OnRowRightClick = function(_panel, line)
    if !can('manage_map_scenes') then return end

    local menu = DermaMenu()
    menu:AddOption(t'ui.mapscene.delete', function()
      Cable.send('fl_mapscene_remove', line.id)
    end):SetIcon('icon16/cancel.png')
    menu:Open()

    RegisterDermaMenuForClose(menu)
  end

  CPanel:AddItem(point_list)
end
