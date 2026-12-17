# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SessionActivation do
  it_behaves_like 'BrowserDetection', false

  describe '.for_cookie' do
    it 'returns no activation for an absent or unknown cookie' do
      expect(described_class.for_cookie(nil)).to be_nil
      expect(described_class.for_cookie('unknown')).to be_nil
    end

    it 'looks up an existing activation by its cookie value' do
      activation = Fabricate(:session_activation)

      expect(described_class.for_cookie(activation.session_id)).to eq(activation)
    end
  end

  describe 'browser session activation' do
    let(:user) { Fabricate(:user) }

    before { allow(Rails.configuration.x).to receive(:max_session_activations).and_return(1) }

    it 'creates a browser credential and keeps only the newest activation for that user', :aggregate_failures do
      older = Fabricate(:session_activation, user:, updated_at: Time.current)
      other_user = Fabricate(:session_activation)

      session_id = BrowserSessions.activate(user.id, user_agent: 'Test browser', ip: '192.0.2.2')
      activation = described_class.for_cookie(session_id)

      expect(activation).to have_attributes(session_id:, user_id: user.id, user_agent: 'Test browser')
      expect(activation.access_token).to have_attributes(resource_owner_id: user.id, application_id: Doorkeeper::Application.web_app.id, scopes_string: 'read write follow')
      expect { older.reload }.to raise_error(ActiveRecord::RecordNotFound)
      expect(Doorkeeper::AccessToken.find_by(id: older.access_token_id)).to be_nil
      expect(other_user.reload).to be_persisted
    end

    it 'stores an empty user agent if the request has none' do
      session_id = BrowserSessions.activate(user.id, user_agent: nil, ip: nil)

      expect(described_class.for_cookie(session_id).user_agent).to eq('')
    end

    it 'rolls back issuance and pruning together without disconnecting the old session', :aggregate_failures do
      older = Fabricate(:session_activation, user:)
      redis = instance_double(Redis, publish: nil)
      allow(BrowserSessions).to receive(:redis).and_return(redis)
      session_id = nil

      ApplicationRecord.transaction(requires_new: true) do
        session_id = BrowserSessions.activate(user.id, user_agent: nil, ip: nil)
        expect(described_class.for_cookie(session_id)).to be_present
        expect(described_class.for_cookie(older.session_id)).to be_nil
        expect(redis).not_to have_received(:publish)
        raise ActiveRecord::Rollback
      end

      expect(described_class.for_cookie(session_id)).to be_nil
      expect(older.reload).to be_persisted
      expect(OAuthTokenCounts.active_for(user.id)).to eq(1)
      expect(redis).not_to have_received(:publish)
    end
  end

  describe 'revoking a browser cookie' do
    it 'ignores an absent cookie' do
      expect(BrowserSessions.revoke_cookie(nil)).to be_nil
    end

    it 'destroys the activation for an existing cookie' do
      activation = Fabricate(:session_activation)

      BrowserSessions.revoke_cookie(activation.session_id)

      expect { activation.reload }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe '.recent_for_user' do
    it 'returns only sessions owned by the user in descending activity order' do
      user = Fabricate(:user)
      earlier = Fabricate(:session_activation, user:, updated_at: 2.days.ago)
      recently_used = Fabricate(:session_activation, user:, updated_at: 1.day.ago)
      newer_creation = Fabricate(:session_activation, user:, updated_at: 3.days.ago)
      Fabricate(:session_activation, updated_at: Time.current)

      expect(described_class.recent_for_user(user.id)).to eq([recently_used, earlier, newer_creation])
    end
  end

  describe '.owned_for_cookie' do
    it 'does not accept a cookie belonging to another user', :aggregate_failures do
      activation = Fabricate(:session_activation)
      other_user = Fabricate(:user)

      expect(described_class.owned_for_cookie(activation.user_id, activation.session_id)).to eq(activation)
      expect(described_class.owned_for_cookie(other_user.id, activation.session_id)).to be_nil
      expect(described_class.owns_cookie?(other_user.id, activation.session_id)).to be false
    end
  end

  describe 'revoking an owned session' do
    it 'does not revoke an activation or token belonging to another user', :aggregate_failures do
      activation = Fabricate(:session_activation)
      other_user = Fabricate(:user)
      token = activation.access_token

      expect { BrowserSessions.revoke_owned!(other_user.id, activation.id.to_s) }
        .to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(described_class.for_cookie(activation.session_id)).to eq(activation)
      expect(Doorkeeper::AccessToken.find_by(id: token.id)).to eq(token)
    end
  end

  describe 'revoking other sessions' do
    it 'keeps the selected session and does not affect a different user', :aggregate_failures do
      current = Fabricate(:session_activation)
      previous = Fabricate(:session_activation, user: current.user)
      unrelated = Fabricate(:session_activation)

      BrowserSessions.revoke_others(current.user_id, current.session_id)

      expect(described_class.recent_for_user(current.user_id)).to eq([current])
      expect(described_class.for_cookie(previous.session_id)).to be_nil
      expect(Doorkeeper::AccessToken.find_by(id: previous.access_token_id)).to be_nil
      expect(described_class.for_cookie(unrelated.session_id)).to eq(unrelated)
    end
  end

  describe 'recording activity' do
    it 'refreshes the timestamp without writing a stale IP back to the session', :aggregate_failures do
      activation = Fabricate(:session_activation, ip: '192.0.2.2', updated_at: 2.days.ago)
      stale_activation = described_class.for_cookie(activation.session_id)

      BrowserSessions.observe_ip(activation, '192.0.2.3')
      BrowserSessions.record_activity(stale_activation)

      expect(activation.reload.updated_at).to be > 1.minute.ago
      expect(IPAddr.new(activation.ip).to_s).to eq('192.0.2.3')
    end

    it 'does not revive a session revoked after it was read', :aggregate_failures do
      activation = Fabricate(:session_activation)
      BrowserSessions.revoke_cookie(activation.session_id)

      expect(BrowserSessions.record_activity(activation)).to be false
      expect(BrowserSessions.observe_ip(activation, '192.0.2.3')).to be false
      expect(described_class.for_cookie(activation.session_id)).to be_nil
    end
  end
end
