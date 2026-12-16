# frozen_string_literal: true

module WebSettings
  module Queries
    extend Qsql::Queries

    Document = value 'SELECT data::text FROM web_settings WHERE user_id = :user_id'

    Replace = exec <<~SQL
      INSERT INTO web_settings (user_id, data, created_at, updated_at)
      VALUES (:user_id, CAST(:json AS json), :now, :now)
      ON CONFLICT (user_id) DO UPDATE
      SET data = EXCLUDED.data, updated_at = EXCLUDED.updated_at
      WHERE web_settings.data::text IS DISTINCT FROM EXCLUDED.data::text
    SQL
  end
end
