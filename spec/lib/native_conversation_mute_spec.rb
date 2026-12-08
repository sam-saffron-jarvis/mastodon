# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NativeConversationMute do
  describe 'retirement' do
    it 'removes the ActiveRecord class and the account association' do
      expect(Object.const_defined?(:ConversationMute, false)).to be(false)
      expect(Account.reflect_on_association(:conversation_mutes)).to be_nil
    end
  end

  describe '.mute' do
    let(:account) { Fabricate(:account) }
    let(:conversation) { Fabricate(:conversation) }

    it 'inserts one owner-scoped row and returns its values', :aggregate_failures do
      record = nil
      labels = qsql_labels { record = described_class.mute(account.id, conversation) }

      expect(labels).to eq(%w(NativeConversationMuteQueries::Owned NativeConversationMuteQueries::Insert))
      expect(record).to be_a NativeConversationMute::Record
      expect(record).to_not be_destroyed
      expect(record.account_id).to eq(account.id)
      expect(record.conversation_id).to eq(conversation.id)
      expect(conversation_mute_rows(account, conversation)).to eq([[record.id, account.id, conversation.id]])
    end

    it 'raises the stock unsaved-owner error before any statement' do
      expect { described_class.mute(nil, conversation) }
        .to raise_error(ActiveRecord::RecordNotSaved, 'You cannot call create unless the parent is saved')
      expect(conversation_mute_count).to eq(0)
    end

    it 'autosaves an unsaved conversation like belongs_to autosave' do
      unsaved = Conversation.new

      record = described_class.mute(account.id, unsaved)

      expect(unsaved).to be_persisted
      expect(record.conversation_id).to eq(unsaved.id)
      expect(conversation_mute_rows(account, unsaved)).to eq([[record.id, account.id, unsaved.id]])
    end

    it 'is idempotent, keeps the same id and burns no sequence value', :aggregate_failures do
      first = described_class.mute(account.id, conversation)
      sequence = conversation_mute_sequence

      labels = qsql_labels { expect(described_class.mute(account.id, conversation).id).to eq(first.id) }
      expect(labels).to eq(%w(NativeConversationMuteQueries::Owned))
      expect(conversation_mute_sequence).to eq(sequence)
      expect(conversation_mute_count).to eq(1)
    end

    it 'keeps row ids monotonic across unmute and mute' do
      first = described_class.mute(account.id, conversation)
      described_class.unmute(account.id, conversation)

      expect(described_class.mute(account.id, conversation).id).to be > first.id
      expect(conversation_mute_count).to eq(1)
    end

    it 'rolls back with the caller transaction' do
      expect do
        ActiveRecord::Base.transaction do
          described_class.mute(account.id, conversation)
          raise ActiveRecord::Rollback
        end
      end.to_not(change { conversation_mute_count })
    end

    it 'rejects a missing conversation before inserting or advancing the sequence' do
      expect do
        expect { described_class.mute(account.id, nil) }
          .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Conversation must exist')
      end.not_to change { conversation_mute_sequence }
    end

    it 'rejects a non-Conversation target without advancing the sequence' do
      expect do
        expect { described_class.mute(account.id, 0) }.to raise_error(ActiveRecord::AssociationTypeMismatch)
      end.not_to change { conversation_mute_sequence }
    end
  end

  describe '.unmute' do
    let(:account) { Fabricate(:account) }
    let(:conversation) { Fabricate(:conversation) }

    it 'deletes only the owner row and returns the destroyed record', :aggregate_failures do
      other_mute = create_conversation_mute(Fabricate(:account), conversation)
      id = create_conversation_mute(account, conversation)

      record = described_class.unmute(account.id, conversation)

      expect(record).to be_a NativeConversationMute::Record
      expect(record).to be_destroyed
      expect(record.id).to eq(id)
      expect(conversation_mute_ids(nil, conversation)).to eq([other_mute])
    end

    it 'returns nil when absent and is idempotent', :aggregate_failures do
      expect(described_class.unmute(account.id, conversation)).to be_nil

      create_conversation_mute(account, conversation)
      expect(described_class.unmute(account.id, conversation)).to be_destroyed
      expect(described_class.unmute(account.id, conversation)).to be_nil
    end
  end

  describe '.muting?' do
    let(:account) { Fabricate(:account) }
    let(:conversation) { Fabricate(:conversation) }

    it 'is owner-scoped', :aggregate_failures do
      expect(described_class.muting?(account.id, conversation)).to be(false)

      create_conversation_mute(Fabricate(:account), conversation)
      expect(described_class.muting?(account.id, conversation)).to be(false)

      create_conversation_mute(account, conversation)
      expect(described_class.muting?(account.id, conversation)).to be(true)
    end
  end

  describe '.mutes_map' do
    let(:account) { Fabricate(:account) }
    let(:conversation) { Fabricate(:conversation) }

    it 'returns the owner pairs with one statement', :aggregate_failures do
      create_conversation_mute(account, conversation)

      expect(described_class.mutes_map([conversation.id], account.id)).to eq(conversation.id => true)
      expect(qsql_labels { described_class.mutes_map([conversation.id], account.id) })
        .to eq(%w(NativeConversationMuteQueries::MutesMap))
    end

    it 'does not leak another account’s mute' do
      create_conversation_mute(Fabricate(:account), conversation)
      expect(described_class.mutes_map([conversation.id], account.id)).to eq({})
    end

    it 'short-circuits an empty list without a statement', :aggregate_failures do
      described_class.mutes_map([conversation.id], account.id) # warm the connection and statement
      expect(statement_dispatches { described_class.mutes_map([], account.id) }).to eq(0)
      expect(described_class.mutes_map([], account.id)).to eq({})
    end
  end

  describe '.purge' do
    let(:account) { Fabricate(:account) }
    let(:conversation) { Fabricate(:conversation) }

    it 'deletes only the owner rows' do
      create_conversation_mute(account, conversation)
      other_mute = create_conversation_mute(Fabricate(:account), conversation)

      expect { described_class.purge(account.id) }
        .to change { conversation_mute_count }.by(-1)
      expect(conversation_mute_ids).to eq([other_mute])
    end

    it 'keeps the stock 1000-row primary-key batch boundary' do
      seed_conversation_mutes(account, 1000, 8_200_000)

      labels = qsql_labels { described_class.purge(account.id) }

      expect(labels).to eq(%w(NativeConversationMuteQueries::PurgeFirstBatchIds
                              NativeConversationMuteQueries::PurgeBatch
                              NativeConversationMuteQueries::PurgeNextBatchIds))
      expect(conversation_mute_ids(account)).to be_empty
    end

    it 'uses a second batch for the remainder and leaves a foreign row' do
      foreign = Fabricate(:account)
      foreign_mute = create_conversation_mute(foreign, Fabricate(:conversation))
      seed_conversation_mutes(account, 1002, 8_300_000)

      labels = qsql_labels { described_class.purge(account.id) }

      expect(labels).to eq(%w(NativeConversationMuteQueries::PurgeFirstBatchIds
                              NativeConversationMuteQueries::PurgeBatch
                              NativeConversationMuteQueries::PurgeNextBatchIds
                              NativeConversationMuteQueries::PurgeBatch))
      expect(conversation_mute_ids(account)).to be_empty
      expect(conversation_mute_ids(foreign)).to eq([foreign_mute])
    end

    it 'keeps the typed primary-key cursor over an interleaved foreign row' do
      base = 8_400_000
      foreign = Fabricate(:account)
      seed_conversation_mutes(account, 500, base)
      foreign_mute = create_conversation_mute(foreign, Fabricate(:conversation, id: base + 500))
      seed_conversation_mutes(account, 502, base + 501)

      events = qsql_events { described_class.purge(account.id) }

      expect(events).to eq([
                             ['NativeConversationMuteQueries::PurgeFirstBatchIds', 1000],
                             ['NativeConversationMuteQueries::PurgeBatch', 1000],
                             ['NativeConversationMuteQueries::PurgeNextBatchIds', 2],
                             ['NativeConversationMuteQueries::PurgeBatch', 2],
                           ])
      expect(conversation_mute_ids(account)).to be_empty
      expect(conversation_mute_ids(foreign)).to eq([foreign_mute])
    end
  end

  describe 'concurrent unique insert', :clean_committed_records, use_transactional_tests: false do
    let(:account) { Fabricate(:account) }
    let(:conversation) { Fabricate(:conversation) }

    # Holds an uncommitted row on the unique pair until the muting statement is
    # visibly blocked, then commits so the loser sees the same race stock did.
    def start_racer(account, conversation)
      ready = Queue.new
      commit = Queue.new
      thread = Thread.new do
        ApplicationRecord.connection_pool.with_connection do |connection|
          connection.execute('BEGIN')
          id = connection.select_value(<<~SQL.squish)
            INSERT INTO conversation_mutes (account_id, conversation_id)
            VALUES (#{account.id}, #{conversation.id})
            RETURNING id
          SQL
          ready << id
          commit.pop
          connection.execute('COMMIT')
          id
        end
      end
      [thread, ready.pop, commit]
    end

    def commit_when_blocked(commit)
      Thread.new do
        blocked = wait_for_lock_waiter
        commit << true
        blocked
      end
    end

    it 'returns the winner row without a duplicate or an extra sequence value' do
      racer, racer_id, commit = start_racer(account, conversation)
      sequence = conversation_mute_sequence
      monitor = commit_when_blocked(commit)

      record = described_class.mute(account.id, conversation)

      expect(monitor.value).to be(true)
      expect(racer.value).to eq(racer_id)
      expect(record.id).to eq(racer_id)
      expect(conversation_mute_rows(account, conversation)).to eq([[racer_id, account.id, conversation.id]])
      expect(conversation_mute_sequence).to eq(sequence + 1)
    end

    it 'recovers the winner with FOR UPDATE inside a caller transaction' do
      racer, racer_id, commit = start_racer(account, conversation)
      monitor = commit_when_blocked(commit)

      record = nil
      ActiveRecord::Base.transaction do
        record = described_class.mute(account.id, conversation)

        locked = Thread.new do
          ApplicationRecord.connection_pool.with_connection do |connection|
            connection.select_value("SELECT id FROM conversation_mutes WHERE id = #{racer_id} FOR UPDATE NOWAIT")
          rescue ActiveRecord::StatementInvalid
            :locked
          end
        end
        expect(locked.value).to eq(:locked)
      end

      expect(monitor.value).to be(true)
      expect(racer.value).to eq(racer_id)
      expect(record.id).to eq(racer_id)
      expect(conversation_mute_rows(account, conversation)).to eq([[racer_id, account.id, conversation.id]])
    end
  end
end
