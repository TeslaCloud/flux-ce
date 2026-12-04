--- Money lying in the world (`fl_money`): holds a whole amount of one currency and hands it to
-- the player who uses it (`Currencies:pickup_money`), unless the PlayerCanPickupMoney or the
-- PrePlayerPickupMoney hook prevents that. It is created by `Currencies:spawn_money` and by
-- `Currencies:drop_money`, which `Entity:drop_money` puts the money of a player into the world
-- with. While the `currencies_save_dropped_money` config is on, every one of them has a row in
-- the `dropped_money` table (its record is in the `dropped_money` field of the entity), which
-- is deleted when the money is picked up or removed.

AddCSLuaFile()

ENT.Type = 'anim'
ENT.PrintName = 'Money'
ENT.Category = 'Flux'
ENT.Spawnable = false
ENT.RenderGroup = RENDERGROUP_BOTH

--- Returns the currency this money entity holds.
-- @return [String currency ID, or nil if it has not been set]
function ENT:get_currency()
  return self:get_nv('fl_currency')
end

--- Returns how much money this entity holds.
-- @return [Number amount, or nil if it has not been set]
function ENT:get_currency_amount()
  return self:get_nv('fl_currency_amount')
end

--- Sets the currency this money entity holds. Server only.
-- @param value [String currency ID]
function ENT:set_currency(value)
  self:set_nv('fl_currency', value)
end

--- Sets how much money this entity holds. Server only.
-- @param value [Number]
function ENT:set_currency_amount(value)
  self:set_nv('fl_currency_amount', value)
end

if SERVER then
  --- Sets up physics, use type and collision group, and wakes the physics object. A money model
  -- without a collision model gets a box instead, see `Entity:init_physics_box`.
  function ENT:Initialize()
    self:SetSolid(SOLID_VPHYSICS)
    self:SetMoveType(MOVETYPE_VPHYSICS)
    self:PhysicsInit(SOLID_VPHYSICS)
    self:SetUseType(ONOFF_USE)
    self:SetCollisionGroup(COLLISION_GROUP_PASSABLE_DOOR)

    local phys_obj = self:GetPhysicsObject()

    if !IsValid(phys_obj) then
      self:init_physics_box()

      phys_obj = self:GetPhysicsObject()
    end

    if IsValid(phys_obj) then
      phys_obj:EnableMotion(true)
      phys_obj:Wake()
    end
  end

  --- Lets the activator pick the money up: asks the PlayerCanPickupMoney and the
  -- PrePlayerPickupMoney hooks, gives the money to the activator with
  -- `Currencies:pickup_money` and removes the entity. Only players pick money up, at most
  -- once every half second (`Currencies:is_throttled`), and only once the data of the server has
  -- loaded, which they are told otherwise; money that is being removed cannot be picked up
  -- again. The entity stays if either hook returns false, if the money
  -- is refused, as it is when the CanEntityReceiveMoney hook refuses it, or if the pickup
  -- could not be written.
  -- @param activator [Entity]
  -- @param _caller [Entity]
  -- @param _use_type [Number USE_* enum]
  -- @param _value [Number]
  function ENT:Use(activator, _caller, _use_type, _value)
    if !IsValid(activator) or !activator:IsPlayer() or self:IsMarkedForDeletion() then return end
    if Currencies:is_throttled(activator) or !Flux.check_data_loaded(activator) then return end

    --- Decides whether a player may pick up money lying in the world: the rule, such as the
    -- Currencies plugin keeping money that has just been dropped from being picked up. Called
    -- on the server when a player uses an fl_money entity, before `PrePlayerPickupMoney`.
    -- @param activator [Player the player who used the money]
    -- @param entity [Entity the fl_money entity]
    -- @return [Boolean return false to prevent the pickup]
    if hook.Run('PlayerCanPickupMoney', activator, self) == false then return end

    --- Called on the server right before money is picked up, once every `PlayerCanPickupMoney`
    -- handler has allowed the pickup and before anything has changed hands. A handler can
    -- still cancel this pickup or take note of it; the money itself is given by
    -- `Currencies:pickup_money` once the hook has run.
    -- @param activator [Player the player who used the money]
    -- @param entity [Entity the fl_money entity; its get_currency and get_currency_amount
    --   methods return what it holds]
    -- @return [Boolean return false to leave the money where it is. A returned value keeps
    --   the handlers after it from running, so return nothing otherwise]
    if hook.Run('PrePlayerPickupMoney', activator, self) == false then return end

    if Currencies:pickup_money(activator, self) then
      --- Called on the server after a player has picked money up and the pickup has been
      -- written, right before the money entity is removed. Not called when nothing has changed
      -- hands or the pickup could not be written.
      -- @param activator [Player the player who has picked the money up]
      -- @param entity [Entity the fl_money entity]
      hook.Run('PostPlayerPickupMoney', activator, self)

      self:Remove()
    end
  end

  --- Deletes the row of the money when it is removed for any reason but a pickup, a map
  -- cleanup or the shutdown of the server.
  function ENT:OnRemove()
    Currencies:dropped_money_removed(self)
  end
else
  local title_color = Color(255, 255, 255)
  local outline_color = Color(0, 0, 0)

  --- Draws the entity's model.
  function ENT:Draw()
    self:DrawModel()
  end

  --- Draws the amount, written by `Currencies:format`, when the local player looks at the
  -- entity, fading out over 300 units, and records the area of the text with
  -- `Flux.TargetID:set_area`.
  -- @param x [Number]
  -- @param y [Number]
  -- @param distance [Number distance between the local player and the entity]
  function ENT:DrawTargetID(x, y, distance)
    local currency = self:get_currency()
    local amount = self:get_currency_amount()
    local currency_data = isstring(currency) and Currencies:find_currency(currency)

    if !currency_data or !amount then return end

    local name = t(currency_data.name)

    if self.target_name != name or self.target_amount != amount then
      self.target_name = name
      self.target_amount = amount
      self.target_title = Currencies:format(currency, amount)
    end

    local alpha = 255 - 255 * (distance / 300)

    if alpha <= 0 then return end

    local title = self.target_title
    local font = Theme.get_font('tooltip_large')
    local text_w, text_h = util.text_size(title, font)
    local accent = Theme.get_color('accent_light')

    title_color.r, title_color.g, title_color.b, title_color.a = accent.r, accent.g, accent.b, alpha
    outline_color.a = alpha

    draw.SimpleTextOutlined(title, font, x - text_w * 0.5, y, title_color, nil, nil, 1, outline_color)

    Flux.TargetID:set_area(self, text_w * -0.5, 0, text_w * 0.5, text_h)
  end
end
