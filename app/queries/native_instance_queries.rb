# frozen_string_literal: true

# These declarations are also loaded by qsql without Active Support.
# rubocop:disable-next Rails/SquishedSQLHeredocs
module NativeInstanceQueries
  extend Qsql::Queries

  Rules = many(<<~SQL)
    SELECT to_jsonb(r) AS attributes, COALESCE(t.translations, '[]'::jsonb) AS translations
    FROM rules r
    LEFT JOIN LATERAL (
      SELECT jsonb_agg(to_jsonb(rt) ORDER BY rt.language) AS translations
      FROM rule_translations rt
      WHERE rt.rule_id = r.id
    ) t ON true
    WHERE r.deleted_at IS NULL
    ORDER BY r.priority, r.id
  SQL

  # TermsOfService.current uses the first live terms or, failing that, the
  # first upcoming terms. The instance serializer needs only its presence.
  TermsPresent = value(<<~SQL)
    SELECT EXISTS (
      SELECT 1 FROM terms_of_services
      WHERE published_at IS NOT NULL
        AND (effective_date IS NULL OR effective_date < now() OR effective_date > now())
    )
  SQL

  Settings = many(<<~SQL)
    SELECT var, value FROM settings WHERE var = ANY(:names::text[])
  SQL

  Uploads = many(<<~SQL)
    SELECT u.var, to_jsonb(u) AS attributes FROM site_uploads u WHERE u.var = ANY(:names::text[])
  SQL

  Contact = one(<<~SQL)
    SELECT to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
                                                           'attribution_domains', a.attribution_domains::text) AS attributes,
           to_jsonb(s) AS stat_attributes
    FROM accounts a
    LEFT JOIN account_stats s ON s.account_id = a.id
    WHERE lower(a.username) = :username::text
      AND ((:domain::text IS NULL AND a.domain IS NULL) OR lower(a.domain) = :domain::text)
    ORDER BY a.id LIMIT 1
  SQL
end
