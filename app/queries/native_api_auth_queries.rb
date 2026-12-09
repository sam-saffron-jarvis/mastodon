# frozen_string_literal: true

module NativeApiAuthQueries
  extend Qsql::Queries

  # Share the token SELECT that stock caches and carry public application
  # metadata, but never preload policy data or the controller's later app
  # association from a throttle-time row.
  RequestToken = one <<~SQL
    SELECT to_jsonb(t) AS token_attributes,
           jsonb_build_object('id', app.id, 'name', app.name, 'website', app.website) AS application_attributes
    FROM oauth_access_tokens t
    LEFT JOIN oauth_applications app ON app.id = t.application_id
    WHERE t.token = :token
  SQL

  # Even a revoked or expired token retains its original throttle buckets.
  Discriminator = one <<~SQL
    SELECT id, resource_owner_id
    FROM oauth_access_tokens
    WHERE token = :token
  SQL

  # The pinned Doorkeeper model validates the unchanged token's uniqueness
  # even for a tracking-only save. Keep that check and update together.
  TrackLastUse = one <<~SQL
    UPDATE oauth_access_tokens AS target
    SET last_used_at = CASE WHEN :time_changed::boolean THEN :last_used_at ELSE target.last_used_at END,
        last_used_ip = CASE WHEN :ip_changed::boolean THEN :last_used_ip::text::inet ELSE target.last_used_ip END
    WHERE target.id = :id
      AND NOT EXISTS (SELECT 1 FROM oauth_access_tokens other WHERE other.token = :token AND other.id <> target.id)
    RETURNING target.id
  SQL

  # The status create controller has already obtained its ordinary Doorkeeper
  # token; only the owner lookup and its associations are read here.
  StatusCreateOwner = one <<~SQL
    SELECT to_jsonb(u) || jsonb_build_object('chosen_languages', u.chosen_languages::text,
                                           'otp_backup_codes', u.otp_backup_codes::text) AS user_attributes,
           to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
                                                           'attribution_domains', a.attribution_domains::text) AS account_attributes,
           to_jsonb(r) AS role_attributes,
           (SELECT jsonb_agg(to_jsonb(w)) FROM webauthn_credentials w WHERE w.user_id = u.id) AS webauthn_credentials
    FROM users u
    LEFT JOIN accounts a ON a.id = u.account_id
    LEFT JOIN user_roles r ON r.id = COALESCE(u.role_id, -99)
    WHERE u.id = :owner_id
  SQL

  FindApplication = one 'SELECT * FROM oauth_applications WHERE id = :id'

  FindEveryone = one <<~SQL
    SELECT * FROM user_roles WHERE id = :id
  SQL

  InsertEveryone = one <<~SQL
    INSERT INTO user_roles (id, permissions, position, created_at, updated_at)
    VALUES (:id, :permissions, :position, :now, :now)
    RETURNING *
  SQL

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
