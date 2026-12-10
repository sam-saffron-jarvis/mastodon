# frozen_string_literal: true

module NativeQuoteRenderQueries
  extend Qsql::Queries

  # Each query corresponds to a separate REST field. Force libpq text format
  # so the shared Rails lease can create its normal result/cache entry. Do not
  # use row_to_json here: it changes raw array, timestamp and other values.
  fragment :text_result, 'NULL::jsonb AS qsql_text_result'

  StatusStat = tuples 'SELECT status_stats.*, {text_result} FROM status_stats WHERE status_id = :id LIMIT 1'
  AccountStat = tuples 'SELECT account_stats.*, {text_result} FROM account_stats WHERE account_id = :id LIMIT 1'
  User = tuples <<~SQL
    SELECT users.id, users.account_id, users.age_verified_at, users.approved, users.chosen_languages,
           users.confirmation_sent_at, users.confirmation_token, users.confirmed_at, users.consumed_timestep,
           users.created_at, users.created_by_application_id, users.current_sign_in_at, users.disabled, users.email,
           users.encrypted_password, users.invite_id, users.last_emailed_at, users.last_sign_in_at, users.locale,
           users.otp_backup_codes, users.otp_required_for_login, users.otp_secret, users.require_tos_interstitial,
           users.reset_password_sent_at, users.reset_password_token, users.role_id, users.settings, users.sign_in_count,
           users.sign_in_token, users.sign_in_token_sent_at, users.sign_up_ip, users.time_zone, users.unconfirmed_email,
           users.updated_at, users.webauthn_id, {text_result}
    FROM users WHERE account_id = :id LIMIT 1
  SQL
  Application = tuples 'SELECT oauth_applications.*, {text_result} FROM oauth_applications WHERE id = :id LIMIT 1'
  Conversation = tuples 'SELECT conversations.*, {text_result} FROM conversations WHERE id = :id LIMIT 1'

  Mentions = tuples 'SELECT mentions.*, {text_result} FROM mentions WHERE status_id = :id AND NOT silent'
  Media = tuples 'SELECT media_attachments.*, {text_result} FROM media_attachments WHERE status_id = :id'
  TaggedObjects = tuples <<~SQL
    SELECT tagged_objects.id, tagged_objects.ap_type, tagged_objects.created_at,
           tagged_objects.object_id AS qsql_object_id, tagged_objects.object_type,
           tagged_objects.status_id, tagged_objects.updated_at, tagged_objects.uri, {text_result}
    FROM tagged_objects WHERE status_id = :id
  SQL
  Card = tuples 'SELECT preview_cards_statuses.*, {text_result} FROM preview_cards_statuses WHERE status_id = :id LIMIT 1'
  Quote = tuples 'SELECT quotes.*, {text_result} FROM quotes WHERE status_id = :id LIMIT 1'

  Tags = tuples <<~SQL
    SELECT tags.*, {text_result} FROM tags
    INNER JOIN statuses_tags ON tags.id = statuses_tags.tag_id
    WHERE statuses_tags.status_id = :id
  SQL
  EveryoneRole = tuples 'SELECT user_roles.*, {text_result} FROM user_roles WHERE id = :id LIMIT 1'
  DomainBlock = value 'SELECT EXISTS (SELECT 1 FROM account_domain_blocks WHERE account_id = :account_id AND domain IS NULL)'
end
