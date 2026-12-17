# frozen_string_literal: true

class FamiliarFollowersPresenter
  class Result < ActiveModelSerializers::Model
    attributes :id, :accounts
  end

  def self.for_ids(ids, current_account_id)
    targets = Account.read { |db| Relationships::Reads::Queries::FamiliarFollowerTargets.call(db, ids:) }
    new(targets, current_account_id)
  end

  def initialize(targets, current_account_id)
    @targets = targets
    @current_account_id = current_account_id
  end

  def accounts
    queries = Relationships::Reads::Queries
    visible_ids = @targets.reject(&:hide_collections).map(&:id)
    groups = if visible_ids.empty?
               {}
             else
               Account.read { |db| queries::FamiliarFollowers.call(db, ids: visible_ids, viewer_id: @current_account_id) }
             end

    @targets.map do |target|
      followers = groups.fetch(target.id, []).map do |row|
        Account.instantiate(row.account_attributes).tap do |follower|
          follower.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
        end
      end
      Result.new(id: target.id, accounts: followers)
    end
  end
end
