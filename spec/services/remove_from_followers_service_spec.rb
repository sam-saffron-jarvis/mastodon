# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RemoveFromFollowersService do
  subject { described_class.new }

  let(:bob) { Fabricate(:account, username: 'bob') }

  describe 'local' do
    let(:sender) { Fabricate(:account, username: 'alice') }

    before { Follow.create(account: sender, target_account: bob) }

    it 'does not create follow relation' do
      subject.call(bob, sender)

      expect(bob)
        .to_not be_followed_by(sender)
    end
  end

  context 'with committed remote followers', :clean_committed_records, use_transactional_tests: false do
    let(:sender) { Fabricate(:remote_account, protocol: :activitypub) }
    let!(:edge) { sender.follow!(bob) }

    it 'does not reject a follower after rolling back their removal', :aggregate_failures do
      ApplicationRecord.transaction do
        ApplicationRecord.transaction(requires_new: true) { subject.call(bob, sender) }
        expect(Follow.lookup(edge.id)).to be_nil
        expect(ActivityPub::DeliveryWorker).not_to have_enqueued_sidekiq_job
        raise Mastodon::Persistence::Rollback
      end

      expect(Follow.lookup(edge.id)).to eq(edge)
      expect(ActivityPub::DeliveryWorker).not_to have_enqueued_sidekiq_job
    end

    it 'does not reject a follower when another write already removed the selected edge', :aggregate_failures do
      caller = Thread.current
      allow(Relationships::Follows::Queries::Delete).to receive(:call).and_wrap_original do |delete, db, **binds|
        if Thread.current == caller
          on_separate_database_connection(ApplicationRecord) { Follow.find(edge.id).destroy }
        end
        delete.call(db, **binds)
      end

      subject.call(bob, sender)

      expect(Follow.lookup(edge.id)).to be_nil
      expect(ActivityPub::DeliveryWorker).not_to have_enqueued_sidekiq_job
      expect(bob.reload.followers_count).to eq(0)
    end
  end

  describe 'remote ActivityPub' do
    let(:sender) { Fabricate(:account, username: 'alice', domain: 'example.com', protocol: :activitypub, inbox_url: 'http://example.com/inbox') }

    before do
      Follow.create(account: sender, target_account: bob)
      stub_request(:post, sender.inbox_url).to_return(status: 200)
    end

    it 'does not create follow relation and sends reject activity', :inline_jobs do
      subject.call(bob, sender)

      expect(bob)
        .to_not be_followed_by(sender)

      expect(a_request(:post, sender.inbox_url))
        .to have_been_made.once
    end
  end
end
