# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Settings Privacy' do
  describe 'GET /settings/privacy' do
    before { sign_in Fabricate(:user) }

    it 'links to relay preferences only when an accepted opt-in relay is available', :aggregate_failures do
      Fabricate(:relay, state: :accepted)
      opt_in = Fabricate(:relay, state: :pending, requires_opt_in: true)

      get settings_privacy_path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(%(href="#{settings_relay_preferences_path}"))

      opt_in.update!(state: :accepted)
      get settings_privacy_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(href="#{settings_relay_preferences_path}"))
    end
  end

  describe 'PUT /settings/privacy' do
    before { sign_in Fabricate(:user) }

    it 'gracefully handles invalid nested params' do
      put settings_privacy_path(account: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end
end
