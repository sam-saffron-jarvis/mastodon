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
    ids = @accounts.map(&:id)
    loaded = ids.empty? ? [] : NativeFamiliarFollowers.load(ids, @current_account_id)
    by_id = loaded.is_a?(Array) ? loaded.index_by(&:id) : {}
    @accounts.map do |account|
      result = by_id[account.id]
      if account.hide_collections? || result.nil?
        Result.new(id: account.id, accounts: [])
      else
        result
      end
    end
  end
end
