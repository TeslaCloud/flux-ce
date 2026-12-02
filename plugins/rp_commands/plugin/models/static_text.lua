--- A static text placed on a map with the `its` command, a row of the `static_texts` table: the
-- map it belongs to (`map`), the text (`text`), the name and the SteamID of the player who
-- placed it (`author_name`, `author_steam_id`), its position (`pos_x`, `pos_y`, `pos_z`) and
-- when it was placed (`created_at`). The id of the row is the key of the text in
-- `RPCommands.texts`, on the server and on the clients.

class 'StaticText' extends 'ActiveRecord::Base'
