# frozen_string_literal: true

# == Schema Information
#
# Table name: account_summaries
#
#  language   :string
#  sensitive  :boolean          default(FALSE), not null
#  account_id :bigint(8)        not null, primary key
#
class AccountSummary < Data.define(:account_id, :language, :sensitive)
  # Accounts who haven't posted in this long won't be updated
  MAX_STATUS_AGE = 1.week

  UPSERT_LABEL = 'AccountSummaryQueries::Upsert'.freeze
  REFRESH_DELETE_LABEL = 'AccountSummaryQueries::RefreshDelete'.freeze
  REFRESH_UPSERT_LABEL = 'AccountSummaryQueries::RefreshUpsert'.freeze

  class << self
    def read
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
    end

    def write(label)
      if Mastodon::QsqlRuntime.ar_free?
        Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: [label]) { |db| yield db }
      else
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
      end
    end

    def for_account(account_id)
      id = Account.cast_id(account_id)
      return unless id

      row = read { |db| AccountSummaryQueries::Find.call(db, account_id: id) }
      from_row(row) if row
    end

    def localized(locale)
      read { |db| AccountSummaryQueries::Localized.call(db, locale: locale&.to_s) }.map { |row| from_row(row) }
    end

    def upsert(account_id:, language:, sensitive: false)
      row = write(UPSERT_LABEL) { |db| AccountSummaryQueries::Upsert.call(db, account_id:, language:, sensitive:) }
      from_row(row)
    end

    def refresh
      write(REFRESH_DELETE_LABEL) { |db| AccountSummaryQueries::RefreshDelete.call(db) }

      recent_only = !read { |db| AccountSummaryQueries::AnySummaries.call(db) }.nil?
      after_id = 0
      since = MAX_STATUS_AGE.ago

      loop do
        rows = read do |db|
          if recent_only
            AccountSummaryQueries::RefreshIds.variant(:after_id, :recent_only).call(
              db, after_id:, since:, limit: 1000
            )
          else
            AccountSummaryQueries::RefreshIds.variant(:after_id).call(db, after_id:, limit: 1000)
          end
        end
        break if rows.empty?

        ids = rows.map(&:id).map(&:to_i)
        write(REFRESH_UPSERT_LABEL) { |db| AccountSummaryQueries::RefreshUpsert.call(db, ids:) }
        after_id = ids.last
        break if ids.size < 1000
      end
    end

    private

    def from_row(row)
      new(row.account_id, row.language, row.sensitive)
    end
  end
end
