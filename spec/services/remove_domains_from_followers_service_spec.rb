# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RemoveDomainsFromFollowersService do
  it 'delivers rejects only after the domain removal commits', :clean_committed_records, use_transactional_tests: false, aggregate_failures: true do
    owner = Fabricate(:account)
    remote = Fabricate(:remote_account, protocol: :activitypub)
    follow = remote.follow!(owner)

    ApplicationRecord.transaction do
      subject.call(owner, [remote.domain])
      expect(Follow.lookup(follow.id)).to be_nil
      expect(ActivityPub::DeliveryWorker).not_to have_enqueued_sidekiq_job
    end

    expect(ActivityPub::DeliveryWorker).to have_enqueued_sidekiq_job(match_json_values(type: 'Reject'), owner.id, remote.inbox_url).once
  end

  describe '#call' do
    context 'with account followers' do
      let(:account) { Fabricate(:account, domain: nil) }
      let(:good_domain_account) { Fabricate(:account, domain: 'good.example', protocol: :activitypub) }
      let(:bad_domain_account) { Fabricate(:account, domain: 'bad.example', protocol: :activitypub) }

      before do
        Fabricate :follow, target_account: account, account: good_domain_account
        Fabricate :follow, target_account: account, account: bad_domain_account
      end

      it 'removes followers from supplied domains and sends a notification' do
        subject.call(account, ['bad.example'])

        expect(account.followers)
          .to include(good_domain_account)
          .and not_include(bad_domain_account)
        expect(ActivityPub::DeliveryWorker)
          .to have_enqueued_sidekiq_job(anything, account.id, bad_domain_account.inbox_url)
      end
    end
  end
end
