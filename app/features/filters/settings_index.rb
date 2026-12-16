# frozen_string_literal: true

module Filters::SettingsIndex
  KEYWORD_PREVIEW_LIMIT = 5

  def self.for_account(account_id)
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      Filters::Queries::SettingsSummaries.call(db, account_id:, preview_limit: KEYWORD_PREVIEW_LIMIT)
    end
  end
end
