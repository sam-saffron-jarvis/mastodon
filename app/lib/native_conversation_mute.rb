# frozen_string_literal: true

# Replacement for the retired ConversationMute ActiveRecord model. A mute is
# private to its owning account and is keyed by (account_id, conversation_id).
# The table has no timestamps, no validations and no callbacks, so the only
# observable effects are the row itself and the notify/serializer decisions
# callers take from the readers below.
module NativeConversationMute
  Queries = NativeConversationMuteQueries

  # The retired association used ActiveRecord's default in_batches size. The
  # purge must keep the same primary-key batches and one autocommit per batch.
  BATCH_SIZE = 1000

  # The readers callers and specs used on the retired record.
  Record = Data.define(:id, :account_id, :conversation_id, :destroyed) do
    def destroyed? = destroyed
  end

  class << self
    # find_or_create_by!(conversation:): SELECT first, then INSERT inside a
    # savepoint (create_or_find_by!), re-reading the unique-index winner with
    # FOR UPDATE when a transaction is open. A failed INSERT still burns one
    # conversation_mutes_id_seq value, exactly as stock did. An unsaved owner
    # raised RecordNotSaved before SQL, and belongs_to autosave persisted an
    # unsaved conversation before the INSERT.
    def mute(account_id, conversation)
      raise ActiveRecord::RecordNotSaved, 'You cannot call create unless the parent is saved' if account_id.nil?

      conversation = save_conversation(conversation)
      conversation_id = id_for(conversation)
      row = with_db { |db| Queries::Owned.call(db, account_id:, conversation_id:) }
      return record(row) if row

      record(insert(account_id, conversation_id))
    rescue PG::ForeignKeyViolation => e
      raise ActiveRecord::InvalidForeignKey, e.message
    end

    # find_by + destroy!: one owner-scoped DELETE, nil when absent. Two
    # concurrent unmutes still delete at most one row.
    def unmute(account_id, conversation)
      row = with_db { |db| Queries::Unmute.call(db, account_id:, conversation_id: id_for(conversation)) }
      record(row, destroyed: true) if row
    end

    def muting?(account_id, conversation)
      !with_db { |db| Queries::Exists.call(db, account_id:, conversation_id: id_for(conversation)) }.nil?
    end

    # where(conversation_id: ids).where(account_id:).to_h { [id, true] }; an
    # empty list was a false relation and never reached SQL. Stock accepted
    # Account/Conversation objects as well as primary keys in those binds.
    def mutes_map(conversation_ids, account_id)
      return {} if conversation_ids.empty?

      rows = with_db do |db|
        Queries::MutesMap.call(
          db,
          account_id: id_for(account_id),
          conversation_ids: conversation_ids.map { |conversation| id_for(conversation) }
        )
      end
      rows.index_with(true)
    end

    # DeleteAccountService's callback-free association purge. Stock's
    # `association.in_batches.delete_all` reads the owner's primary keys in
    # ascending batches of 1000 and issues one DELETE per batch, each
    # autocommitting when the caller has no transaction. The cursor is the
    # primary key, so a foreign account's interleaved row never moves it.
    def purge(account_id)
      after_id = nil

      loop do
        ids = if after_id.nil?
                with_db { |db| Queries::PurgeFirstBatchIds.call(db, account_id:, limit: BATCH_SIZE) }
              else
                with_db { |db| Queries::PurgeNextBatchIds.call(db, account_id:, after_id:, limit: BATCH_SIZE) }
              end
        break if ids.empty?

        with_db { |db| Queries::PurgeBatch.call(db, account_id:, ids:) }
        break if ids.size < BATCH_SIZE

        after_id = ids.last
      end
    end

    private

    def insert(account_id, conversation_id)
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, _transaction|
        Queries::Insert.call(db, account_id:, conversation_id:)
      end
    rescue PG::UniqueViolation
      row = with_db do |db|
        if ApplicationRecord.lease_connection.transaction_open?
          Queries::LockedOwned.call(db, account_id:, conversation_id:)
        else
          Queries::Owned.call(db, account_id:, conversation_id:)
        end
      end
      raise ActiveRecord::RecordNotFound, "Couldn't find ConversationMute" unless row

      row
    end

    def with_db(&block)
      Qsql.source.with(connection_owner: ApplicationRecord, &block)
    end

    def record(row, destroyed: false)
      Record.new(id: row.id, account_id: row.account_id, conversation_id: row.conversation_id, destroyed:)
    end

    # belongs_to autosaved a new Conversation before create! inserted the mute.
    def save_conversation(conversation)
      return conversation unless conversation.is_a?(Conversation) && conversation.new_record?

      conversation.save!
      conversation
    end

    # The belongs_to association accepted a Conversation (its id) or a primary
    # key. An unsaved conversation yields nil, matching `IS NULL`.
    def id_for(conversation)
      conversation.respond_to?(:id) ? conversation.id : conversation
    end
  end
end
