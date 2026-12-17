# frozen_string_literal: true

module EntityCacheQueries
  extend Qsql::Queries

  Mention = one <<~SQL
    SELECT id, username, domain, url
    FROM accounts
    WHERE lower(username) = :username /*domain*/
    ORDER BY id ASC LIMIT 1
  SQL
  Mention.optional(:local, domain: 'AND domain IS NULL').optional(:remote, domain: 'AND lower(domain) = :domain')

  Emojis = many <<~SQL
    SELECT * FROM custom_emojis
    WHERE NOT disabled AND shortcode = ANY(:shortcodes::text[]) /*domain*/
  SQL
  Emojis.optional(:local, domain: 'AND domain IS NULL').optional(:remote, domain: 'AND domain = :domain')
end
