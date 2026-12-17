# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Settings Preferences Appearance' do
  describe 'PUT /settings/preferences/appearance' do
    let(:user) { Fabricate(:user, settings: { display_own_posts: false, default_privacy: 'unlisted' }) }

    before { sign_in user }

    it 'saves the submitted appearance setting without changing posting defaults', :aggregate_failures do
      MultiMergeIntoOwnHomeWorker.clear

      put settings_preferences_appearance_path(user: { settings_attributes: { 'web.reduce_motion' => '1' } })

      expect(response).to redirect_to(settings_preferences_appearance_path)
      expect(user.reload.settings.as_json).to include('web.reduce_motion': true, display_own_posts: false, default_privacy: 'unlisted')
      expect(MultiMergeIntoOwnHomeWorker).not_to have_enqueued_sidekiq_job
    end

    it 'gracefully handles invalid nested params' do
      put settings_preferences_appearance_path(user: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end

  describe 'PUT /settings/preferences/posting_defaults' do
    it 'can change locale without a posting-default payload', :aggregate_failures do
      user = Fabricate(:user, settings: { default_privacy: 'unlisted' })
      sign_in user

      put settings_preferences_posting_defaults_path(user: { locale: 'fr' })

      expect(response).to redirect_to(settings_preferences_posting_defaults_path)
      expect(user.reload.locale).to eq('fr')
      expect(user.settings.as_json).to eq(default_privacy: 'unlisted')
    end
  end
end
