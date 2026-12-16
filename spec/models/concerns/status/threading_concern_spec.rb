# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StatusThreads do
  describe '.ancestors' do
    let!(:alice)  { Fabricate(:account, username: 'alice') }
    let!(:bob)    { Fabricate(:account, username: 'bob', domain: 'example.com') }
    let!(:jeff)   { Fabricate(:account, username: 'jeff') }
    let!(:status) { Fabricate(:status, account: alice) }
    let!(:reply_to_status) { Fabricate(:status, thread: status, account: jeff) }
    let!(:reply_to_first_reply) { Fabricate(:status, thread: reply_to_status, account: bob) }
    let!(:reply_to_second_reply) { Fabricate(:status, thread: reply_to_first_reply, account: alice) }
    let!(:viewer) { Fabricate(:account, username: 'viewer') }

    it 'returns conversation history' do
      expect(described_class.ancestors(reply_to_second_reply, nil, limit: 4).map(&:id)).to include(status.id, reply_to_status.id, reply_to_first_reply.id)
    end

    it 'does not return conversation history user is not allowed to see' do
      reply_to_status.visibility = :private
      reply_to_status.save!
      status.visibility = :direct
      status.save!

      expect(described_class.ancestors(reply_to_second_reply, viewer, limit: 4).map(&:id)).to_not include(reply_to_status.id, status.id)
    end

    it 'does not return conversation history from blocked users' do
      viewer.block!(jeff)
      expect(described_class.ancestors(reply_to_second_reply, viewer, limit: 4).map(&:id)).to_not include(reply_to_status.id)
    end

    it 'does not return conversation history from muted users' do
      viewer.mute!(jeff)
      expect(described_class.ancestors(reply_to_second_reply, viewer, limit: 4).map(&:id)).to_not include(reply_to_status.id)
    end

    it 'does not return conversation history from silenced and not followed users' do
      jeff.silence!
      expect(described_class.ancestors(reply_to_second_reply, viewer, limit: 4).map(&:id)).to_not include(reply_to_status.id)
    end

    it 'does not return conversation history from blocked domains' do
      viewer.block_domain!('example.com')
      expect(described_class.ancestors(reply_to_second_reply, viewer, limit: 4).map(&:id)).to_not include(reply_to_first_reply.id)
    end

    it 'ignores deleted records' do
      first_status  = Fabricate(:status, account: bob)
      second_status = Fabricate(:status, thread: first_status, account: alice)

      # Create cache and delete cached record
      described_class.ancestors(second_status, nil, limit: 4)
      first_status.destroy

      expect(described_class.ancestors(second_status, nil, limit: 4)).to eq([])
    end

    it 'can return more records than previously requested' do
      first_status  = Fabricate(:status, account: bob)
      second_status = Fabricate(:status, thread: first_status, account: alice)
      third_status = Fabricate(:status, thread: second_status, account: alice)

      # Warm the same root's cache with an undersized slice.
      expect(described_class.ancestors(third_status, nil, limit: 1).map(&:id)).to eq([second_status.id])

      expect(described_class.ancestors(third_status, nil, limit: 2).map(&:id)).to eq([first_status.id, second_status.id])
    end

    it 'can return fewer records than previously requested' do
      first_status  = Fabricate(:status, account: bob)
      second_status = Fabricate(:status, thread: first_status, account: alice)
      third_status = Fabricate(:status, thread: second_status, account: alice)

      # Warm the same root's cache and slice from the end for a smaller request.
      expect(described_class.ancestors(third_status, nil, limit: 2).map(&:id)).to eq([first_status.id, second_status.id])

      expect(described_class.ancestors(third_status, nil, limit: 1).map(&:id)).to eq([second_status.id])
    end
  end

  describe '.descendants' do
    let!(:alice)  { Fabricate(:account, username: 'alice') }
    let!(:bob)    { Fabricate(:account, username: 'bob', domain: 'example.com') }
    let!(:jeff)   { Fabricate(:account, username: 'jeff') }
    let!(:status) { Fabricate(:status, account: alice) }
    let!(:reply_to_status_from_alice) { Fabricate(:status, thread: status, account: alice) }
    let!(:reply_to_status_from_bob) { Fabricate(:status, thread: status, account: bob) }
    let!(:reply_to_alice_reply_from_jeff) { Fabricate(:status, thread: reply_to_status_from_alice, account: jeff) }
    let!(:viewer) { Fabricate(:account, username: 'viewer') }

    it 'returns replies' do
      expect(described_class.descendants(status.id, nil, limit: 4).map(&:id)).to include(reply_to_status_from_alice.id, reply_to_status_from_bob.id, reply_to_alice_reply_from_jeff.id)
    end

    it 'does not return replies user is not allowed to see' do
      reply_to_status_from_alice.visibility = :private
      reply_to_status_from_alice.save!
      reply_to_alice_reply_from_jeff.visibility = :direct
      reply_to_alice_reply_from_jeff.save!

      expect(described_class.descendants(status.id, viewer, limit: 4).map(&:id)).to_not include(reply_to_status_from_alice.id, reply_to_alice_reply_from_jeff.id)
    end

    it 'does not return replies from blocked users' do
      viewer.block!(jeff)
      expect(described_class.descendants(status.id, viewer, limit: 4).map(&:id)).to_not include(reply_to_alice_reply_from_jeff.id)
    end

    it 'does not return replies from muted users' do
      viewer.mute!(jeff)
      expect(described_class.descendants(status.id, viewer, limit: 4).map(&:id)).to_not include(reply_to_alice_reply_from_jeff.id)
    end

    it 'does not return replies from silenced and not followed users' do
      jeff.silence!
      expect(described_class.descendants(status.id, viewer, limit: 4).map(&:id)).to_not include(reply_to_alice_reply_from_jeff.id)
    end

    it 'does not return replies from blocked domains' do
      viewer.block_domain!('example.com')
      expect(described_class.descendants(status.id, viewer, limit: 4).map(&:id)).to_not include(reply_to_status_from_bob.id)
    end

    it 'promotes self-replies to the top while leaving the rest in order' do
      a = Fabricate(:status, account: alice)
      d = Fabricate(:status, account: jeff, thread: a)
      e = Fabricate(:status, account: bob, thread: d)
      c = Fabricate(:status, account: alice, thread: a)
      f = Fabricate(:status, account: bob, thread: c)

      expect(described_class.descendants(a.id, nil, limit: 20).map(&:id)).to eq [c.id, d.id, e.id, f.id]
    end
  end
end
