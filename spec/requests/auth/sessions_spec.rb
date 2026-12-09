# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Auth Sessions' do
  describe 'POST /auth/sign_in' do
    around do |example|
      # Exercise the controller's handling of non-nested params without the throttle.
      enabled = MastodonRequestThrottle.enabled
      MastodonRequestThrottle.enabled = false
      example.run
    ensure
      MastodonRequestThrottle.enabled = enabled
    end

    it 'gracefully handles invalid nested params' do
      post user_session_path(user: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end
end
