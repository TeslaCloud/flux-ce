--- Server-side hooks of the Vendors plugin: loads the vendors, writes the vendors whose write
-- has failed, keeps them through a map cleanup, deletes the rows of removed vendors and stops
-- the trading of players who may not trade anymore.

--- Loads and spawns the vendors of the map when the framework loads its data.
function Vendors:LoadData()
  self:load()
end

--- Writes the vendors whose write has failed when the framework saves its data.
function Vendors:SaveData()
  self:flush()
end

--- Writes the vendors whose write has failed before a map cleanup, and keeps their rows while
-- the cleanup removes them.
function Vendors:PreCleanupMap()
  self:flush()

  self.cleaning_up = true
end

--- Writes where a vendor stands once staff have dropped it with the physics gun.
-- @param _actor [Player]
-- @param entity [Entity the entity that has been dropped]
function Vendors:PhysgunDrop(_actor, entity)
  if self:is_vendor(entity) then
    self:save_position(entity)
  end
end

--- Spawns the vendors again once a map cleanup has removed them.
function Vendors:PostCleanupMap()
  self.cleaning_up = nil

  self:respawn()
end

--- Stops the trading of the players who have died, walked out of reach of their vendor or
-- whose vendor is gone, so that it does not depend on the client closing the trade panel.
function Vendors:OneSecond()
  for actor, session in pairs(self.sessions) do
    if !IsValid(actor) then
      self.sessions[actor] = nil
    elseif !self:is_vendor(session.vendor) then
      self:close(actor, false, true)
    elseif !actor:is_in_reach(session.vendor) then
      self:close(actor)
    end
  end
end

--- Forgets the trading session of a player who has left.
-- @param actor [Player]
function Vendors:PlayerDisconnected(actor)
  self.sessions[actor] = nil
end

--- Stops the trading of a player whose active character changes.
-- @param owner [Player]
-- @param _character [Character]
function Vendors:ActiveCharacterSet(owner, _character)
  self:close(owner, false, true)
end

--- Stops the trading of a player who drops their character.
-- @param owner [Player]
-- @param _character [Character the character that is being dropped]
function Vendors:ActiveCharacterCleared(owner, _character)
  self:close(owner, false, true)
end

--- Closes the trade panel of the customers of a vendor that is being removed, and deletes the
-- row of the vendor unless a map cleanup or the shutdown of the server removes it.
-- @param entity [Entity]
function Vendors:EntityRemoved(entity)
  if !self:is_vendor(entity) then return end

  for _, customer in ipairs(self:get_customers(entity)) do
    self:close(customer, false, true)
  end

  self:vendor_removed(entity)
end
