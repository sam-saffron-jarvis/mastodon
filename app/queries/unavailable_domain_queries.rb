# frozen_string_literal: true

# Every remaining statement against unavailable_domains. The UnavailableDomain
# ActiveRecord model is retired; this module is the only application-level SQL
# surface for the table.
module UnavailableDomainQueries
  extend Qsql::Queries

  fragment :columns, 'id, domain, created_at, updated_at'

  Find = one 'SELECT {columns} FROM unavailable_domains WHERE id = :id LIMIT 1'

  FindByDomain = one 'SELECT {columns} FROM unavailable_domains WHERE domain = :domain LIMIT 1'

  ExistsByDomain = value 'SELECT 1 AS present FROM unavailable_domains WHERE domain = :domain LIMIT 1'

  Domains = column 'SELECT domain FROM unavailable_domains'

  MatchingDomains = column <<~SQL
    SELECT domain FROM unavailable_domains WHERE domain = ANY(:domains::varchar[])
  SQL

  Rows = many <<~SQL
    SELECT {columns} FROM unavailable_domains
    WHERE TRUE /*id*/ /*domain*/
    ORDER BY id /*order*/
  SQL

  Rows.optional(:id, 'AND id = ANY(:ids::bigint[])')
    .optional(:domain, 'AND domain = ANY(:domains::varchar[])')
    .optional(:descending, order: 'DESC')
    .optional(:ascending, order: 'ASC')

  Insert = one <<~SQL
    INSERT INTO unavailable_domains (domain, created_at, updated_at)
    VALUES (:domain, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE unavailable_domains
    SET domain = :domain, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM unavailable_domains WHERE id = :id'
end
