# frozen_string_literal: true

require 'rails_helper'

RSpec.describe VoteService, :clean_committed_records, use_transactional_tests: false do
  it 'retries the retained Poll lock when distinct voters start with the same version' do
    poll = Fabricate(:poll, voters_count: 0)
    actors = Fabricate.times(2, :account)
    stale_polls = Array.new(2) { Poll.find(poll.id) }

    ready = Queue.new
    start = Queue.new
    threads = actors.each_with_index.map do |account, choice|
      Thread.new do
        ApplicationRecord.with_connection do
          ready << true
          start.pop
          described_class.new.call(account, stale_polls.fetch(choice), [choice])
        end
      ensure
        RedisConnection.pool.checkin if Thread.current[:redis]
        Thread.current[:redis] = nil
      end
    end

    actors.size.times { ready.pop }
    actors.size.times { start << true }
    threads.each(&:value)

    expect(poll.reload).to have_attributes(cached_tallies: [1, 1], votes_count: 2, voters_count: 2, lock_version: 4)
    expect(actors.map { |actor| poll.own_votes(actor) }).to eq([[0], [1]])
  end
end
