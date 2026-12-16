# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MultiMergeIntoOwnHomeWorker do
  let(:worker) { described_class.new }

  describe '#perform' do
    subject { worker.perform(account_id, display_post, display_reblog) }

    let(:account_id) { account.id }
    let(:account) { Fabricate :account }
    let(:display_post) { true }
    let(:display_reblog) { true }

    let(:manager_service) { instance_double(FeedManager, merge_into_own_home: nil, unmerge_from_own_home: nil) }

    before { allow(FeedManager).to receive(:instance).and_return manager_service }

    it 'calls the unmerge_from_own_home method' do
      subject

      expect(manager_service)
        .to have_received(:merge_into_own_home).with(account, true, true)
      expect(manager_service)
        .to have_received(:unmerge_from_own_home).with(account, true, true)
    end
  end

  describe 'out-of-order preference commits', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'keeps both feed transitions when the second commit queues first' do
      user = Fabricate(:user, settings: { display_own_posts: true, display_own_boosts: false })
      account = user.account
      post = Fabricate(:status, account:)
      boost = Fabricate(:status, account:, reblog: Fabricate(:status))
      FeedManager.instance.push_to_home(account, post)

      # Model the uniqueness middleware's first pending job per lock key.
      # Sidekiq's test environment disables that middleware's locks.
      pending = {}
      lock_args = described_class.get_sidekiq_options.fetch('lock_args_method')
      allow(described_class).to receive(:perform_async) do |*args|
        if args == [account.id, true, false]
          # The first UPDATE has committed, but its enqueue has not happened yet.
          User.find(user.id).update!(settings_attributes: { display_own_boosts: true })
        end
        pending[lock_args.call(args)] ||= args
      end

      with_standalone_writer do
        user.update!(settings_attributes: { display_own_posts: false })
        pending.each_value { |args| worker.perform(*args) }
      end

      expect(redis.zrange(FeedManager.instance.key(:home, account.id), 0, -1)).to eq([boost.id.to_s])
    end

    it 'uses preferences committed before the job acquires the user lock' do
      user = Fabricate(:user)
      account = user.account
      post = Fabricate(:status, account:)
      feed = FeedManager.instance.key(:home, account.id)
      FeedManager.instance.push_to_home(account, post)

      allow(UserSecurity).to receive(:with_lock).and_wrap_original do |lock, user_id, &block|
        User.find(user.id).update!(settings_attributes: { display_own_posts: false })
        lock.call(user_id, &block)
      end

      with_standalone_writer { worker.perform(account.id, true, false) }

      expect(redis.zscore(feed, post.id)).to be_nil
    end
  end
end
