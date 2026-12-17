# frozen_string_literal: true

class AccountSuggestions::SettingSource < AccountSuggestions::Source
  def get(account, limit: DEFAULT_LIMIT)
    return [] unless setting_enabled?

    handles = usernames_and_domains
    return [] if handles.empty?

    usernames, domains = handles.transpose
    excluded_ids = excluded_account_ids(account)
    excluded_domains = excluded_domains(account)
    ids = with_db do |db|
      AccountSuggestions::Queries::Featured.call(
        db,
        account_id: account.id,
        usernames: usernames,
        domains: domains,
        excluded_ids: excluded_ids,
        excluded_domains: excluded_domains,
        limit: limit
      )
    end
    ids.map { |id| [id, key] }
  end

  private

  def key
    :featured
  end

  def usernames_and_domains
    @usernames_and_domains ||= setting_to_usernames_and_domains
  end

  def setting_enabled?
    setting.present?
  end

  def setting_to_usernames_and_domains
    setting.to_s.split(',').filter_map do |str|
      username, domain = str.strip.gsub(/\A@/, '').split('@', 2)
      domain           = nil if TagManager.instance.local_domain?(domain)

      next if username.blank?

      [username.downcase, domain&.downcase]
    end
  end

  def setting
    Setting.bootstrap_timeline_accounts
  end
end
