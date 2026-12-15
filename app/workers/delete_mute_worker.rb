# frozen_string_literal: true

class DeleteMuteWorker
  include Sidekiq::Worker

  def perform(mute_id)
    NativeMute.with_expired_mute(mute_id) { |mute| UnmuteService.new.call(mute.account, mute.target_account) }
  end
end
