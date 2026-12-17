# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'email confirmation flow when captcha is enabled' do
  let(:user)        { Fabricate(:user, confirmed_at: nil, confirmation_token: 'foobar', created_by_application: client_app) }
  let(:client_app)  { nil }
  let(:captcha_verified) { true }
  let(:confirmation_path) { user_confirmation_path(confirmation_token: user.confirmation_token, redirect_to_app: true) }

  before do
    allow(Auth::ConfirmationsController).to receive(:new).and_return(stubbed_controller)
  end

  context 'when the user signed up through an app' do
    let(:client_app) { Fabricate(:application) }

    it 'confirms once and offers the originating app’s callback when the browser reloads' do
      visit confirmation_path

      # It presents the user with a captcha form
      expect(page).to have_title(I18n.t('auth.captcha_confirmation.title'))

      # It redirects to app and confirms user
      expect { click_on I18n.t('challenge.confirm') }
        .to change { user.reload.confirmed? }.from(false).to(true)

      expect(page).to have_current_path(/\A#{client_app.confirmation_redirect_uri}/, url: true)

      # Replay the same link, as a browser may do after trying the app callback.
      expect { visit confirmation_path }.to not_change { BootstrapTimelineWorker.jobs.size }
      expect(user.reload).to be_confirmed

      # It presents a page with a link to the app callback
      expect(page)
        .to have_text(I18n.t('auth.confirmations.registration_complete', domain: local_domain_uri.host))
        .and have_link(I18n.t('auth.confirmations.clicking_this_link'), href: client_app.confirmation_redirect_uri)

      visit edit_user_registration_path
      expect(page).to have_current_path(new_user_session_path)
    end
  end

  context 'when captcha verification fails' do
    let(:captcha_verified) { false }

    it 'keeps the pending registration unconfirmed' do
      visit confirmation_path
      expect { click_on I18n.t('challenge.confirm') }
        .to not_change { user.reload.confirmed_at }
        .and not_change { BootstrapTimelineWorker.jobs.size }
      expect(page).to have_title(I18n.t('auth.captcha_confirmation.title'))
    end
  end

  private

  def stubbed_controller
    Auth::ConfirmationsController.new.tap do |controller|
      allow(controller).to receive_messages(captcha_enabled?: true, verify_hcaptcha: captcha_verified, render_captcha: nil)
    end
  end
end
