# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BlockService do
  subject { described_class.new }

  let(:sender) { Fabricate(:account, username: 'alice') }

  describe 'local' do
    let(:bob) { Fabricate(:account, username: 'bob') }

    before do
      NotificationPermission.grant!(account_id: sender.id, from_account_id: bob.id)
    end

    it 'creates a blocking relation and removes notification permissions' do
      expect { subject.call(sender, bob) }
        .to change { sender.blocking?(bob) }.from(false).to(true)
        .and change { NotificationPermission.allowed?(sender.id, bob.id) }.from(true).to(false)
    end

    it 'revokes every permission from the blocked sender, but only for the blocking account' do
      duplicate = NotificationPermission.grant!(account_id: sender.id, from_account_id: bob.id)
      other_owner = Fabricate(:account)
      NotificationPermission.grant!(account_id: other_owner.id, from_account_id: bob.id)
      NotificationPermission.grant!(account_id: sender.id, from_account_id: other_owner.id)
      stub_const('NotificationPermission::CLEANUP_BATCH_SIZE', 1)

      events = capture_notifications('sql.qsql') { subject.call(sender, bob) }
      writes = events.filter_map { |event| event.payload[:label] }.grep(/\ANotificationPermissionQueries::/)
      expect(writes).to eq(['NotificationPermissionQueries::Delete[account,from_accounts]'])

      expect { NotificationPermission.find(duplicate.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(NotificationPermission.allowed?(sender.id, bob.id)).to be(false)
      expect(NotificationPermission.allowed?(other_owner.id, bob.id)).to be(true)
      expect(NotificationPermission.allowed?(sender.id, other_owner.id)).to be(true)
    end

    context 'when the block affects a relay actor' do
      let(:relay) { Fabricate(:relay) }

      it 'disables relay preference' do
        expect { subject.call(sender, relay.account) }.to change { RelayPreference.for_account_and_relay(sender.id, relay.id)&.enabled }.from(nil).to(false)
      end
    end

    context 'when the block affects collections' do
      context 'when the sender features the target in a collection' do
        let(:collection) { Fabricate(:collection, account: sender) }
        let!(:collection_item) { Fabricate(:collection_item, collection:, account: bob) }

        it 'removes the affected item from the collection' do
          expect { subject.call(sender, bob) }.to change(CollectionItem, :count).by(-1)
          expect { collection_item.reload }.to raise_error(ActiveRecord::RecordNotFound)
        end
      end

      context 'when the sender is featured by the target in a collection' do
        let(:collection) { Fabricate(:collection, account: bob) }
        let!(:collection_item) { Fabricate(:collection_item, collection:, account: sender) }

        it 'revokes the inclusion in the collection' do
          subject.call(sender, bob)
          expect(collection_item.reload).to be_revoked
        end
      end
    end
  end

  describe 'remote ActivityPub' do
    let(:bob) { Fabricate(:account, username: 'bob', protocol: :activitypub, domain: 'example.com', inbox_url: 'http://example.com/inbox') }

    before do
      stub_request(:post, 'http://example.com/inbox').to_return(status: 200)
    end

    it 'creates a blocking relation and send block activity', :inline_jobs do
      subject.call(sender, bob)

      expect(sender)
        .to be_blocking(bob)

      expect(a_request(:post, 'http://example.com/inbox'))
        .to have_been_made.once
    end

    it 'does not queue block effects or persist a block when the caller rolls back', :clean_committed_records, use_transactional_tests: false, aggregate_failures: true do
      sender
      bob
      expect(BlockWorker).not_to receive(:perform_async)
      expect(ActivityPub::DeliveryWorker).not_to receive(:perform_async)

      ApplicationRecord.transaction do
        subject.call(sender, bob)
        expect(sender).to be_blocking(bob)
        raise ActiveRecord::Rollback
      end

      expect(sender).not_to be_blocking(bob)
    end
  end
end
