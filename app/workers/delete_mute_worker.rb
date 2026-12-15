# frozen_string_literal: true

class DeleteMuteWorker
  include Sidekiq::Worker

  def perform(mute_id)
    UnmuteService.new.expire(mute_id)
  end
end
