# frozen_string_literal: true

class REST::MutedAccountSerializer < REST::AccountSerializer
  attribute :mute_expires_at

  def mute_expires_at
    return instance_options[:mute_expires_at][object.id] if instance_options.key?(:mute_expires_at)

    NativeMute.live_expires_at(current_user.account.id, object.id)
  end
end
