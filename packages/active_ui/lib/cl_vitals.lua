--- The vitals of the local player on the HUD: health and armor, each added as an icon of the
-- info display and registered as a top bar, both fed from the same percentage. Only one of the
-- two is drawn, the one that the `vitals_display` option of the theme picks (see
-- `Flux.Bars:shows_vitals`). Health is shown while it is below 95 percent of the max health,
-- armor while it is above 2 points; both bars and icons hide at these values.

const health_display = 95
const armor_display = 101
const armor_min_display = 2

local function health_percentage()
  return PLAYER:Health() / math.max(PLAYER:GetMaxHealth(), 1) * 100
end

local function armor_percentage()
  return PLAYER:Armor()
end

InfoDisplay:add('health', {
  icon = 'fa-plus',
  max_percentage = health_display,
  size = 80,
  priority = 10,
  offset_x = 4,
  vital = true,
  callback = function(data)
    data.percentage = health_percentage()
  end
})

InfoDisplay:add('armor', {
  icon = 'fa-shield-alt',
  min_percentage = armor_min_display,
  max_percentage = armor_display,
  size = 80,
  priority = 20,
  vital = true,
  callback = function(data)
    data.percentage = armor_percentage()
  end
})

Flux.Bars:register('health', {
  phrase = 'ui.hud.bar_text.health',
  color = Color(200, 70, 70),
  display = health_display,
  priority = 10,
  vital = true,
  callback = health_percentage
})

Flux.Bars:register('armor', {
  phrase = 'ui.hud.bar_text.armor',
  color = Color(70, 130, 220),
  display = armor_display,
  min_display = armor_min_display,
  priority = 20,
  vital = true,
  callback = armor_percentage
})
