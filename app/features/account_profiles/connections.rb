# frozen_string_literal: true

module AccountProfiles
  class Connections
    Page = Data.define(:accounts, :max_id, :since_id)

    def self.page(direction, account, viewer, limit:, max_id:, since_id:)
      query = { followers: Queries::Followers, following: Queries::Following }.fetch(direction)
      parts = []
      binds = { account_id: account.id, limit: }
      excluded = viewer.excluded_from_timeline_account_ids if viewer && viewer.id != account.id
      if excluded.present?
        parts << :exclude
        binds[:exclude] = excluded
      end
      if max_id.present?
        parts << :before
        binds[:max_id] = max_id.to_i
      end
      if since_id.present?
        parts << :after
        binds[:since_id] = since_id.to_i
      end

      rows = Account.read { |db| query.variant(*parts).call(db, **binds) }
      accounts = rows.map do |row|
        Account.instantiate(row.account_attributes).tap do |member|
          member.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
        end
      end
      Page.new(accounts, rows.last&.follow_id, rows.first&.follow_id)
    end
  end
end
