--- A container prop, a row of the `containers` table. Its id is the number that the prop keeps in
-- its `container_id` field and that its items are saved under. It names the static entity of the
-- prop (`static_entity_id`) and holds the name (`name`), the message (`message`) and the password
-- of the container as a hash (`password_hash`) and its salt (`password_salt`). Its balances are
-- rows of `container_currencies`. The containers of the map are loaded once into
-- `Containers.records`.
-- @module [Containers]

class 'Container' extends 'ActiveRecord::Base'
