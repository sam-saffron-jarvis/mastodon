# frozen_string_literal: true

class AccountSuggestions::GlobalSource < AccountSuggestions::Source
  def get(account, limit: DEFAULT_LIMIT)
    excluded_ids = excluded_account_ids(account)
    excluded_domains = excluded_domains(account)
    rows = with_db do |db|
      AccountSuggestions::Queries::Global.call(
        db,
        account_id: account.id,
        excluded_ids: excluded_ids,
        excluded_domains: excluded_domains,
        locale: content_locale,
        limit: limit
      )
    end
    rows.map { |row| [row.id, row.reason] }
  end

  private

  def content_locale
    I18n.locale.to_s.split(/[_-]/).first
  end
end
