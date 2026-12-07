# frozen_string_literal: true

class UnfavouriteWorker
  include Sidekiq::Worker

  def perform(account_id, status_id)
    if NativeFavourite.worker_enabled? && [account_id, status_id].all? { |id| NativeFavourite.valid_id?(id) }
      return true if NativeFavourite.new(account_id, status_id).delete
    end

    UnfavouriteService.new.call(Account.find(account_id), Status.find(status_id))
  rescue ActiveRecord::RecordNotFound
    true
  end
end
