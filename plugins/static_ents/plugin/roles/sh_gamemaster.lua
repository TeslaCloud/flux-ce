--- Adds the deletion of removed static entities for good to the `gamemaster` role, and through it
-- to every role based on it.

--- Allows the 'manage_static_entities' permission.
function ROLE:define_permissions()
  can 'manage_static_entities'
end
