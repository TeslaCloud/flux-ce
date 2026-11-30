--- Client side of the Stamina plugin outside of its hook handlers: the stamina of the local
-- player as the HUD reads it, and the stamina top bar, a vital that is drawn while the theme
-- shows the vitals as top bars and stands in for the bar in the middle of the screen then.

const math_max = math.max

local max_stamina = Config.get('stamina_max', 100)

--- Percentage of the 'stamina_max' config below which the HUD shows the stamina.
Stamina.hud_display = 98

--- Reads the 'stamina_max' config that `Stamina:get_local_stamina` divides by again.
function Stamina:refresh_max_stamina()
  max_stamina = Config.get('stamina_max', 100)
end

--- Returns the stamina of the local player and its fraction of the 'stamina_max' config.
-- @return [Number stamina, Number fraction of the max stamina, from 0 to 1]
function Stamina:get_local_stamina()
  local stamina = PLAYER:get_nv('stamina', max_stamina)

  return stamina, stamina / math_max(max_stamina, 1)
end

Flux.Bars:register('stamina', {
  phrase = 'ui.hud.bar_text.stamina',
  color = Color(70, 190, 90),
  display = Stamina.hud_display,
  priority = 30,
  vital = true,
  callback = function()
    local _stamina, fraction = Stamina:get_local_stamina()

    return fraction * 100
  end
})
