--- A button that shows an image instead of a title (`fl_image_button`).
-- Set the image with `SetImage`. The image is darkened until the button is hovered, and an
-- accent colored outline is drawn around it while the button is active. Derives from
-- `fl_button`; the species chooser of the character creation uses it.

local math_clamp = math.Clamp
const outline_options = { fill = false }

local PANEL = {}
PANEL.cur_amt = 160

--- Creates the DImage that displays the image of the button.
function PANEL:Init()
  self.Image = vgui.Create('DImage', self)
  self.Image:SetSize(100, 100)
  self.Image:SetPos(0, 0)
end

--- Sets the image displayed on the button.
-- @param img [String path of the image, as accepted by DImage:SetImage]
function PANEL:SetImage(img)
  self.Image:SetImage(img)
end

--- Draws nothing: the image is a child panel and the overlay is drawn in PaintOver.
-- @param _w [Number panel width]
-- @param _h [Number panel height]
function PANEL:Paint(_w, _h)
end

--- Darkens the image while it is not hovered and draws an accent colored outline while the
-- button is active.
-- @param w [Number panel width]
-- @param h [Number panel height]
function PANEL:PaintOver(w, h)
  local active = self.active

  surface.SetDrawColor(0, 0, 0, (!active and self.cur_amt * 4) or 0)
  surface.DrawRect(0, 0, w, h)

  if active then
    local accent = Theme.get_color('accent')

    outline_options.border = math.scale(3)
    outline_options.border_color = accent
    Shadow.rounded_box(0, 0, w, h, accent, 0, outline_options)
  end
end

--- Updates the hover fade amount.
function PANEL:Think()
  if self:IsHovered() then
    self.cur_amt = math_clamp(self.cur_amt - 1, 0, 40)
  else
    self.cur_amt = math_clamp(self.cur_amt + 1, 0, 40)
  end
end

--- Stretches the image to the size of the button.
-- @param w [Number panel width]
-- @param h [Number panel height]
function PANEL:PerformLayout(w, h)
  self.Image:SetSize(w, h)
end

vgui.Register('fl_image_button', PANEL, 'fl_button')
