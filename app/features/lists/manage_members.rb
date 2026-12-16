# frozen_string_literal: true

module Lists::ManageMembers
  module_function

  def add!(list, accounts)
    return if accounts.empty?

    list.add_members!(accounts)
    MergeWorker.push_bulk(active_member_ids(list.id, accounts.map(&:id))) do |account_id|
      [account_id, list.id, 'list']
    end
  end

  def remove!(list, account_ids)
    account_ids = account_ids.filter_map { |id| Account.cast_id(id) }.uniq
    return if account_ids.empty?

    # Keep the feed enqueue before removal: a failed enqueue leaves the
    # memberships intact. Pending requests and self-members never unmerge.
    UnmergeWorker.push_bulk(active_member_ids(list.id, account_ids)) do |account_id|
      [account_id, list.id, 'list']
    end
    ListQueries.db do |db|
      ListQueries::DeleteMembershipsForListAccounts.call(db, list_id: list.id, account_ids:)
    end
  end

  def active_member_ids(list_id, account_ids)
    ListQueries.db do |db|
      ListQueries::ActiveMemberIdsForAccounts.call(db, list_id:, account_ids:)
    end
  end
  private_class_method :active_member_ids
end
