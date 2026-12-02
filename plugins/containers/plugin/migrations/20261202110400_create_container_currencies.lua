--- Migration that creates the `container_currencies` table: the balance of a container in one
-- currency, one row per container and currency, as a whole number of the smallest unit of the
-- currency. Deleting the container deletes its balances.

local CreateContainerCurrencies = ActiveRecord.Migration.new()

--- Creates the container_currencies table.
function CreateContainerCurrencies:change()
  create_table('container_currencies', function(t)
    t:references('container', { null = false, index = false, foreign_key = { on_delete = 'cascade' } })
    t:string { 'currency_id', null = false }
    t:bigint { 'amount', null = false, default = 0 }
    t:timestamps()
  end)

  add_index('container_currencies', { 'container_id', 'currency_id' }, { unique = true })
end

return CreateContainerCurrencies
