--- Keys of the hotbar, and the keys and drops of the interfaces that show the items of the local
-- player: the inventory tab of the tab menu, the bar of the context menu and the container view.
--
-- The number keys of the top row, `KEY_1` to `KEY_0`, and the drop key (`Hotbar.drop_key`) are
-- read once a frame (`Hotbar.poll_keys`), whatever they are bound to. A number key counts only
-- when the bar shows its slot to the local player (`Hotbar.shows_slot`); the hotbar leaves the
-- keys of the other slots alone, so their binds run. While the cursor is over no item, a number
-- key selects the slot of its number (`PlayerSelectSlot`), unless the local player is dead or
-- holds the walk key, the weapon selector is open, or a panel has the keyboard, as the tab menu,
-- the container view and every text field have.
--
-- While the cursor is over an item of the storage of the local player or over an entry of a
-- bar, the number keys and the drop key act on it instead. A number key puts the item on the
-- slot of that number, the same request as dragging it there (`fl_hotbar_place`), or moves the
-- entry there (`fl_hotbar_move`); the key of the slot of the hovered entry, keys 8, 9 and 0 and
-- those of slots past the item slots of the player do nothing. The drop key drops one instance
-- of the item into the world with the drop request of the inventory panels (`fl_item_drop`):
-- the hovered instance of a stack, the item of an equipped entry, or one instance of a pinned
-- item that the player carries, which leaves the pin on the bar. In the inventory screens it
-- drops as it goes down. On the bar that the context menu or a key press shows
-- (`Hotbar.is_popup_slot`) it drops only on a quick press, one that ends within
-- `Hotbar.quick_drop_time` with the cursor still over the same slot, and drops the instance
-- that the slot showed when the key went down; a longer press drops nothing and runs the bind
-- of the key once that time is up, so that Q held over the bar opens the spawn menu a fifth of
-- a second late. The hotbar runs both halves of such a bind: the release of a `+` command that
-- it has run stays taken, and the hotbar runs the `-` command itself once the key is up or the
-- game window loses focus, so that Q released closes the spawn menu.
--
-- An item slot is hovered only while the cursor is visible and the engine reports that slot
-- under it (`Hotbar.get_hovered_slot`). No key is read while something is dragged, while the
-- game window does not have focus, while a text field has the keyboard, while a binder traps a
-- key or while the game menu or the console is open, and a press of the drop key that is still
-- pending then neither drops nor runs its bind. The presses of the binds of the keys that the
-- hotbar acts on, and the releases of the binds whose presses have been taken, reach neither
-- the weapon selector nor the game (`Hotbar.take_bind`).
--
-- An entry dragged off the bar onto an item of an inventory panel is combined with that item
-- when either of them can be used on the other (see `lib/sh_combine.lua`). Otherwise it is
-- taken off the hotbar when it is dropped onto an inventory panel of the storage of the local
-- player, and stays when it is dropped onto another one (`Hotbar.receive_entry_on_inventory`).
-- Dropped onto the world outside the card of its bar, or onto the bare background of the
-- inventory tab or of the tab menu outside that card, its item is dropped as the drop key drops
-- it (`Hotbar.receive_entry_in_world`, `Hotbar.is_world_panel`, `Hotbar.is_cursor_on_card`,
-- `Hotbar.is_cursor_in_air`). Any other panel keeps the entry, the buttons of the tab menu
-- included. An item dragged out of an inventory is told apart the same way: dropped onto the
-- thin air of those backgrounds or of the container view it is dropped into the world, and onto
-- any other panel on them it stays in its inventory (`Inventories.receive_item_on_background`).
-- @module [Hotbar]

const IsValid = IsValid
const RealTime = RealTime
const has_focus = system.HasFocus
const IN_WALK = IN_WALK
const is_key_down = input.IsKeyDown
const is_key_trapping = input.IsKeyTrapping
const is_game_ui_visible = gui.IsGameUIVisible
const is_console_visible = gui.IsConsoleVisible
const is_cursor_visible = vgui.CursorVisible
const get_hovered_panel = vgui.GetHoveredPanel
const get_keyboard_focus = vgui.GetKeyboardFocus
const is_dragging = dragndrop.IsDragging

mod 'Hotbar'

--- The key that drops the hovered item into the world. A plugin or the project may set another
-- `KEY_` code on the client.
Hotbar.drop_key = Hotbar.drop_key or KEY_Q

--- The longest press of the drop key, in seconds, that drops the hovered entry of the bar that
-- the context menu or a key press shows; a longer one runs the bind of the key. A plugin or the
-- project may set another on the client.
Hotbar.quick_drop_time = Hotbar.quick_drop_time or 0.2

--- The slots of the number keys.
const key_slots = {
  [KEY_1] = 1, [KEY_2] = 2, [KEY_3] = 3, [KEY_4] = 4, [KEY_5] = 5,
  [KEY_6] = 6, [KEY_7] = 7, [KEY_8] = 8, [KEY_9] = 9, [KEY_0] = 0
}

local is_polling = false
local key_states = {}
local taken_binds = {}
local drop_ids = {}
local drop_slot
local drop_item_obj
local drop_press_key
local drop_pressed_at
local drop_bind
local replayed_bind
local replayed_key

--- Returns the item slot under the cursor: a panel that answers `get_hover_target`, such as an
-- `fl_inventory_item` or `fl_hotbar_slot`, that the engine reports under the visible cursor.
-- Nothing is hovered while the cursor is hidden or something is dragged.
-- @return [Panel the slot, nil when the cursor is over none]
function Hotbar.get_hovered_slot()
  if !is_cursor_visible() or is_dragging() then return end

  local panel = get_hovered_panel()

  if IsValid(panel) and panel.get_hover_target and panel:IsVisible() then
    return panel
  end
end

--- Returns what the keys act on while the cursor is over an item slot (see
-- `Hotbar.get_hovered_slot`), as the slot tells it (see `fl_inventory_item` and
-- `fl_hotbar_slot`).
-- @return [Item the item to put on a slot, Number the slot of the hovered entry of the bar, nil
--   for an item of an inventory, Item the instance that the drop key drops, nil if there is
--   none; nothing when no item is hovered]
function Hotbar.get_hover_target()
  local panel = Hotbar.get_hovered_slot()

  if panel then
    return panel:get_hover_target()
  end
end

--- Checks whether an item slot is one of the bar that the context menu or a key press shows
-- (`Hotbar.popup_panel`), where the drop key drops only on a quick press, rather than one of an
-- inventory screen, where it drops at once.
-- @param panel [Panel the fl_inventory_item or fl_hotbar_slot]
-- @return [Boolean]
function Hotbar.is_popup_slot(panel)
  local popup = Hotbar.popup_panel

  return IsValid(popup) and panel:GetParent() == popup
end

--- Tells what a number key does to the hovered item or entry.
-- @param hovered_slot [Number/Nil the slot of the hovered entry of the bar, nil for an item of
--   an inventory]
-- @param slot [Number the slot of the key]
-- @return [String 'move' to move the entry to the slot, 'place' to put the item on it; nil when
--   the key does nothing]
function Hotbar.get_key_action(hovered_slot, slot)
  if slot == hovered_slot or !Hotbar.is_item_slot(slot) then return end

  return hovered_slot != nil ? 'move' : 'place'
end

--- Asks the server to drop an item of the storage of the local player into the world, with the
-- drop request of the inventory panels.
-- @param item_obj [Item]
function Hotbar.drop_item(item_obj)
  drop_ids[1] = item_obj.instance_id

  Cable.send('fl_item_drop', drop_ids)
end

--- Drops the item of an entry of the hotbar into the world: the item of an equipped entry, or
-- one instance of a pinned item that the local player carries. Does nothing for a pin that the
-- player has none of, or a slot without an entry.
-- @param slot [Number]
function Hotbar.drop_entry(slot)
  local item_obj = Hotbar.get_slot_state(slot)?.instance

  if item_obj then
    Hotbar.drop_item(item_obj)
  end
end

--- Drops an item for the drop key: closes the menus of items, whose item may be gone after the
-- drop, and asks the server to drop the item, if there is one.
-- @param item_obj [Item/Nil the instance to drop, nil for a pin that the player has none of]
function Hotbar.drop_for_key(item_obj)
  CloseDermaMenus()

  if item_obj then
    Hotbar.drop_item(item_obj)
  end
end

--- Acts on the hovered item or entry for a key, see the file description: the drop key drops it
-- (see `Hotbar.drop_for_key`).
-- @param key [Number KEY_ enumerator]
function Hotbar.press_hover_key(key)
  local item_obj, hovered_slot, drop_obj = Hotbar.get_hover_target()

  if !item_obj then return end

  if key == Hotbar.drop_key then
    Hotbar.drop_for_key(drop_obj)

    return
  end

  local slot = key_slots[key]
  local action = slot and Hotbar.get_key_action(hovered_slot, slot)

  if action == 'move' then
    Cable.send('fl_hotbar_move', hovered_slot, slot)
  elseif action == 'place' then
    Cable.send('fl_hotbar_place', slot, item_obj.instance_id)
  end
end

--- Checks whether the keys may be read at all: the game window has focus, no text field has
-- the keyboard, no binder traps a key and neither the game menu nor the console is open.
-- @return [Boolean]
local function can_read_keys()
  if !has_focus() or is_game_ui_visible() or is_console_visible() or is_key_trapping() then return false end

  local focus = get_keyboard_focus()

  return !IsValid(focus) or focus:GetClassName() != 'TextEntry'
end

--- Checks whether the number keys select slots while the cursor is over no item: the local
-- player is alive and does not hold the walk key, the weapon selector is closed (see
-- `Hotbar.is_selector_open`) and no panel has the keyboard, which would take the keys from the
-- binds of the game.
-- @return [Boolean]
local function can_select_keys()
  local client = PLAYER

  return IsValid(client) and client:Alive() and !client:KeyDown(IN_WALK) and !Hotbar.is_selector_open()
    and !IsValid(get_keyboard_focus())
end

--- Acts on a key that has gone down. A number key whose slot the bar does not show does nothing.
-- Over an item the key acts on the item (see `Hotbar.press_hover_key`), except that the drop key
-- over a slot of the bar that the context menu or a key press shows starts a press that drops
-- the instance the slot shows only if it is quick. Over no item, a number key selects the slot
-- of its number while the number keys select slots.
-- @param key [Number KEY_ enumerator]
function Hotbar.press_key(key)
  local is_drop = key == Hotbar.drop_key
  local slot = key_slots[key]

  if !is_drop and !Hotbar.shows_slot(slot) then return end

  local panel = Hotbar.get_hovered_slot()

  if panel then
    local item_obj, _hovered_slot, drop_obj = panel:get_hover_target()

    if item_obj then
      if is_drop and Hotbar.is_popup_slot(panel) then
        drop_slot, drop_item_obj, drop_press_key, drop_pressed_at = panel, drop_obj, key, RealTime()

        return
      end

      if is_drop then
        drop_bind = nil
      end

      Hotbar.press_hover_key(key)

      return
    end
  end

  if is_drop or !can_select_keys() then return end

  --- Called on the client when the local player presses one of the number keys of the top
  -- row, `KEY_1` to `KEY_9` and `KEY_0`, whatever is bound to it, while the bar shows its slot
  -- to them, the cursor is over no item, the player is alive and does not hold the walk key,
  -- the weapon selector is closed and no panel has the keyboard. The Items plugin handles it by
  -- selecting that slot of the hotbar. It is run with `Plugin.call`, so gamemode functions do
  -- not receive it.
  -- @param client [Player The local player]
  -- @param slot [Number Number of the slot of the key, 1 to 9 or 0]
  -- @realm [client]
  Plugin.call('PlayerSelectSlot', PLAYER, slot)
end

--- Notes whether a key is down and tells whether it has gone down since it was last read.
-- @param key [Number KEY_ enumerator]
-- @return [Boolean]
local function went_down(key)
  local down = is_key_down(key)
  local was_down = key_states[key]

  key_states[key] = down

  return down and !was_down
end

--- Runs the `-` half of the `+` command that `run_drop_bind` has run, with the code of its key,
-- and forgets it. Its release stays taken (see `Hotbar.take_bind`), so this is the one release
-- that runs.
local function release_drop_bind()
  local command = '-'..replayed_bind:sub(2)..' '..replayed_key

  replayed_bind, replayed_key = nil, nil

  PLAYER:ConCommand(command)
end

--- Runs the bind of the drop key whose press has been taken, if its key is still down, as the
-- engine runs a bind: a command that starts with `+` gets the code of the key, and the hotbar
-- keeps it to run its `-` half itself once the key is up (see `release_drop_bind`), while its
-- release stays taken. A command without a `+` has no release, and its mark is removed.
-- Forgets the bind either way.
local function run_drop_bind()
  local bind, key = drop_bind, drop_press_key

  drop_bind = nil

  if !bind or !is_key_down(key) then return end

  if !bind:start_with('+') then
    taken_binds[bind] = false

    PLAYER:ConCommand(bind)

    return
  end

  if replayed_bind then
    release_drop_bind()
  end

  replayed_bind, replayed_key = bind, key

  PLAYER:ConCommand(bind..' '..key)
end

--- Forgets a pending press of the drop key without dropping anything or running its bind.
local function cancel_drop_press()
  drop_slot, drop_item_obj, drop_pressed_at, drop_bind = nil, nil, nil, nil
end

--- Settles a pending press of the drop key. Once it has lasted longer than
-- `Hotbar.quick_drop_time` with the key down, the press drops nothing and its bind runs. Once
-- the key is up, the instance that the slot showed when the key went down is dropped if the
-- press was quick and the cursor is still over that slot.
local function settle_drop_press()
  local elapsed = RealTime() - drop_pressed_at
  local quick_drop_time = Hotbar.quick_drop_time

  if is_key_down(drop_press_key) then
    if elapsed > quick_drop_time then
      drop_slot, drop_item_obj, drop_pressed_at = nil, nil, nil

      run_drop_bind()
    end

    return
  end

  local panel, item_obj = drop_slot, drop_item_obj

  cancel_drop_press()

  if elapsed <= quick_drop_time and IsValid(panel) and panel == Hotbar.get_hovered_slot() then
    Hotbar.drop_for_key(item_obj)
  end
end

--- Reads the number keys and the drop key and acts on one key a frame (see `Hotbar.press_key`):
-- the drop key if it has gone down, otherwise one of the number keys that have. First runs the
-- `-` half of a bind of the drop key that the hotbar has run once its key is up or the game
-- window has lost focus, whatever else has happened meanwhile. While the keys cannot be read, a
-- pending press of the drop key is forgotten, and the first read after that only notes which
-- keys are down, so that a key held before does not count. Then settles a pending press of the
-- drop key, and runs the bind of a press of the drop key that has been taken without starting
-- one. Called every frame; allocates nothing.
function Hotbar.poll_keys()
  if replayed_bind and (!has_focus() or !is_key_down(replayed_key)) then
    release_drop_bind()
  end

  if !can_read_keys() then
    is_polling = false

    cancel_drop_press()

    return
  end

  local fresh = !is_polling
  local pressed_key

  is_polling = true

  for key in pairs(key_slots) do
    if went_down(key) then
      pressed_key = key
    end
  end

  local drop_key = Hotbar.drop_key

  if went_down(drop_key) then
    pressed_key = drop_key
  end

  if pressed_key and !fresh then
    Hotbar.press_key(pressed_key)
  end

  if drop_pressed_at then
    settle_drop_press()
  elseif drop_bind then
    run_drop_bind()
  end
end

--- Checks whether the hotbar acts on a key, so that its bind does not run: a number key whose
-- slot the bar shows (see `Hotbar.shows_slot`) while an item is hovered or while the number keys
-- select slots, or the drop key while an item is hovered.
-- @param code [Number/Nil KEY_ enumerator]
-- @return [Boolean]
function Hotbar.takes_key(code)
  local is_drop = code == Hotbar.drop_key
  local slot = key_slots[code]

  if (!is_drop and slot == nil) or !can_read_keys() then return false end
  if !is_drop and !Hotbar.shows_slot(slot) then return false end
  if Hotbar.get_hover_target() then return true end

  return !is_drop and can_select_keys()
end

--- Tells whether the hotbar takes a bind that has gone down or up, so that it reaches neither
-- the weapon selector nor the game. A press is taken when the hotbar acts on its key (see
-- `Hotbar.takes_key`), and marks the bind; the bind of a taken press of the drop key is kept,
-- so that `Hotbar.poll_keys` runs it once the press turns out to be no quick one. A press that
-- is not taken removes the mark. A release is taken exactly when the bind is marked, whatever
-- is hovered, and removes the mark, so that the release of a bind always goes where its press
-- went: the release of a `+` command that the hotbar has run for a long press of the drop key
-- stays taken, as the hotbar runs its `-` half itself. Allocates nothing but the first mark of
-- a bind.
-- @param bind [String]
-- @param pressed [Boolean true when the bind has gone down, false when it has gone up]
-- @param code [Number/Nil KEY_ enumerator of the key that has triggered the bind]
-- @return [Boolean]
function Hotbar.take_bind(bind, pressed, code)
  if !pressed then
    if !taken_binds[bind] then return false end

    taken_binds[bind] = false

    return true
  end

  if !Hotbar.takes_key(code) then
    if taken_binds[bind] then
      taken_binds[bind] = false
    end

    return false
  end

  taken_binds[bind] = true

  if code == Hotbar.drop_key then
    drop_bind, drop_press_key = bind, code
  end

  return true
end

--- Checks whether a panel under the cursor is the world rather than the interface: no panel,
-- the world panel, or a panel whose clicks go to the world, such as the context menu.
-- @param panel [Panel/Nil]
-- @return [Boolean]
function Hotbar.is_world_panel(panel)
  return !IsValid(panel) or panel == vgui.GetWorldPanel() or panel:IsWorldClicker()
end

--- Checks whether the cursor is within the card that the theme draws around a panel, which
-- reaches the `inventory_card_margin` theme option past its bounds on every side.
-- @param panel [Panel the fl_hotbar or another panel drawn with PaintInventoryBackground]
-- @return [Boolean]
function Hotbar.is_cursor_on_card(panel)
  if !IsValid(panel) then return false end

  local margin = Theme.get_option('inventory_card_margin', 0)
  local x, y = panel:LocalCursorPos()
  local w, h = panel:GetSize()

  return x >= -margin and y >= -margin and x < w + margin and y < h + margin
end

--- Handles an entry of the bar dropped onto an inventory panel: combines its item with the
-- item of the slot under the cursor when either can be used on the other (see
-- `fl_inventory_item:get_entry_combination`), and otherwise takes the entry off the hotbar if
-- the inventory is part of the storage of the local player, which unequips an equipped item
-- where it lies, and keeps it if not. It is the receiver of the inventory panels for entries.
-- @param receiver [Panel the fl_inventory]
-- @param dropped [List<Panel> the dragged fl_hotbar_slot panels]
-- @param is_dropped [Boolean]
function Hotbar.receive_entry_on_inventory(receiver, dropped, is_dropped)
  local source = dropped[1]

  if !is_dropped or !IsValid(source) then return end

  source.drop_handled = true

  local slot = get_hovered_panel()
  local entry_obj = IsValid(slot) and slot.get_entry_combination and slot:get_entry_combination(source)

  if entry_obj then
    Cable.send('fl_item_combine', entry_obj.instance_id, slot.item_data.instance_id)
  elseif source.kind and Hotbar.is_storage(receiver:get_inventory(), PLAYER) then
    Cable.send('fl_hotbar_clear', source.slot)
  end
end

--- Checks whether the cursor is on the thin air of a panel whose bare background drops what is
-- dropped onto it into the world: nothing but the panel itself is under the cursor, and the
-- cursor is not on the card that the theme draws around a hotbar panel, which belongs to the bar
-- (see `Hotbar.is_cursor_on_card`). The receivers of the backgrounds for entries of the bar and
-- for items of inventories both ask it.
-- @param receiver [Panel the background: the fl_inventory_menu, the tab menu or another panel
--   that holds fl_inventory panels]
-- @return [Boolean]
function Hotbar.is_cursor_in_air(receiver)
  if get_hovered_panel() != receiver then return false end

  for panel in pairs(Hotbar.panels) do
    if Hotbar.is_cursor_on_card(panel) then return false end
  end

  return true
end

--- Handles an entry of the bar dropped onto the inventory tab of the tab menu or onto the tab
-- menu itself, whose bare backgrounds drop items into the world: drops its item when the cursor
-- is on their thin air (see `Hotbar.is_cursor_in_air`), and keeps it when a panel on the
-- background without a receiver of its own is under the cursor, such as a button of the tab
-- menu, or the card of the bar. It is the receiver of the `fl_inventory_menu` panel and of the
-- tab menu for entries.
-- @param receiver [Panel the fl_inventory_menu or the tab menu]
-- @param dropped [List<Panel> the dragged fl_hotbar_slot panels]
-- @param is_dropped [Boolean]
function Hotbar.receive_entry_in_world(receiver, dropped, is_dropped)
  local source = dropped[1]

  if !is_dropped or !IsValid(source) then return end

  source.drop_handled = true

  if source.kind and Hotbar.is_cursor_in_air(receiver) then
    Hotbar.drop_entry(source.slot)
  end
end
