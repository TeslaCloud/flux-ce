--- Themes control how the Flux interface looks. A theme is a `ThemeBase` object that holds
-- named colors, fonts, sounds, materials and options (sizes, positions and other values),
-- callbacks that create panels, and overrides for the 'Flux' Derma skin. Themes are defined in
-- the `themes` folder of the project or of a plugin, where every file gets a `THEME` table to
-- fill in, and can name a `parent` theme to inherit from; 'factory' is the base theme that
-- ships with Flux. One theme is active at a time: the `default_theme` of the project, or
-- 'factory', is loaded once the local player has been initialized, and it is loaded again when
-- the code is refreshed.
--
-- This library is the way to reach the active theme. `Theme.get_color`, `Theme.get_font`,
-- `Theme.get_option` and their siblings read its values, `Theme.create_panel` creates a panel
-- that the theme provides, and plugins add their own values and panels to the theme from an
-- `ThemeLoaded` handler.
--
-- Drawing is delegated to the theme through theme hooks. `Theme.hook` calls the method of that
-- name on the active theme and returns what it returns, and does nothing if the theme has no
-- such method. A panel calls, for example, `Theme.hook('PaintButton', self, w, h)` from its
-- `Paint` function, and a theme changes the look of buttons by defining
-- `THEME:PaintButton(panel, w, h)`. Theme hooks are plain methods of the theme rather than
-- hooks of the `hook` library: plugins cannot add handlers for them, only the active theme
-- answers, with the methods it defines or inherits from its parents.
-- @module [Theme]

if Theme then return end

mod 'Theme'

local stored = {}
local current_theme = nil
Theme.stored = stored

local function hook_result(id, success, ...)
  if !success then
    ErrorNoHalt('Theme hook "'..id..'" has failed to run!\n')
    error_with_traceback((...))

    return
  end

  return ...
end

local alpha_cache = setmetatable({}, { __mode = 'k' })
local math_floor = math.floor
local math_clamp = math.Clamp

--- Returns a copy of a color with another alpha, for drawing code that runs every frame. The
-- copies are cached by color and alpha, so asking again for the same pair creates nothing;
-- the returned color is shared and must not be changed.
-- ```
-- Shadow.rounded_box(0, 0, w, h, Theme.with_alpha(Theme.get_color('surface'), 240 * fraction), radius)
-- ```
-- @param color [Color]
-- @param alpha [Number from 0 to 255, rounded down]
-- @return [Color]
function Theme.with_alpha(color, alpha)
  alpha = math_clamp(math_floor(alpha), 0, 255)

  local by_alpha = alpha_cache[color]

  if !by_alpha then
    by_alpha = {}
    alpha_cache[color] = by_alpha
  end

  local result = by_alpha[alpha]

  if !result then
    result = ColorAlpha(color, alpha)
    by_alpha[alpha] = result
  end

  return result
end

--- Returns all of the registered themes.
-- @return [Map themes by ID]
function Theme.all()
  return stored
end

--- Registers a theme. If the theme has a registered parent, it is replaced with a copy
-- of the parent that has the theme merged on top of it. A theme whose parent is not
-- registered yet is registered without inheriting anything, with an error in the console.
-- @param obj [ThemeBase]
function Theme.register_theme(obj)
  if obj.parent then
    local parent_theme = stored[obj.parent:to_id()]

    if parent_theme then
      local new_obj = table.Copy(parent_theme)

      table.safe_merge(new_obj, obj)

      obj = new_obj
      obj.base = parent_theme
    else
      ErrorNoHalt("The '"..tostring(obj.id).."' theme derives from the '"..tostring(obj.parent)..
        "' theme, which is not registered! It inherits nothing.\n")
    end
  end

  stored[obj.id] = obj
end

--- Creates a panel through the active theme, using the callback the theme has registered
-- with ThemeBase#add_panel. Can be prevented with the 'ShouldThemeCreatePanel' hook.
-- @param panel_id [String ID the panel was added to the theme with]
-- @param parent [Panel parent of the new panel, can be nil]
-- @param ... [Vararg extra arguments for the theme's callback]
-- @return [Panel the created panel, or nil if the active theme did not create one]
function Theme.create_panel(panel_id, parent, ...)
  --- Called on the client before the active theme creates a panel for `Theme.create_panel`.
  -- @param panel_id [String ID the panel was added to the theme with]
  -- @param current_theme [ThemeBase the active theme]
  -- @return [Boolean Return false to prevent the panel from being created]
  if current_theme and hook.Run('ShouldThemeCreatePanel', panel_id, current_theme) != false then
    return current_theme:create_panel(panel_id, parent, ...)
  end
end

--- Calls a method of the active theme in protected mode. Errors are printed to the console
-- instead of being raised.
-- ```
-- function PANEL:Paint(w, h)
--   Theme.hook('PaintButton', self, w, h)
-- end
-- ```
-- @param id [String name of the theme method]
-- @param ... [Vararg arguments to pass to the method]
-- @return [Any everything the method has returned; nil if there is no active theme,
--   it has no such method or the method has failed]
function Theme.hook(id, ...)
  if isstring(id) and current_theme and current_theme[id] then
    return hook_result(id, pcall(current_theme[id], current_theme, ...))
  end
end

--- Returns the ID of the theme that is currently loaded.
-- @return [String theme ID, or nil if no theme is loaded]
function Theme.get_active_theme()
  return (current_theme and current_theme.id)
end

--- Sets a sound of the active theme.
-- @param key [String]
-- @param value [String path to the sound]
-- @see [ThemeBase#set_sound]
function Theme.set_sound(key, value)
  if current_theme then
    current_theme:set_sound(key, value)
  end
end

--- Returns a sound of the active theme.
-- @param key [String]
-- @param fallback=nil [String returned if the sound is not set or no theme is loaded]
-- @return [String path to the sound]
function Theme.get_sound(key, fallback)
  if current_theme then
    return current_theme:get_sound(key, fallback)
  end

  return fallback
end

--- Sets a color of the active theme.
-- @param key [String]
-- @param value=Color(255, 255, 255) [Color]
-- @see [ThemeBase#set_color]
function Theme.set_color(key, value)
  if current_theme then
    current_theme:set_color(key, value)
  end
end

--- Sets a font of the active theme.
-- @param key [String]
-- @param value [String name of an existing font to base this one on]
-- @param scale=nil [Number font size, the base font is used as is if omitted]
-- @param data=nil [Map extra font data to override in the sized font]
-- @see [ThemeBase#set_font]
function Theme.set_font(key, value, scale, data)
  if current_theme then
    current_theme:set_font(key, value, scale, data)
  end
end

--- Returns a color of the active theme.
-- @param key [String]
-- @param fallback=nil [Color returned if the color is not set or no theme is loaded]
-- @return [Color the color; white if a theme is loaded but has neither it nor a fallback]
function Theme.get_color(key, fallback)
  if current_theme then
    return current_theme:get_color(key, fallback)
  end

  return fallback
end

--- Returns the name of a font of the active theme.
-- @param key [String]
-- @param fallback=nil [String returned if the font is not set or no theme is loaded]
-- @return [String font name]
function Theme.get_font(key, fallback)
  if current_theme then
    return current_theme:get_font(key, fallback)
  end

  return fallback
end

--- Sets an option of the active theme.
-- @param key [String]
-- @param value [Any]
-- @see [ThemeBase#set_option]
function Theme.set_option(key, value)
  if current_theme then
    current_theme:set_option(key, value)
  end
end

--- Sets a material of the active theme.
-- @param key [String]
-- @param value [String/Material material, or a path to load it from]
-- @see [ThemeBase#set_material]
function Theme.set_material(key, value)
  if current_theme then
    current_theme:set_material(key, value)
  end
end

--- Returns a material of the active theme.
-- @param key [String]
-- @param fallback=nil [Material returned if the material is not set or no theme is loaded]
-- @return [Material]
function Theme.get_material(key, fallback)
  if current_theme then
    return current_theme:get_material(key, fallback)
  end

  return fallback
end

--- Returns an option of the active theme.
-- @param key [String]
-- @param fallback=nil [Any returned if the option is not set (or false), or no theme is loaded]
-- @return [Any value of the option]
function Theme.get_option(key, fallback)
  if current_theme then
    return current_theme:get_option(key, fallback)
  end

  return fallback
end

--- Finds a registered theme.
-- @param id [String ID or name of the theme, converted with string.to_id]
-- @return [ThemeBase the theme, or nil if it is not registered]
function Theme.find_theme(id)
  return stored[id:to_id()]
end

--- Removes a theme from the list of registered themes.
-- @param id [String theme ID]
function Theme.remove_theme(id)
  if Theme.find_theme(id) then
    stored[id:to_id()] = nil
  end
end

--- Restores the 'Flux' Derma skin to its defaults (see `SKIN:reset`), recolors it from the
-- colors of the active theme (see `SKIN:apply_theme`), copies the skin overrides of the theme
-- into it and refreshes the skins of all panels.
function Theme.set_derma_skin()
  if current_theme then
    local skin_table = derma.GetNamedSkin('Flux')

    if isfunction(skin_table.reset) then
      skin_table:reset()
    end

    if isfunction(skin_table.apply_theme) then
      skin_table:apply_theme(current_theme)
    end

    for key, value in pairs(current_theme.skin) do
      skin_table[key] = value
    end
  end

  derma.RefreshSkins()
end

--- Makes the specified theme the active one. Calls on_loaded of every theme it derives from,
-- starting with the root, then of the theme itself, each method once, applies its Derma skin,
-- and runs the 'ThemeLoaded' hook.
-- It can be prevented with the 'ShouldThemeLoad' hook.
-- @param theme_id [String ID of a registered theme]
-- @param resized=false [Boolean true when the active theme is loaded again only because the
--   screen resolution has changed; passed on to the 'ThemeLoaded' hook]
-- @return [Boolean true if the theme has been loaded, false if it is not registered or the
--   'ShouldThemeLoad' hook has prevented it]
function Theme.load_theme(theme_id, resized)
  local theme_table = Theme.find_theme(theme_id)

  if theme_table then
    --- Called on the client before a theme becomes the active one, which includes every reload
    -- of the active theme.
    -- @param theme_table [ThemeBase the theme that is about to be loaded]
    -- @return [Boolean Return false to prevent the theme from being loaded]
    if hook.Run('ShouldThemeLoad', theme_table) == false then
      return false
    end

    current_theme = theme_table

    local chain = {}
    local base = theme_table.base

    while base do
      table.insert(chain, 1, base)

      base = base.base
    end

    chain[#chain + 1] = theme_table

    local last_on_loaded

    for i = 1, #chain do
      local on_loaded = chain[i].on_loaded

      if on_loaded and on_loaded != last_on_loaded then
        on_loaded(current_theme)

        last_on_loaded = on_loaded
      end
    end

    Theme.set_derma_skin()

    --- Called on the client after a theme has become the active one: its `on_loaded` methods
    -- have run and its Derma skin has been applied. It is called again every time the theme is
    -- reloaded and after the screen resolution has changed. Plugins use it to add their own
    -- colors, fonts, options and panels to the theme; sizes computed here follow the
    -- resolution. Panels that are open stay open when the theme is loaded again for a
    -- resolution change, so a handler that recreates open panels skips that when `resized`
    -- is true.
    -- @param current_theme [ThemeBase the theme that has been loaded]
    -- @param resized [Boolean true when the active theme has been loaded again only because the
    --   screen resolution has changed, false when a theme has been loaded or reloaded]
    hook.Run('ThemeLoaded', current_theme, resized == true)

    return true
  end

  return false
end

--- Unloads the active theme, calling its on_unloaded method and the 'ThemeUnloaded' hook.
-- Can be prevented with the 'ShouldThemeUnload' hook. Does nothing if no theme is loaded.
function Theme.unload_theme()
  if !current_theme then return end

  --- Called on the client before the active theme is unloaded with `Theme.unload_theme`.
  -- @param current_theme [ThemeBase the active theme]
  -- @return [Boolean Return false to keep the theme loaded]
  if hook.Run('ShouldThemeUnload', current_theme) == false then
    return
  end

  if current_theme.on_unloaded then
    current_theme:on_unloaded()
  end

  --- Called on the client while the active theme is being unloaded, after its `on_unloaded`
  -- method has run and before it stops being the active theme.
  -- @param current_theme [ThemeBase the theme that is being unloaded]
  hook.Run('ThemeUnloaded', current_theme)

  current_theme = nil
end

--- Loads the active theme again, then calls its 'Reloaded' method and the 'ThemeReloaded'
-- hook. Does nothing if the theme has should_reload set to false, or if the
-- 'ShouldThemeReload' hook returns false. The theme is loaded the same way as the first
-- time, so the 'ShouldThemeLoad' hook can prevent the reload too; 'Reloaded' and
-- 'ThemeReloaded' are then not called.
function Theme.reload()
  if !current_theme then return end

  --- Called on the client before the active theme is reloaded with `Theme.reload`, which
  -- happens when the code is refreshed. Not called for a theme that has `should_reload` set to
  -- false.
  -- @param current_theme [ThemeBase the active theme]
  -- @return [Boolean Return false to prevent the theme from being reloaded]
  if (current_theme.should_reload == false) or hook.Run('ShouldThemeReload', current_theme) == false then
    return
  end

  if !Theme.load_theme(current_theme.id) then return end

  Theme.hook('Reloaded')
  --- Called on the client after `Theme.reload` has loaded the active theme again and called
  -- its `Reloaded` theme hook.
  -- @param current_theme [ThemeBase the active theme]
  hook.Run('ThemeReloaded', current_theme)
end

--- Checks whether the default theme has been loaded for the local player.
-- @return [Boolean]
function Theme.initialized()
  return Theme.has_initialized == true
end

--- Loads the default theme of the project, or the 'factory' theme if the project has none, and
-- marks the theme library as initialized. Called by the `Theme` hook handlers once the
-- local player has been initialized.
function Theme.load_default()
  Theme.load_theme((PROJECT and PROJECT.default_theme) or 'factory')
  Theme.has_initialized = true
end
