# frozen_string_literal: true

module UserIpQueries
  extend Qsql::Queries

  Collection = many <<~SQL.squish
    SELECT to_jsonb(u) AS attributes FROM user_ips u
    WHERE TRUE /*user_id*/ /*user_ids*/ /*contained_by*/ /*containing*/ /*overlapping_with*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:user_id, 'AND u.user_id = :user_id')
    .optional(:user_ids, 'AND u.user_id = ANY(:user_ids::bigint[])')
    .optional(:contained_by, 'AND u.ip <<= :value::inet')
    .optional(:containing, 'AND u.ip >>= :value::inet')
    .optional(:overlapping_with, 'AND (u.ip <<= :value::inet OR u.ip >>= :value::inet)')
    .optional(:by_used_at_desc, order: 'ORDER BY u.used_at DESC')
    .optional(:by_used_at_asc, order: 'ORDER BY u.used_at ASC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Count = value 'SELECT count(*) FROM user_ips u'
end
