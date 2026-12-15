# frozen_string_literal: true

module IpBlockQueries
  extend Qsql::Queries

  COLUMNS = 'id, comment, expires_at, host(ip) AS ip, masklen(ip) AS prefix, severity, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM ip_blocks WHERE id = :id LIMIT 1"
  FindByIp = one "SELECT #{COLUMNS} FROM ip_blocks WHERE ip = :ip::inet ORDER BY id ASC LIMIT 1"
  ByIds = many "SELECT #{COLUMNS} FROM ip_blocks WHERE id = ANY(:ids::bigint[]) ORDER BY id ASC"
  Count = value 'SELECT COUNT(*) FROM ip_blocks'

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM ip_blocks
    WHERE TRUE /*severity*/ /*ids*/ /*ip*/ /*ips*/ /*containing*/ /*contained_by*/ /*overlapping*/
      /*expired*/ /*order_ip_asc*/ /*order_id_desc*/ /*order_id_asc*/ /*order_ip_desc*/
  SQL
  Collection.optional(:severity, 'AND severity = :severity')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:ip, 'AND ip = :ip::inet')
    .optional(:ips, 'AND ip = ANY(:ips::inet[])')
    .optional(:containing, 'AND ip >>= :network::inet')
    .optional(:contained_by, 'AND ip <<= :network::inet')
    .optional(:overlapping, 'AND (ip <<= :network::inet OR ip >>= :network::inet)')
    .optional(:expired, 'AND expires_at IS NOT NULL AND expires_at < :now')
    .optional(:order_ip_asc, 'ORDER BY ip ASC')
    .optional(:order_ip_desc, 'ORDER BY ip DESC')
    .optional(:order_id_asc, 'ORDER BY id ASC')
    .optional(:order_id_desc, 'ORDER BY id DESC')

  ExistsByIp = value 'SELECT 1 AS one FROM ip_blocks WHERE ip = :ip::inet LIMIT 1'
  ExistsByIpExcept = value 'SELECT 1 AS one FROM ip_blocks WHERE ip = :ip::inet AND id <> :except_id LIMIT 1'

  Networks = column <<~SQL
    SELECT host(ip) || '/' || masklen(ip) AS network
    FROM ip_blocks
    WHERE severity = :severity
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
  DeleteByIds = exec 'DELETE FROM ip_blocks WHERE id = ANY(:ids::bigint[])'
end
