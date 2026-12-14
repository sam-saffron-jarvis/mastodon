# frozen_string_literal: true

module Web
  module SettingQueries
    extend Qsql::Queries

    COLUMNS = 'id, user_id, data, created_at, updated_at'

    FindByUser = one <<~SQL
      SELECT #{COLUMNS}
      FROM web_settings
      WHERE user_id = :user_id
      LIMIT 1
    SQL

    Insert = one <<~SQL
      INSERT INTO web_settings (user_id, data, created_at, updated_at)
      VALUES (:user_id, CAST(:data AS json), :created_at, :updated_at)
      RETURNING #{COLUMNS}
    SQL

    Update = one <<~SQL
      UPDATE web_settings
      SET data = CAST(:data AS json), updated_at = :updated_at
      WHERE id = :id
      RETURNING #{COLUMNS}
    SQL

    DeleteByUser = exec 'DELETE FROM web_settings WHERE user_id = :user_id'
  end
end
