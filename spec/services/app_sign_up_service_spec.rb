# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AppSignUpService do
  subject { described_class.new }

  let(:app) { Fabricate(:application, scopes: 'read write') }
  let(:good_params) { { username: 'alice', password: '12345678', email: 'good@email.com', agreement: true } }
  let(:remote_ip) { IPAddr.new('198.0.2.1') }

  describe 'standalone registration', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'persists the draft account, user, reason and token through the same source', :aggregate_failures do
      app
      token = with_standalone_writer do
        subject.call(app, remote_ip, good_params.merge(reason: 'Standalone registration'))
      end

      user = User.find(token.resource_owner_id)
      expect(user.account.username).to eq(good_params[:username])
      expect(user.invite_request.text).to eq('Standalone registration')
      expect(Doorkeeper::AccessToken.find(token.id).application_id).to eq(app.id)
    end
  end

  describe '#call' do
    let(:params) { good_params }

    shared_examples 'successful registration' do
      it 'creates an unconfirmed user with access token and the app\'s scope', :aggregate_failures do
        access_token = subject.call(app, remote_ip, params)
        expect(access_token).to_not be_nil
        expect(access_token.scopes.to_s).to eq 'read write'

        user = User.find_by(id: access_token.resource_owner_id)
        expect(user).to_not be_nil
        expect(user.confirmed?).to be false

        expect(user.account).to_not be_nil
        expect(user.invite_request).to be_nil
      end
    end

    context 'when the email address requires approval' do
      before do
        Setting.registrations_mode = 'open'
        Fabricate(:email_domain_block, allow_with_approval: true, domain: 'email.com')
      end

      it 'creates an unapproved user', :aggregate_failures do
        access_token = subject.call(app, remote_ip, params)
        expect(access_token).to_not be_nil
        expect(access_token.scopes.to_s).to eq 'read write'

        user = User.find_by(id: access_token.resource_owner_id)
        expect(user).to_not be_nil
        expect(user.confirmed?).to be false
        expect(user.approved?).to be false

        expect(user.account).to_not be_nil
        expect(user.invite_request).to be_nil
      end
    end

    context 'when the email address requires approval through MX records' do
      before do
        Setting.registrations_mode = 'open'
        Fabricate(:email_domain_block, allow_with_approval: true, domain: 'smtp.email.com')
        allow(User).to receive(:skip_mx_check?).and_return(false)
        configure_mx(domain: 'email.com', exchange: 'smtp.email.com')
      end

      it 'creates an unapproved user', :aggregate_failures do
        access_token = subject.call(app, remote_ip, params)
        expect(access_token).to_not be_nil
        expect(access_token.scopes.to_s).to eq 'read write'

        user = User.find_by(id: access_token.resource_owner_id)
        expect(user).to_not be_nil
        expect(user.confirmed?).to be false
        expect(user.approved?).to be false

        expect(user.account).to_not be_nil
        expect(user.invite_request).to be_nil
      end
    end

    context 'when registrations are closed' do
      before do
        Setting.registrations_mode = 'none'
      end

      it 'raises an error', :aggregate_failures do
        expect { subject.call(app, remote_ip, good_params) }.to raise_error Mastodon::NotPermittedError
      end

      context 'when using a valid invite' do
        let(:params) { good_params.merge({ invite_code: invite.code }) }
        let(:invite) { Fabricate(:invite) }

        before do
          invite.user.approve!
        end

        it_behaves_like 'successful registration'
      end

      context 'when using an invalid invite' do
        let(:params) { good_params.merge({ invite_code: invite.code }) }
        let(:invite) { Fabricate(:invite, uses: 1, max_uses: 1) }

        it 'raises an error', :aggregate_failures do
          expect { subject.call(app, remote_ip, params) }.to raise_error Mastodon::NotPermittedError
        end
      end
    end

    it 'raises an error when params are missing' do
      expect { subject.call(app, remote_ip, {}) }.to raise_error ActiveRecord::RecordInvalid
    end

    it_behaves_like 'successful registration'

    context 'when given an invite request text' do
      it 'creates an account with invite request text' do
        access_token = subject.call(app, remote_ip, good_params.merge(reason: 'Foo bar'))
        expect(access_token).to_not be_nil
        user = User.find_by(id: access_token.resource_owner_id)
        expect(user).to_not be_nil
        expect(user.invite_request&.text).to eq 'Foo bar'
      end
    end

    it 'validates the registration reason before writing the user or account', :aggregate_failures do
      reason = 'x' * (UserInviteRequest::TEXT_SIZE_LIMIT + 1)

      expect { subject.call(app, remote_ip, good_params.merge(reason:)) }
        .to raise_error(Mastodon::Persistence::RecordInvalid) { |error| expect(error.record.errors[:'invite_request.text']).to be_present }
      expect(User.find_by(email: good_params[:email])).to be_nil
      expect(Account.find_local(good_params[:username])).to be_nil
    end

    it 'rolls back the related account, user and reason on a write failure', :aggregate_failures do
      user_id = nil
      allow(UserInviteRequestQueries::Insert).to receive(:call).and_wrap_original do |query, db, **binds|
        user_id = binds.fetch(:user_id)
        query.call(db, **binds)
        raise IOError, 'registration reason write interrupted'
      end

      expect { subject.call(app, remote_ip, good_params.merge(reason: 'A registration reason')) }
        .to raise_error(IOError, 'registration reason write interrupted')
      expect(user_id).to be_present
      expect(UserInviteRequest.for_user(user_id)).to be_nil
      expect(User.find_by(email: good_params[:email])).to be_nil
      expect(Account.find_local(good_params[:username])).to be_nil
    end
  end
end
