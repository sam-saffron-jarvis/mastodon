# frozen_string_literal: true

require 'rails_helper'
require 'timeout'

RSpec.describe FollowRequests, :clean_committed_records, use_transactional_tests: false do
  it 'invalidates the relationship cache on a delete but not when retrying with a stale request' do
    source = Fabricate(:account)
    target = Fabricate(:account, locked: true)
    request = source.request_follow!(target)
    key = ['relationships', source.id, target.id]

    Rails.cache.write(key, 'pending')
    expect { described_class.destroy!(request) }.to change { Rails.cache.read(key) }.from('pending').to(nil)

    Rails.cache.write(key, 'refreshed')
    expect { described_class.destroy!(request) }.to_not change { Rails.cache.read(key) }.from('refreshed')
  ensure
    Rails.cache.delete(key) if key
  end

  [false, true].each do |outer_transaction|
    it "reuses the winning row and only charges quota once (outer transaction: #{outer_transaction})" do
      source = Fabricate(:account)
      target = Fabricate(:account, locked: true)
      ready = Queue.new
      resume = Queue.new
      threads = []

      pause_before_insert(ready, resume)

      2.times do
        threads << Thread.new do
          request_id(source.id, target.id, outer_transaction:)
        ensure
          begin
            RedisConnection.pool.checkin if Thread.current[:redis]
          ensure
            Thread.current[:redis] = nil
            ActiveRecord::Base.connection_handler.clear_active_connections!
          end
        end
      end

      Timeout.timeout(10) { 2.times { ready.pop } }
      2.times { resume.push(true) }
      ids = Timeout.timeout(10) { threads.map(&:value) }

      expect(ids.uniq).to eq([described_class.find_pair!(source, target).id])
      expect(RateLimiter.new(source, family: :follows).to_headers.fetch('X-RateLimit-Remaining')).to eq('399')
      expect([source.reload.following_count, target.reload.followers_count]).to eq([0, 0])
    ensure
      threads&.each { |thread| thread.kill if thread.alive? }
      threads&.each(&:join)
    end
  end

  def pause_before_insert(ready, resume)
    allow(FollowRequestQueries::Insert).to receive(:call).and_wrap_original do |original, db, **binds|
      ready.push(true)
      resume.pop
      original.call(db, **binds)
    end
  end

  def request_id(source_id, target_id, outer_transaction:)
    create = lambda do |*|
      source = Account.find(source_id)
      target = Account.find(target_id)
      source.request_follow!(target, rate_limit: true, reblogs: false, notify: true, languages: ['en']).id
    end
    outer_transaction ? Account.transaction(&create) : create.call
  end
end
