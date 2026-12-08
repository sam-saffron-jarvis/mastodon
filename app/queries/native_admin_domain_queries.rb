# frozen_string_literal: true

module NativeAdminDomainQueries
  extend Qsql::Queries

  # rubocop:disable Rails/SquishedSQLHeredocs -- The standalone qsql check does not load Active Support.
  Allows = many(<<~SQL)
    SELECT id, domain, created_at
    FROM domain_allows
    WHERE TRUE /*before*/ /*after*/
    ORDER BY id /*direction*/ LIMIT :limit
  SQL

  EmailDomainBlocks = many(<<~SQL)
    SELECT id, domain, created_at, allow_with_approval
    FROM email_domain_blocks
    WHERE TRUE /*before*/ /*after*/
    ORDER BY id /*direction*/ LIMIT :limit
  SQL

  Tags = many(<<~SQL)
    SELECT id, name, display_name, trendable, usable, reviewed_at, listable,
           EXISTS (SELECT 1 FROM tag_follows f WHERE f.tag_id = tags.id AND f.account_id = :account_id::bigint) AS following,
           EXISTS (SELECT 1 FROM featured_tags f WHERE f.tag_id = tags.id AND f.account_id = :account_id::bigint) AS featuring
    FROM tags
    WHERE TRUE /*before*/ /*after*/
    ORDER BY id /*direction*/ LIMIT :limit
  SQL

  # rubocop:enable Rails/SquishedSQLHeredocs

  [Allows, EmailDomainBlocks, Tags].each do |query|
    query.optional(:before, before: 'AND id < :max_id')
      .optional(:since, after: 'AND id > :since_id')
      .optional(:backward, direction: 'DESC')
      .optional(:forward, after: 'AND id > :min_id', direction: 'ASC')
  end
end
