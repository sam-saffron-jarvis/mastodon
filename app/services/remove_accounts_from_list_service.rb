# frozen_string_literal: true

class RemoveAccountsFromListService < BaseService
  def call(list, accounts)
    @list = list
    @accounts = accounts

    return if @accounts.empty?

    unmerge_from_list!
    update_list!
  end

  private

  def update_list!
    account_ids = @accounts.map(&:id)
    ListQueries.db do |db|
      ListQueries::DeleteMembershipsForListAccounts.call(db, list_id: @list.id, account_ids:)
    end
  end

  def unmerge_from_list!
    UnmergeWorker.push_bulk(unmerge_account_ids) do |account_id|
      [account_id, @list.id, 'list']
    end
  end

  def unmerge_account_ids
    account_ids = @accounts.map(&:id)
    ListQueries.db do |db|
      ListQueries::ActiveMemberIdsForAccounts.call(db, list_id: @list.id, account_ids:)
    end
  end
end
