# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Vacuum::FeedsVacuum do
  subject { described_class.new }

  describe '#perform' do
    it 'clears home and list feeds for confirmed inactive users across batches', :aggregate_failures do
      stub_const('Vacuum::FeedsVacuum::BATCH_SIZE', 1)
      cutoff = User::Activity::ACTIVE_DURATION.ago
      inactive = [Fabricate(:user, current_sign_in_at: cutoff - 1.day), Fabricate(:user, current_sign_in_at: cutoff - 2.days)]
      retained = [
        Fabricate(:user, current_sign_in_at: Time.current),
        Fabricate(:user, current_sign_in_at: nil),
        Fabricate(:user, confirmed_at: nil, current_sign_in_at: cutoff - 1.day),
      ]
      inactive_feeds = feeds_for(inactive)
      retained_feeds = feeds_for(retained)
      (inactive_feeds + retained_feeds).each do |type, id|
        redis.zadd(feed_key(type, id), 1, 1)
        redis.zadd(feed_key(type, id, 'reblogs'), 2, 2)
        redis.sadd(feed_key(type, id, 'reblogs:2'), 3)
      end

      subject.perform

      inactive_feeds.each do |type, id|
        expect(redis.exists?(feed_key(type, id))).to be false
        expect(redis.exists?(feed_key(type, id, 'reblogs'))).to be false
        expect(redis.exists?(feed_key(type, id, 'reblogs:2'))).to be false
      end
      retained_feeds.each do |type, id|
        expect(redis.zrange(feed_key(type, id), 0, -1)).to eq ['1']
        expect(redis.zrange(feed_key(type, id, 'reblogs'), 0, -1)).to eq ['2']
        expect(redis.smembers(feed_key(type, id, 'reblogs:2'))).to eq ['3']
      end
    end
  end

  def feeds_for(users)
    users.flat_map do |user|
      [[:home, user.account_id], [:list, Fabricate(:list, account: user.account).id]]
    end
  end

  def feed_key(type, id, subtype = nil)
    FeedManager.instance.key(type, id, subtype)
  end
end
