# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountConversation do
  describe '.earliest_entry_last_status_id' do
    it 'reads the last status of the first inbox entry by row ID' do
      earlier_status = Fabricate(:status)
      first = Fabricate(:account_conversation)
      Fabricate(:account_conversation, status_ids: [earlier_status.id])

      expect(described_class.earliest_entry_last_status_id).to eq(first.last_status_id)
    end
  end

  describe '#participant_accounts' do
    subject { account_conversation.participant_accounts }

    let(:account_conversation) { Fabricate.build :account_conversation, account: }
    let(:accounts) { Fabricate.times 2, :account }
    let(:account) { Fabricate :account }

    context 'with IDs present' do
      before { account_conversation.participant_account_ids = accounts.map(&:id) }

      it { is_expected.to match_array(accounts) }
    end

    context 'without any IDs present' do
      it { is_expected.to contain_exactly(account) }
    end
  end

  describe '.add_status' do
    let!(:alice) { Fabricate(:account, username: 'alice') }
    let!(:bob)   { Fabricate(:account, username: 'bob') }
    let!(:mark)  { Fabricate(:account, username: 'mark') }

    it 'creates new record when no others exist' do
      status = Fabricate(:status, account: alice, visibility: :direct)
      status.build_mention(account: bob).save!

      conversation = described_class.add_status(alice.id, status)

      expect(conversation.participant_accounts).to include(bob)
      expect(conversation.last_status).to eq status
      expect(conversation.status_ids).to eq [status.id]
    end

    it 'appends to old record when there is a match' do
      last_status  = Fabricate(:status, account: alice, visibility: :direct)
      conversation = described_class.create!(account: alice, conversation_id: last_status.conversation_id, participant_account_ids: [bob.id], status_ids: [last_status.id])

      status = Fabricate(:status, account: bob, visibility: :direct, thread: last_status)
      status.build_mention(account: alice).save!

      new_conversation = described_class.add_status(alice.id, status)

      expect(new_conversation.id).to eq conversation.id
      expect(new_conversation.participant_accounts).to include(bob)
      expect(new_conversation.last_status).to eq status
      expect(new_conversation.status_ids).to eq [last_status.id, status.id]
    end

    it 'does not append the same direct message twice or modify a different recipient’s entry' do
      status = Fabricate(:status, account: alice, visibility: :direct)
      status.build_mention(account: bob).save!
      other = described_class.add_status(bob.id, status)
      entry = described_class.add_status(alice.id, status)

      expect(described_class.add_status(alice.id, status)).to eq(entry)
      expect(entry.reload).to have_attributes(status_ids: [status.id], lock_version: 0, unread: false)
      expect(other.reload).to have_attributes(status_ids: [status.id], lock_version: 0, unread: true)
    end

    it 'creates new record when new participants are added' do
      last_status  = Fabricate(:status, account: alice, visibility: :direct)
      conversation = described_class.create!(account: alice, conversation_id: last_status.conversation_id, participant_account_ids: [bob.id], status_ids: [last_status.id])

      status = Fabricate(:status, account: bob, visibility: :direct, thread: last_status)
      status.build_mention(account: alice).save!
      status.build_mention(account: mark).save!

      new_conversation = described_class.add_status(alice.id, status)

      expect(new_conversation.id).to_not eq conversation.id
      expect(new_conversation.participant_accounts).to include(bob, mark)
      expect(new_conversation.last_status).to eq status
      expect(new_conversation.status_ids).to eq [status.id]
    end
  end

  describe '.remove_status' do
    let!(:alice) { Fabricate(:account, username: 'alice') }
    let!(:bob)   { Fabricate(:account, username: 'bob') }

    it 'updates last status to a previous value' do
      last_status  = Fabricate(:status, account: alice, visibility: :direct)
      status       = Fabricate(:status, account: alice, visibility: :direct)
      conversation = described_class.create!(account: alice, conversation_id: last_status.conversation_id, participant_account_ids: [bob.id], status_ids: [status.id, last_status.id])
      last_status.build_mention(account: bob).save!
      last_status.destroy!
      conversation.reload
      expect(conversation.last_status).to eq status
      expect(conversation.status_ids).to eq [status.id]
    end

    it 'removes the record if no other statuses are referenced' do
      last_status  = Fabricate(:status, account: alice, visibility: :direct)
      conversation = described_class.create!(account: alice, conversation_id: last_status.conversation_id, participant_account_ids: [bob.id], status_ids: [last_status.id])
      last_status.build_mention(account: bob).save!
      last_status.destroy!
      expect { conversation.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
    end
  end

  describe 'standalone persistence', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'rejects stale updates and deletes without replacing the newer state' do
      entry = Fabricate(:account_conversation)
      stale = described_class.find(entry.id)
      with_standalone_writer do
        entry.update!(unread: true)
        expect { stale.update!(status_ids: []) }.to raise_error(Mastodon::Persistence::StaleObjectError)
        expect { stale.destroy! }.to raise_error(Mastodon::Persistence::StaleObjectError)
      end

      expect(entry.reload).to have_attributes(unread: true, lock_version: 1, status_ids: entry.status_ids)
    end

    it 'only publishes a subscribed conversation after the owning transaction commits' do
      entry = Fabricate(:account_conversation)
      redis.set("subscribed:timeline:direct:#{entry.account_id}", 1)
      with_standalone_writer do |source|
        source.transaction do
          entry.update!(unread: true)
          expect(PushConversationWorker.jobs).to be_empty
          raise Mastodon::Persistence::Rollback
        end
        expect(PushConversationWorker.jobs).to be_empty
        expect(entry.reload).to have_attributes(unread: false, lock_version: 0)

        source.transaction do
          entry.update!(unread: true)
          expect(PushConversationWorker.jobs).to be_empty
        end
        expect(PushConversationWorker).to have_enqueued_sidekiq_job(entry.id).once
      end
    end
  end
end
