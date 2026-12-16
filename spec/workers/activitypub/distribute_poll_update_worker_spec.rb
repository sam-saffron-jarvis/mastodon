# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ActivityPub::DistributePollUpdateWorker do
  subject { described_class.new }

  let(:account)  { Fabricate(:account) }
  let(:follower) { Fabricate(:account, protocol: :activitypub, inbox_url: 'http://example.com', domain: 'example.com') }
  let(:poll)     { Fabricate(:poll, account: account) }
  let!(:status)  { Fabricate(:status, account: account, poll: poll) }

  describe '#perform' do
    before do
      follower.follow!(account)
    end

    it 'delivers to followers' do
      subject.perform(status.id)

      expect(ActivityPub::DeliveryWorker)
        .to have_enqueued_sidekiq_job(match_json_values(type: 'Update'), account.id, 'http://example.com')
    end

    it 'projects kept remote boost inboxes and preserves preferred inbox fallback', :aggregate_failures do
      shared = Fabricate(:remote_account, protocol: :activitypub, shared_inbox_url: 'https://shared.test/inbox')
      personal = Fabricate(:remote_account, protocol: :activitypub, shared_inbox_url: ' ')
      discarded = Fabricate(:remote_account, protocol: :activitypub)
      legacy = Fabricate(:remote_account, protocol: :ostatus)
      [shared, personal, legacy].each { |author| Status.new(account: author, reblog: status).tap(&:save!) }
      Status.new(account: discarded, reblog: status).tap(&:save!).discard!
      expect(Reblogs::Queries::KeptBoosts).not_to receive(:call)

      subject.perform(status.id)

      expect(ActivityPub::DeliveryWorker.jobs.map { |job| job.fetch('args').last })
        .to contain_exactly(follower.inbox_url, shared.shared_inbox_url, personal.inbox_url)
    end
  end
end
