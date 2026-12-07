# frozen_string_literal: true

module NativeApiAuthQueries
  extend Qsql::Queries

  # Do not filter revoked/expired tokens or scopes here. The stock callbacks
  # still need the row, including for last-use tracking before authorization.
  Lookup = one(<<~SQL)
    SELECT to_jsonb(t) AS token_attributes,
           to_jsonb(u) || jsonb_build_object('chosen_languages', u.chosen_languages::text,
                                           'otp_backup_codes', u.otp_backup_codes::text) AS user_attributes,
           to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
                                                           'attribution_domains', a.attribution_domains::text) AS account_attributes,
           to_jsonb(r) AS role_attributes,
           to_jsonb(app) AS application_attributes,
           (SELECT jsonb_agg(to_jsonb(w)) FROM webauthn_credentials w WHERE w.user_id = u.id) AS webauthn_credentials
    FROM oauth_access_tokens t
    LEFT JOIN users u ON u.id = t.resource_owner_id
    LEFT JOIN accounts a ON a.id = u.account_id
    LEFT JOIN user_roles r ON r.id = COALESCE(u.role_id, -99) AND u.id IS NOT NULL
    LEFT JOIN oauth_applications app ON app.id = t.application_id AND :load_application::boolean
    WHERE t.token = :token
  SQL
end
