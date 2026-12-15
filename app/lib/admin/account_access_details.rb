# frozen_string_literal: true

module Admin::AccountAccessDetails
  module_function

  # Load only the accounts on the authorized page. An absent owner or reason
  # is also loaded data, so rendering does not repeat null lookups per row.
  def load(accounts)
    return if accounts.empty?

    account_ids = accounts.map(&:id)
    rows = User.read { |db| UserQueries::AdminAccountAccessDetails.call(db, account_ids:) }.index_by(&:account_id)
    owners = rows.transform_values { |row| User.instantiate(row.user_attributes) }
    history = UserIp.for_users(owners.values.compact.map(&:id)).group_by(&:user_id)
    accounts.each do |account|
      row = rows.fetch(account.id)
      owner = owners.fetch(account.id)
      account.preload_user(owner)
      next unless owner

      owner.preload_account(account)
      owner.preload_association(:invite_request, UserInviteRequest.instantiate(row.request_attributes))
      owner.preload_association(:ips, history.fetch(owner.id, []))
    end
  end
end
