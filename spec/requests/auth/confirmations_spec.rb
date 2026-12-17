# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Auth Confirmation' do
  describe 'GET /auth/confirmation/new' do
    it 'returns http success' do
      get new_user_confirmation_path

      expect(response)
        .to have_http_status(200)
    end
  end

  describe 'GET /auth/confirmation' do
    it 'accepts a previously digested confirmation token for the intended account', :aggregate_failures do
      user = Fabricate(:user, confirmed_at: nil)
      other = Fabricate(:user, confirmed_at: nil)
      token = 'legacy-confirmation-link'
      user.update_column(:confirmation_token, Devise.token_generator.digest(User, :confirmation_token, token))

      get user_confirmation_path(confirmation_token: token)

      expect(response).to redirect_to(new_user_session_path)
      expect(user.reload).to be_confirmed
      expect(other.reload).not_to be_confirmed
    end

    it 'leaves unconfirmed users unchanged when the token is missing or invalid' do
      user = Fabricate(:user, confirmation_token: 'expected-token', confirmed_at: nil)

      [nil, 'invalid-token'].each do |token|
        expect { get user_confirmation_path(confirmation_token: token) }
          .to not_change { user.reload.confirmed_at }
          .and not_change { BootstrapTimelineWorker.jobs.size }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t('auth.resend_confirmation'))
      end
    end

    it 'rotates the token for a new email and rejects the original confirmation link' do
      user = Fabricate(:user, confirmation_token: 'original-token', confirmed_at: nil)
      get user_confirmation_path(confirmation_token: user.confirmation_token)
      expect(response).to redirect_to(new_user_session_path)
      expect(user.reload).to be_confirmed
      old_email = user.email

      user.update!(email: 'changed@example.com')
      rotated_token = user.reload.confirmation_token
      expect(rotated_token).to be_present.and not_eq('original-token')
      expect(user.unconfirmed_email).to eq('changed@example.com')

      expect { get user_confirmation_path(confirmation_token: 'original-token') }
        .to not_change { user.reload.email }.from(old_email)
        .and not_change { user.reload.unconfirmed_email }.from('changed@example.com')
        .and not_change { BootstrapTimelineWorker.jobs.size }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t('auth.resend_confirmation'))

      expect { get user_confirmation_path(confirmation_token: rotated_token) }
        .to change { user.reload.email }.from(old_email).to('changed@example.com')
        .and not_change { BootstrapTimelineWorker.jobs.size }
      expect(response).to redirect_to(new_user_session_path)
      expect(user.reload.unconfirmed_email).to be_nil
    end
    context 'when user is unconfirmed' do
      let!(:user) { Fabricate(:user, confirmation_token: 'foobar', confirmed_at: nil) }

      it 'redirects to login and queues worker' do
        get user_confirmation_path(confirmation_token: 'foobar')

        expect(response)
          .to redirect_to(new_user_session_path)
        expect(BootstrapTimelineWorker)
          .to have_enqueued_sidekiq_job(user.account_id)
      end
    end

    context 'when user is unconfirmed and unapproved' do
      let!(:user) { Fabricate(:user, confirmation_token: 'foobar', confirmed_at: nil, approved: false) }

      it 'redirects to login and confirms user' do
        expect { get user_confirmation_path(confirmation_token: 'foobar') }
          .to change { user.reload.confirmed_at }.to(be_present)

        expect(response)
          .to redirect_to(new_user_session_path)
      end
    end

    context 'when user is already confirmed' do
      let!(:user) { Fabricate(:user) }

      before { sign_in(user) }

      it 'redirects to root path' do
        get user_confirmation_path(confirmation_token: 'foobar')

        expect(response)
          .to redirect_to(root_path)
      end
    end

    context 'when user is already confirmed but unapproved' do
      let!(:user) { Fabricate(:user, approved: false) }

      before do
        user.approved = false
        user.save!
        sign_in(user, scope: :user)
      end

      it 'redirects to settings' do
        get user_confirmation_path(confirmation_token: 'foobar')

        expect(response)
          .to redirect_to(edit_user_registration_path)
      end
    end

    context 'when user is updating email' do
      let!(:user) { Fabricate(:user, confirmation_token: 'foobar', unconfirmed_email: 'new-email@example.com') }

      it 'redirects to login, confirms email, does not queue worker' do
        expect { get user_confirmation_path(confirmation_token: 'foobar') }
          .to change { user.reload.unconfirmed_email }.to(be_nil)

        expect(response)
          .to redirect_to(new_user_session_path)
        expect(BootstrapTimelineWorker)
          .to_not have_enqueued_sidekiq_job
      end
    end
  end
end
