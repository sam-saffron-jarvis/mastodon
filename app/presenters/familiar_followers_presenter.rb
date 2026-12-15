# frozen_string_literal: true

class FamiliarFollowersPresenter
  class Result < ActiveModelSerializers::Model
    attributes :id, :accounts
  end

  def initialize(accounts, current_account_id)
    @accounts           = accounts
    @current_account_id = current_account_id
  end

  def accounts
    visible_target_ids = @accounts.reject(&:hide_collections?).map(&:id)
    groups = if visible_target_ids.empty?
               {}
             else
               Account.read do |db|
                 AccountQueries::FamiliarFollowers.call(db, visible_target_ids:, viewer_id: @current_account_id)
               end.group_by(&:target_account_id)
             end

    @accounts.map do |account|
      followers = groups.fetch(account.id, []).map do |row|
        Account.instantiate(row.account_attributes).tap do |follower|
          follower.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
        end
      end
      Result.new(id: account.id, accounts: followers)
    end
  end
end
