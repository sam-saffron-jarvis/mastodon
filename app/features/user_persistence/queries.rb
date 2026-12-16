# frozen_string_literal: true

module UserPersistence
  module Queries
    extend Qsql::Queries

    InsertColumns = %w(
      account_id age_verified_at approved chosen_languages confirmation_sent_at
      confirmation_token confirmed_at consumed_timestep created_at created_by_application_id
      current_sign_in_at disabled email encrypted_password invite_id last_emailed_at
      last_sign_in_at locale otp_backup_codes otp_required_for_login otp_secret
      require_tos_interstitial reset_password_sent_at reset_password_token role_id settings
      sign_in_count sign_in_token sign_in_token_sent_at sign_up_ip time_zone
      unconfirmed_email updated_at webauthn_id
    ).freeze

    InsertValues = InsertColumns.map do |column|
      case column
      when 'chosen_languages', 'otp_backup_codes' then ":#{column}::varchar[]"
      else ":#{column}"
      end
    end.join(', ')

    Insert = one <<~SQL
      INSERT INTO users (#{InsertColumns.join(', ')})
      VALUES (#{InsertValues})
      RETURNING id, created_at, updated_at
    SQL

    InsertWithId = one <<~SQL
      INSERT INTO users (id, #{InsertColumns.join(', ')})
      VALUES (:id, #{InsertValues})
      RETURNING id, created_at, updated_at
    SQL

    UpdateAssignments = (InsertColumns - ['created_at']).map do |column|
      bind = case column
             when 'chosen_languages', 'otp_backup_codes' then ":#{column}::varchar[]"
             when 'sign_up_ip' then ':sign_up_ip::text::inet'
             else ":#{column}"
             end
      "#{column} = CASE WHEN '#{column}' = ANY(:changed::text[]) THEN #{bind} ELSE #{column} END"
    end.join(', ').freeze

    # Arbitrary profile changes must not restore stale roles, password hashes,
    # approval status or previously consumed OTP state from the hydrated row.
    Update = one <<~SQL
      UPDATE users SET #{UpdateAssignments}
      WHERE id = :id AND (:expected_reset_token::text IS NULL OR reset_password_token = :expected_reset_token)
      RETURNING id, updated_at
    SQL
  end
end
