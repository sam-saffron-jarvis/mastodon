# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SessionActivation do
  it_behaves_like 'BrowserDetection'

  describe '.active?' do
    subject { described_class.active?(id) }

    context 'when id is absent' do
      let(:id) { nil }

      it 'returns nil' do
        expect(subject).to be_nil
      end
    end

    context 'when id is present' do
      let(:id) { '1' }
      let!(:session_activation) { Fabricate(:session_activation, session_id: id) }

      context 'when id exists as session_id' do
        it 'returns true' do
          expect(subject).to be true
        end
      end

      context 'when id does not exist as session_id' do
        before do
          session_activation.update!(session_id: '2')
        end

        it 'returns false' do
          expect(subject).to be false
        end
      end
    end
  end

  describe '.activate' do
    let(:user) { Fabricate :user }
    let!(:session_activation) { Fabricate :session_activation, user: }

    around do |example|
      original = Rails.configuration.x.max_session_activations
      Rails.configuration.x.max_session_activations = 1
      example.run
      Rails.configuration.x.max_session_activations = original
    end

    it 'creates a new activation and purges older ones' do
      result = described_class.activate(user: user, session_id: '123')

      expect(result)
        .to be_a(described_class)
        .and have_attributes(session_id: '123', user:)
      expect { session_activation.reload }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe '.deactivate' do
    context 'when id is absent' do
      let(:id) { nil }

      it 'returns nil' do
        expect(described_class.deactivate(id)).to be_nil
      end
    end

    context 'when id exists' do
      let!(:session_activation) { Fabricate(:session_activation) }

      it 'destroys the record' do
        described_class.deactivate(session_activation.session_id)

        expect { session_activation.reload }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end

  describe '.purge_old' do
    around do |example|
      before = Rails.configuration.x.max_session_activations
      Rails.configuration.x.max_session_activations = 1
      example.run
      Rails.configuration.x.max_session_activations = before
    end

    let!(:oldest_session_activation) { Fabricate(:session_activation, created_at: 10.days.ago) }
    let!(:newest_session_activation) { Fabricate(:session_activation, created_at: 5.days.ago) }

    it 'preserves the newest X records based on config' do
      described_class.purge_old

      expect { oldest_session_activation.reload }.to raise_error(ActiveRecord::RecordNotFound)
      expect { newest_session_activation.reload }.to_not raise_error
    end
  end

  describe '.exclusive' do
    let!(:unwanted_session_activation) { Fabricate(:session_activation) }
    let!(:wanted_session_activation) { Fabricate(:session_activation) }

    it 'preserves supplied record and destroys all others' do
      described_class.exclusive(wanted_session_activation.session_id)

      expect { unwanted_session_activation.reload }.to raise_error(ActiveRecord::RecordNotFound)
      expect { wanted_session_activation.reload }.to_not raise_error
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

  describe '.revoke_for_user!' do
    it 'does not revoke an activation or token belonging to another user', :aggregate_failures do
      activation = Fabricate(:session_activation)
      other_user = Fabricate(:user)
      token = activation.access_token

      expect { described_class.revoke_for_user!(other_user.id, activation.id.to_s) }
        .to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(described_class.for_cookie(activation.session_id)).to eq(activation)
      expect(Doorkeeper::AccessToken.find_by(id: token.id)).to eq(token)
    end
  end

  describe '.revoke_other_sessions' do
    it 'keeps the selected session and does not affect a different user', :aggregate_failures do
      current = Fabricate(:session_activation)
      previous = Fabricate(:session_activation, user: current.user)
      unrelated = Fabricate(:session_activation)

      described_class.revoke_other_sessions(current.user_id, current.session_id)

      expect(described_class.recent_for_user(current.user_id)).to eq([current])
      expect(described_class.for_cookie(previous.session_id)).to be_nil
      expect(Doorkeeper::AccessToken.find_by(id: previous.access_token_id)).to be_nil
      expect(described_class.for_cookie(unrelated.session_id)).to eq(unrelated)
    end
  end

  describe '#record_activity!' do
    it 'refreshes the timestamp without writing a stale IP back to the session', :aggregate_failures do
      activation = Fabricate(:session_activation, ip: '192.0.2.2', updated_at: 2.days.ago)
      stale_activation = described_class.for_cookie(activation.session_id)

      activation.record_observed_ip!('192.0.2.3')
      stale_activation.record_activity!

      expect(activation.reload.updated_at).to be > 1.minute.ago
      expect(IPAddr.new(activation.ip).to_s).to eq('192.0.2.3')
    end
  end
end
