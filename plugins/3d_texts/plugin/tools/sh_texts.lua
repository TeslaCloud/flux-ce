--- The Text Tool. Left click places a 3D text on the surface the owner is looking at, with
-- the chosen text, style (one of ten), colors, scale and fade offset; right click removes
-- the text the owner is looking at. The tool requires the `manage_texts` permission, which
-- placing and removing check as well.

TOOL.Category               = 'Flux'
TOOL.Name                   = 'Text Tool'
TOOL.Command                = nil
TOOL.ConfigName             = ''
TOOL.permission             = 'manage_texts'

TOOL.ClientConVar['text']   = 'Sample Text'
TOOL.ClientConVar['style']  = '1'
TOOL.ClientConVar['scale']  = '1'
TOOL.ClientConVar['fade']   = '0'
TOOL.ClientConVar['r']      = 255
TOOL.ClientConVar['g']      = 255
TOOL.ClientConVar['b']      = 255
TOOL.ClientConVar['a']      = 255
TOOL.ClientConVar['r2']     = 255
TOOL.ClientConVar['g2']     = 0
TOOL.ClientConVar['b2']     = 0
TOOL.ClientConVar['a2']     = 100

--- Places a 3D text built from the tool's settings on the surface that was hit.
-- @param trace [Map trace result of the tool owner's aim]
-- @return [Boolean true if the text was placed (always true clientside), false if the
--   text is empty or was refused, nil if the owner lacks the 'manage_texts' permission]
-- @see [SurfaceText:add_text]
function TOOL:LeftClick(trace)
  if CLIENT then return true end

  local owner = self:GetOwner()

  if !IsValid(owner) or !owner:can('manage_texts') then return end
  if !Flux.check_data_loaded(owner) then return false end

  local text = self:GetClientInfo('text')
  local style = self:GetClientNumber('style')
  local scale = self:GetClientNumber('scale')
  local color = Color(
    self:GetClientNumber('r', 0),
    self:GetClientNumber('g', 0),
    self:GetClientNumber('b', 0),
    self:GetClientNumber('a', 0)
  )
  local extra_color = Color(
    self:GetClientNumber('r2', 0),
    self:GetClientNumber('g2', 0),
    self:GetClientNumber('b2', 0),
    self:GetClientNumber('a2', 0)
  )
  local fade_offset = self:GetClientNumber('fade')

  if !text or text == '' then return false end

  local data = {
    text        = text,
    style       = style,
    color       = color,
    extra_color = extra_color,
    angle       = SurfaceText:surface_angle(trace.HitNormal),
    pos         = trace.HitPos,
    normal      = trace.HitNormal,
    scale       = scale,
    fade_offset = fade_offset
  }

  if !SurfaceText:add_text(data) then return false end

  owner:notify('notification.3d_text.text_added')

  return true
end

--- Requests removal of the 3D text the tool owner is looking at.
-- @param _trace [Map trace result of the tool owner's aim]
-- @return [Boolean always true]
function TOOL:RightClick(_trace)
  if CLIENT then return true end

  SurfaceText:remove_text(self:GetOwner())

  return true
end

local text_styles = {
  ['tool.texts.opt1']   = 1,
  ['tool.texts.opt2']   = 2,
  ['tool.texts.opt3']   = 3,
  ['tool.texts.opt4']   = 4,
  ['tool.texts.opt5']   = 5,
  ['tool.texts.opt6']   = 6,
  ['tool.texts.opt7']   = 7,
  ['tool.texts.opt8']   = 8,
  ['tool.texts.opt9']   = 9,
  ['tool.texts.opt91']  = 10
}

--- Builds the tool's settings panel: style, text, colors, scale and fade offset.
-- @param CPanel [Panel the tool's control panel]
function TOOL.BuildCPanel(CPanel)
  local limits = SurfaceText.limits
  local options = {}

  for phrase, style_id in pairs(text_styles) do
    options[t(phrase)] = { ['texts_style'] = style_id }
  end

  CPanel:AddControl('Header', { Description = t'tool.texts.desc' })

  local control_resets = CPanel:AddControl('ComboBox', {
    MenuButton = 1,
    Folder = 'textstyle',
    Options = options,
    CVars = { 'texts_style' }
  })
  control_resets.Button:SetVisible(false)
  control_resets.DropDown:SetValue(t'tool.texts.choose_style')

  CPanel:AddControl('TextBox', {
    Label = t'tool.texts.text',
    Command = 'texts_text',
    MaxLenth = tostring(limits.text_length)
  })
  CPanel:AddControl('Color', {
    Label = t'tool.texts.color',
    Red = 'texts_r',
    Green = 'texts_g',
    Blue = 'texts_b',
    Alpha = 'texts_a'
  })
  CPanel:AddControl('Color', {
    Label = t'tool.texts.extra_color',
    Red = 'texts_r2',
    Green = 'texts_g2',
    Blue = 'texts_b2',
    Alpha = 'texts_a2'
  })
  CPanel:AddControl('Slider', {
    Label = t'tool.texts.scale',
    Command = 'texts_scale',
    Type = 'Float',
    Min = limits.min_scale,
    Max = limits.max_scale
  })
  CPanel:AddControl('Slider', {
    Label = t'tool.texts.fade',
    Command = 'texts_fade',
    Type = 'Integer',
    Min = limits.min_fade,
    Max = limits.max_fade
  })
end
