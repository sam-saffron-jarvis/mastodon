# frozen_string_literal: true

module IpBlockQueries
  extend Qsql::Queries

  COLUMNS = 'id, comment, expires_at, host(ip) AS ip, masklen(ip) AS prefix, severity, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM ip_blocks WHERE id = :id LIMIT 1"
  FindByIp = one "SELECT #{COLUMNS} FROM ip_blocks WHERE ip = :ip::inet ORDER BY id ASC LIMIT 1"
  ByIds = many("SELECT #{COLUMNS} FROM ip_blocks WHERE id = ANY(:ids::bigint[]) ORDER BY id ASC").skip_if_empty(:ids)
  fragment :admin_network, 'FROM ip_blocks WHERE TRUE /*network*/'
  Count = value 'SELECT COUNT(*) {admin_network}'
  NetworkPage = many "SELECT #{COLUMNS} {admin_network} ORDER BY ip_blocks.ip ASC, id ASC LIMIT :limit OFFSET :offset"
  [Count, NetworkPage].each do |query|
    query.optional(:overlapping, network: 'AND (ip <<= :network::inet OR ip >>= :network::inet)')
  end

  CursorPage = many <<~SQL
    SELECT #{COLUMNS} FROM ip_blocks WHERE TRUE /*before*/ /*after*/
    ORDER BY id /*direction*/ LIMIT :limit
  SQL
  CursorPage.optional(:ascending, direction: 'ASC').optional(:descending, direction: 'DESC')
            .optional(:before, 'AND id < :before_id').optional(:after, 'AND id > :after_id')

  RegistrationPolicy = value <<~SQL
    SELECT 1 AS present FROM ip_blocks WHERE severity = :severity AND ip >>= :network::inet LIMIT 1
  SQL

  CoveringIds = column 'SELECT id FROM ip_blocks WHERE ip >>= :network::inet /*after*/ ORDER BY id LIMIT :limit'
  ContainedIds = column 'SELECT id FROM ip_blocks WHERE ip <<= :network::inet /*after*/ ORDER BY id LIMIT :limit'
  ExpiredIds = column 'SELECT id FROM ip_blocks WHERE expires_at < :cutoff /*after*/ ORDER BY id LIMIT :limit'
  [CoveringIds, ContainedIds, ExpiredIds].each { |query| query.optional(:after, 'AND id > :after_id') }

  ExistsByIp = value 'SELECT 1 AS one FROM ip_blocks WHERE ip = :ip::inet LIMIT 1'
  ExistsByIpExcept = value 'SELECT 1 AS one FROM ip_blocks WHERE ip = :ip::inet AND id <> :except_id LIMIT 1'

  Networks = column <<~SQL
    SELECT host(ip) || '/' || masklen(ip) AS network
    FROM ip_blocks
    WHERE severity = :severity ORDER BY id
  SQL

  Insert = one <<~SQL
    INSERT INTO ip_blocks (comment, expires_at, ip, severity, created_at, updated_at)
    VALUES (:comment, :expires_at, :ip::inet, :severity, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE ip_blocks SET comment = :comment, expires_at = :expires_at, ip = :ip::inet, severity = :severity, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM ip_blocks WHERE id = :id'
  DeleteByIds = exec <<~SQL
    DELETE FROM ip_blocks WHERE id = ANY(:ids::bigint[])
      AND (:cutoff::timestamp IS NULL OR expires_at < :cutoff)
  SQL
end
