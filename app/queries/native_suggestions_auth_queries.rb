# frozen_string_literal: true

module NativeSuggestionsAuthQueries
  extend Qsql::Queries

  Owner = one <<~SQL
    SELECT to_jsonb(u) || jsonb_build_object('chosen_languages', u.chosen_languages::text,
                                           'otp_backup_codes', u.otp_backup_codes::text) AS attributes
    FROM users u WHERE u.id = :id
  SQL

  OwnerAccount = one <<~SQL
    SELECT to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
                                                           'attribution_domains', a.attribution_domains::text) AS attributes
    FROM accounts a WHERE a.id = :id
  SQL

  OwnerWebauthn = one <<~SQL
    SELECT EXISTS (SELECT 1 FROM webauthn_credentials WHERE user_id = :id) AS has_credentials
  SQL

  OwnerRole = one <<~SQL
    SELECT to_jsonb(r) AS attributes FROM user_roles r WHERE r.id = :id
  SQL
end
