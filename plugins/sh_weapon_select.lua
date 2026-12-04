--- Weapon Selector replaces the default weapon selection HUD with a scrolling list of the
-- player's weapons.
-- The invprev, invnext and slot binds move the highlight, and attack selects the highlighted
-- weapon through the `selectweapon` console command. The selector closes after five seconds
-- without input. Plugins can keep it from reacting with the `ShouldOpenWeaponSelect` hook,
-- follow it through `WeaponIndexChanged` and `WeaponSelected`, and ask whether it is open with
-- `WeaponSelect:is_open` on the client, guarded by `if WeaponSelect then`.
-- @module [WeaponSelect]

local abs = math.abs
local clamp = math.Clamp
local math_max = math.max
local math_scale = math.scale

PLUGIN:set_global('WeaponSelect')
PLUGIN:set_name('Weapon Selector')
PLUGIN:set_author('TeslaCloud Studios')
PLUGIN:set_description('Adds a custom weapon selector for use with Flux.')

if SERVER then
  concommand.Add('selectweapon', function(actor, _command, arguments)
    if !IsValid(actor) then return end

    local weapon = actor:GetWeapons()[tonumber(arguments[1]) or 1]

    if IsValid(weapon) then
      actor:SelectWeapon(weapon:GetClass())
    end
  end)

  return
end

PLUGIN.weapon_index = PLUGIN.weapon_index or 1
PLUGIN.opened = PLUGIN.opened or false
PLUGIN.open_time = PLUGIN.open_time or 0
PLUGIN.cur_alpha = PLUGIN.cur_alpha or 255
PLUGIN.display = PLUGIN.display or {}
PLUGIN.index_offset = PLUGIN.index_offset or nil

local function relative_clamp(n, min, max)
  if max < min then
    return min
  end

  return (n - min) % (max - min + 1) + min
end

local function safe_index(tab, idx)
  return tab[relative_clamp(idx, 1, #tab)]
end

local no_targets = {}
local unknown_name = 'UNKNOWN WEAPON'
local backdrop_color = Color(0, 0, 0)
local border_color = Color(0, 0, 0)
local entry_color = Color(255, 255, 255)

--- Checks whether the weapon selector is open: from the bind that has opened it until a weapon
-- has been selected or the selector has faded out.
-- @return [Boolean]
-- @realm [client]
function WeaponSelect:is_open()
  return self.opened == true
end

--- Returns the name a weapon is listed under in the selector.
-- @param weapon [Weapon/Nil]
-- @return [String]
local function weapon_name(weapon)
  return IsValid(weapon) and weapon:GetPrintName():utf8upper() or unknown_name
end

--- Hides the default weapon selection HUD.
-- @param element [String name of the HUD element]
-- @return [Boolean false for 'CHudWeaponSelection', nil otherwise]
function PLUGIN:HUDShouldDraw(element)
  if element == 'CHudWeaponSelection' then
    return false
  end
end

--- Draws the weapon selector while it is open and animates its entries scrolling toward
-- the highlighted weapon.
function PLUGIN:HUDPaint()
  if !IsValid(PLAYER) then return end

  if self.opened then
    local index_offset = self.index_offset

    if index_offset and index_offset != 0 then
      local dir = index_offset > 0
      local step = (dir and 1) or -1
      local lerp_step = FrameTime() * 16 * clamp(abs(index_offset), 1, 100)
      local display = self.display
      local targets = no_targets
      local snap_distance = math_max(math_scale(1), 1)
      local enter_distance = math_scale(50)

      if !display[1].target then
        targets = self:make_display(self.weapon_index - (index_offset - step), true)
      end

      for k = 1, #display do
        local v = display[k]

        if !v.target then
          local next = safe_index(targets, k - step)

          if dir and k == 1 then
            v.y = targets[5].y + enter_distance
            v.scale *= 0.5
          elseif !dir and k == 5 then
            v.y = targets[1].y - enter_distance
            v.scale *= 0.5
          end

          v.target = next.y
          v.scale_target = next.scale
          v.weapon = next.weapon
          v.name = next.name

          if k == 3 + step then
            v.highlight = true
          end
        end

        if abs(v.y - v.target) < snap_distance then
          self.index_offset = index_offset - step
          self:make_display(self.weapon_index - self.index_offset)

          break
        end

        v.y = Lerp(lerp_step, v.y, v.target)
        v.scale = Lerp(lerp_step, v.scale, v.scale_target)

        local neighbor = display[k + step]

        if neighbor and neighbor.highlight then
          v.highlight = false
        end
      end
    end

    local cur_alpha = self.cur_alpha
    local fraction = cur_alpha / 255
    local x, y = ScrW() - math_scale(306), ScrH() * 0.5 - math_scale(84)
    local w, h = math_scale(200), math_scale(186)
    local padding = math_scale(12)
    local font = Font.size(Theme.get_font('text_normal_large'), math_scale(36))
    local display = self.display
    local text_color = Theme.get_color('text')
    local backdrop = Theme.get_color('hud_backdrop')

    render.SetScissorRect(x - padding, y - padding, x + w + padding, y + h + padding, true)

    Theme.hook(
      'PaintCard',
      x - padding,
      y - padding,
      w + padding * 2,
      h + padding * 2,
      Theme.get_option('corner_radius'),
      backdrop_color:copy_from(backdrop, backdrop.a * fraction),
      border_color:copy_from(Theme.get_color('border_light'), 28 * fraction)
    )

    for k = 1, #display do
      local v = display[k]
      local color

      if v.highlight then
        color = entry_color:copy_from(Theme.get_color('accent_light'), cur_alpha)
      else
        color = entry_color:copy_from(text_color, cur_alpha * v.scale / 1.3)
      end

      surface.draw_text_scaled(
        IsValid(v.weapon) and v.name or unknown_name,
        font,
        v.x,
        v.y,
        v.scale,
        color
      )
    end

    render.SetScissorRect(0, 0, 0, 0, false)
  end
end

--- Fades the weapon selector in while it is in use, and fades it out over about two seconds and
-- closes it after five seconds without input, at the same pace at any frame rate.
function PLUGIN:Think()
  if self.opened then
    if CurTime() - self.open_time > 5 then
      self.cur_alpha = clamp(self.cur_alpha - FrameTime() * 120, 0, 255)

      if self.cur_alpha == 0 then
        self.opened = false
      end
    else
      self.cur_alpha = Lerp(FrameTime() * 16, self.cur_alpha, 255)
    end
  end
end

do
  local prev_index = 0

  --- Handles the weapon selection binds: invprev, invnext and slot binds move the highlight,
  -- attack selects the highlighted weapon while the selector is open.
  -- Ignored in vehicles, while attack is held and when ShouldOpenWeaponSelect returns false.
  -- @param client [Player]
  -- @param bind [String the bind's command]
  -- @param pressed [Boolean whether the bind was pressed rather than released]
  -- @param code [Number KEY_ enumerator of the key that has triggered the bind]
  -- @return [Boolean true if the bind was consumed, nil otherwise]
  function PLUGIN:PlayerBindPress(client, bind, pressed, code)
    if !client:InVehicle() and !client:KeyDown(IN_ATTACK) then
      --- Asks whether the weapon selector should handle a bind.
      -- Called on the client for every bind the local player presses or releases while they
      -- are not in a vehicle and not holding attack.
      -- @param client [Player The local player]
      -- @param bind [String The command of the bind]
      -- @param pressed [Boolean Whether the bind was pressed rather than released]
      -- @param code [Number The KEY_ enumerator of the key that has triggered the bind]
      -- @return [Boolean Return false to make the selector ignore the bind]
      if hook.Run('ShouldOpenWeaponSelect', client, bind, pressed, code) != false then
        local weapon_count = #client:GetWeapons()
        local old_index = self.weapon_index
        bind = bind:lower()

        if weapon_count > 1 then
          if bind:find('invprev') and pressed then
            self.weapon_index = relative_clamp(self.weapon_index - 1, 1, weapon_count)

            --- Called on the client when the highlighted entry of the weapon selector changes
            -- through the invprev, invnext or slot binds.
            -- The plugin's own handler opens the selector and scrolls it to the new entry.
            -- @param old_index [Number Previously highlighted index in the weapon list of the
            --   player]
            -- @param index [Number Newly highlighted index]
            Plugin.call('WeaponIndexChanged', old_index, self.weapon_index)

            return true
          elseif bind:find('invnext') and pressed then
            self.weapon_index = relative_clamp(self.weapon_index + 1, 1, weapon_count)

            Plugin.call('WeaponIndexChanged', old_index, self.weapon_index)

            return true
          elseif bind:find('slot') and pressed then
            local index = tonumber(bind:sub(5)) or 1
            local classic_scroll = false

            if index == prev_index or (index == 2 and prev_index == 1) or (index == 1 and prev_index == 2) then
              if index == 1 then
                self.weapon_index -= 1
              else
                self.weapon_index += 1
              end

              self.weapon_index = relative_clamp(self.weapon_index, 1, weapon_count)

              classic_scroll = true
            end

            prev_index = index

            if !classic_scroll then
              index = relative_clamp(index, 1, weapon_count)

              self.weapon_index = index
            else
              index = self.weapon_index
            end

            Plugin.call('WeaponIndexChanged', old_index, index)

            return true
          elseif bind:find('attack') and self.opened and pressed then
            RunConsoleCommand('selectweapon', self.weapon_index)

            --- Called on the client when the player confirms the highlighted weapon with
            -- attack, right after the `selectweapon` command has been sent to the server.
            -- @param index [Number Index of the selected weapon in the weapon list of the
            --   player]
            Plugin.call('WeaponSelected', self.weapon_index)

            return true
          end
        end
      end
    end
  end
end

--- Opens the weapon selector and starts scrolling it from the old index to the new one.
-- @param old_index [Number previously highlighted index in the player's weapon list]
-- @param index [Number newly highlighted index]
function PLUGIN:WeaponIndexChanged(old_index, index)
  self.opened = true
  self.open_time = CurTime()

  if #self.display == 0 then
    self:make_display(index)
  else
    self.index_offset = index - old_index

    local weapon_count = #PLAYER:GetWeapons()

    if abs(self.index_offset) == (weapon_count - 1) then
      self.index_offset = -(self.index_offset / (weapon_count - 1))
    end
  end
end

--- Closes the weapon selector and clears its entries once a weapon has been selected.
-- @param _index [Number index of the selected weapon in the player's weapon list]
function PLUGIN:WeaponSelected(_index)
  self.opened = false
  self.cur_alpha = 0
  self.display = {}
end

--- Lays the entries of the weapon selector out again for the new resolution, settled on the
-- highlighted weapon.
-- @param _new_width [Number new screen width]
-- @param _new_height [Number new screen height]
function PLUGIN:ResolutionChanged(_new_width, _new_height)
  if !IsValid(PLAYER) or #self.display == 0 then return end

  self.index_offset = nil
  self:make_display(self.weapon_index)
end

--- Builds the five selector entries (two above and two below) around a weapon index.
-- Each entry is a table with the fields weapon, name, scale, x, y and highlight.
-- @param index [Number index in the local player's weapon list; wraps around]
-- @param tab=false [Boolean return the entries instead of storing them in self.display]
-- @return [List<Map> the entries if tab is set, nil otherwise]
function PLUGIN:make_display(index, tab)
  local client_weapons = PLAYER:GetWeapons()
  local spacing = math_scale(32)
  local font_size = math_scale(36)
  local offsety = spacing
  local result = {}
  local x = ScrW() - math_scale(300)
  local base_y = ScrH() * 0.5 - math_scale(90)

  for i = -2, 2 do
    local scale = 1.1 - abs(i * 0.25)
    local weapon = safe_index(client_weapons, index + i)

    result[#result + 1] = {
      weapon = weapon,
      name = weapon_name(weapon),
      scale = scale,
      x = x,
      y = base_y + offsety - font_size * scale * 0.3,
      highlight = (i == 0)
    }

    offsety += spacing
  end

  if tab then
    return result
  else
    self.display = result
  end
end
