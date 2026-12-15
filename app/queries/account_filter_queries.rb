# frozen_string_literal: true

module AccountFilterQueries
  extend Qsql::Queries

  fragment :matching, <<~SQL.squish
    FROM accounts a
    WHERE a.id <> -99 /*origin*/ /*domain*/ /*status*/ /*username*/ /*display_name*/
      /*email*/ /*ip*/ /*invited_by*/ /*role_ids*/
  SQL
  Page = many <<~SQL
    SELECT to_jsonb(a) - 'private_key' AS account_attributes {matching}
      /*before*/ /*after*/ /*order*/ LIMIT :limit /*offset*/
  SQL
  Count = value 'SELECT count(*) {matching}'

  [Page, Count].each do |query|
    query.optional(:local, origin: 'AND a.domain IS NULL')
      .optional(:remote, origin: 'AND a.domain IS NOT NULL')
      .optional(:domain, 'AND lower(a.domain) = lower(:domain)')
      .optional(:active, status: 'AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL')
      .optional(:pending, status: 'AND EXISTS (SELECT 1 FROM users u WHERE u.account_id = a.id AND NOT u.approved)')
      .optional(:suspended, status: 'AND a.suspended_at IS NOT NULL')
      .optional(:disabled, status: <<~SQL.squish)
        AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
        AND EXISTS (SELECT 1 FROM users u WHERE u.account_id = a.id AND u.disabled)
      SQL
      .optional(:silenced, status: 'AND a.silenced_at IS NOT NULL')
      .optional(:sensitized, status: 'AND a.sensitized_at IS NOT NULL')
      .optional(:username, 'AND lower(a.username) LIKE lower(:username)')
      .optional(:display_name, 'AND a.display_name ILIKE :display_name')
      .optional(:email, 'AND EXISTS (SELECT 1 FROM users u WHERE u.account_id = a.id AND u.email ILIKE :email)')
      .optional(:ip, 'AND EXISTS (SELECT 1 FROM users u JOIN user_ips p ON p.user_id = u.id WHERE u.account_id = a.id AND p.ip <<= :ip::inet)')
      .optional(:invalid_ip, ip: 'AND FALSE')
      .optional(:invited_by, 'AND EXISTS (SELECT 1 FROM users u JOIN invites i ON i.id = u.invite_id WHERE u.account_id = a.id AND i.user_id = :invited_by)')
      .optional(:role_ids, 'AND EXISTS (SELECT 1 FROM users u WHERE u.account_id = a.id AND u.role_id = ANY(:role_ids::bigint[]))')
  end
  Page.optional(:before, 'AND a.id < :max_id')
    .optional(:after, 'AND a.id > :after_id')
    .optional(:offset, 'OFFSET :offset')
    .optional(:recent, order: 'ORDER BY a.id DESC')
    .optional(:ascending, order: 'ORDER BY a.id ASC')
    .optional(:by_activity, order: <<~SQL.squish)
      ORDER BY COALESCE((SELECT u.current_sign_in_at FROM users u WHERE u.account_id = a.id),
                        (SELECT st.last_status_at FROM account_stats st WHERE st.account_id = a.id),
                        to_timestamp(0)) DESC, a.id DESC
    SQL
end
