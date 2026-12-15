# frozen_string_literal: true

class FamiliarFollowersPresenter
  class Result < ActiveModelSerializers::Model
    attributes :id, :accounts
  end

  def initialize(ids, current_account_id)
    @ids = ids
    @current_account_id = current_account_id
  end

  def accounts
    queries = Relationships::Reads::Queries
    targets, groups = Account.read do |db|
      targets = queries::FamiliarFollowerTargets.call(db, ids: @ids)
      visible_ids = targets.reject(&:hide_collections).map(&:id)
      [targets, queries::FamiliarFollowers.call(db, ids: visible_ids, viewer_id: @current_account_id)]
    end

    targets.map do |target|
      followers = groups.fetch(target.id, []).map do |row|
        Account.instantiate(row.account_attributes).tap do |follower|
          follower.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
        end
      end
      Result.new(id: target.id, accounts: followers)
    end
  end
end
