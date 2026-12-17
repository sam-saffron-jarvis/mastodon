# frozen_string_literal: true

module AccountProfiles
  class Directory
    def initialize(viewer, local:, order:)
      @viewer = viewer
      @local = local
      @order = order
    end

    def page(limit:, offset:)
      parts = []
      binds = { limit:, offset: }
      parts << :local if @local
      case @order
      when 'new' then parts << :new
      when 'active', nil then parts << :active
      end
      add_exclusions(parts, binds) if @viewer

      rows = Account.read { |db| Queries::DirectoryPage.variant(*parts).call(db, **binds) }
      rows.map do |row|
        Account.instantiate(row.account_attributes).tap do |account|
          account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
        end
      end
    end

    private

    def add_exclusions(parts, binds)
      excluded_accounts = @viewer.excluded_from_timeline_account_ids
      if excluded_accounts.any?
        parts << :excluded_accounts
        binds[:excluded_account_ids] = excluded_accounts
      end

      return if @local

      excluded_domains = @viewer.excluded_from_timeline_domains
      if excluded_domains.any?
        parts << :excluded_domains
        binds[:excluded_domains] = excluded_domains
      end
    end
  end
end
