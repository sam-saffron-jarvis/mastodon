# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scheduler::FollowRecommendationsScheduler do
  subject(:worker) { described_class.new }

  describe '#perform', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'publishes eligible recommendations with their reasons and removes suppressed and stale rows', :aggregate_failures do
      popular = make_target
      suppressed = make_target
      blocked = make_target(locked: true)
      stale = make_target
      active_followers([popular, suppressed, blocked])
      FollowRecommendationSuppression.create!(account_id: suppressed.id)
      FollowRecommendation.create!(account_id: stale.id, rank: 1, reason: ['most_followed'])

      with_standalone_writer { worker.perform }

      expect(AccountSummary.for_account(popular.id).language).to eq('en')
      expect(AccountSummary.for_account(blocked.id)).to be_nil
      expect(FollowRecommendation.count).to eq(1)
      expect(FollowRecommendation.for_account(popular.id)).to have_attributes(rank: a_value_within(0.0001).of(5.0 / 6), reason: ['most_followed'], stale: false)
      expect(FollowRecommendation.for_account(stale.id)).to be_nil
      expect(FollowRecommendation.for_account(suppressed.id)).to be_nil
    end

    it 'counts live interactions but ignores interactions on discarded statuses', :aggregate_failures do
      live = make_target
      discarded = make_target
      record_interactions(live)
      record_interactions(discarded).discard!

      with_standalone_writer { worker.perform }

      expect(FollowRecommendation.count).to eq(1)
      expect(FollowRecommendation.for_account(live.id)).to have_attributes(reason: ['most_interactions'], stale: false)
    end

    it 'does not create a recommendation without enough active followers or interactions' do
      target = make_target
      active_followers([target], count: 4)
      inactive = Fabricate(:user, current_sign_in_at: 31.days.ago).account
      Fabricate(:follow, account: inactive, target_account: target)

      with_standalone_writer { worker.perform }

      expect(FollowRecommendation.count).to eq(0)
    end

    it 'leaves the previously published recommendations unchanged if refresh fails', :aggregate_failures do
      popular = make_target
      previous = make_target
      active_followers([popular])
      FollowRecommendation.create!(account_id: previous.id, rank: 1, reason: ['most_followed'])
      allow(FollowRecommendationQueries::DeleteStale).to receive(:call).and_raise(IOError, 'forced refresh failure')

      expect { with_standalone_writer { worker.perform } }.to raise_error(IOError, 'forced refresh failure')

      expect(FollowRecommendation.count).to eq(1)
      expect(FollowRecommendation.for_account(previous.id)).to have_attributes(reason: ['most_followed'], stale: false)
    end

    def make_target(**attributes)
      Fabricate(:account, **attributes).tap { |account| Fabricate(:status, account: account, language: 'en') }
    end

    def active_followers(targets, count: 5)
      Fabricate.times(count, :account).each do |follower|
        targets.each { |target| Fabricate(:follow, account: follower, target_account: target) }
      end
    end

    def record_interactions(account)
      Fabricate(:status, account: account).tap do |status|
        status.status_stat.favourites_count = 5
        StatusFixture.counts(status.status_stat)
      end
    end
  end
end
