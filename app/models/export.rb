# frozen_string_literal: true

class Export
  attr_reader :account

  def initialize(account)
    @account = account
  end

  def to_bookmarks_csv
    CSV.generate do |csv|
      BookmarkRepository.each_export_status(account.id) do |status|
        csv << [ActivityPub::TagManager.instance.uri_for(status)]
      end
    end
  end

  def to_blocked_accounts_csv
    to_csv account.blocking.select(:username, :domain)
  end

  def to_muted_accounts_csv
    CSV.generate(headers: ['Account address', 'Hide notifications'], write_headers: true) do |csv|
      NativeMute.exported_targets(account.id).each do |target_account, hide_notifications|
        csv << [acct(target_account), hide_notifications]
      end
    end
  end

  def to_following_accounts_csv
    CSV.generate(headers: ['Account address', 'Show boosts', 'Notify on new posts', 'Languages'], write_headers: true) do |csv|
      follows = Follow.read { |db| Relationships::Follows::Queries::Export.call(db, account_id: account.id) }
      follows.each do |follow|
        address = "#{follow.username}@#{follow.domain || Rails.configuration.x.local_domain}"
        csv << [address, follow.show_reblogs, follow.notify, Follow::ArrayType.new.cast(follow.languages)&.join(', ')]
      end
    end
  end

  def to_lists_csv
    CSV.generate do |csv|
      Lists::List.owned(account.id).each do |list|
        Account.where(id: list.member_account_ids).select(:username, :domain).each do |member|
          csv << [list.title, acct(member)]
        end
      end
    end
  end

  def to_blocked_domains_csv
    CSV.generate do |csv|
      AccountDomainBlock.domains_for_account(account.id).each do |domain|
        csv << [domain]
      end
    end
  end

  def to_custom_filters_json
    data_collection = { custom_filters: [] }
    repository = FilterRepository.new(account)
    filters = repository.categories(ordered: true)
    repository.attach_statuses(filters.flat_map(&:statuses))
    filters.each do |filter|
      keywords_attributes = filter.keywords.map { |k| { keyword: k.keyword, whole_word: k.whole_word } }

      data_collection[:custom_filters] << {
        title: filter.title,
        expires_at: filter.expires_at,
        context: filter.context,
        action: filter.action,
        keywords_attributes: keywords_attributes,
        statuses: filter.statuses.map { |s| ActivityPub::TagManager.instance.uri_for(s.status) },
      }
    end
    JSON.generate(data_collection)
  end

  private

  def to_csv(accounts)
    CSV.generate do |csv|
      accounts.each do |account|
        csv << [acct(account)]
      end
    end
  end

  def acct(account)
    account.local? ? account.local_username_and_domain : account.acct
  end
end
