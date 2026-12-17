# frozen_string_literal: true

# Conversation mutes are private to their owner. Lookup uses the original
# pair; only a concurrent unique-index loss can re-read the winning pair.
module ConversationMutes
  BATCH_SIZE = 1000

  Record = Data.define(:id, :account_id, :conversation_id, :destroyed) do
    def destroyed? = destroyed
  end

  class InvalidRecord
    include ActiveModel::Model

    attr_reader :conversation

    def self.model_name = ActiveModel::Name.new(self, nil, 'ConversationMute')
    def self.i18n_scope = :activerecord
  end

  class << self
    def mute(account_id, conversation)
      raise Mastodon::Persistence::RecordNotSaved, 'You cannot call create unless the parent is saved' if account_id.nil?

      row = find_owned(account_id, id_for(conversation))
      return record(row) if row

      if conversation.nil?
        invalid = InvalidRecord.new
        invalid.errors.add(:conversation, :required)
        raise Mastodon::Persistence::RecordInvalid, invalid
      end
      # The create branch requires the association object, even though the
      # initial stock find accepts a primary key. Keep an existing hit intact.
      unless conversation.is_a?(Conversation)
        raise Mastodon::Persistence::AssociationTypeMismatch, "Conversation expected, got #{conversation.class}"
      end

      record(insert(account_id, conversation))
    rescue PG::ForeignKeyViolation => e
      raise Mastodon::Persistence::InvalidForeignKey, "#{e.class}: #{e.message}"
    rescue PG::NotNullViolation => e
      raise Mastodon::Persistence::NotNullViolation, "#{e.class}: #{e.message}"
    end

    # Keep the lookup before the write, so an absent pair doesn't invalidate
    # Rails' request query cache and a concurrent delete retains its result.
    def unmute(account_id, conversation)
      return if account_id.nil?

      row = find_owned(account_id, id_for(conversation))
      return unless row

      with_db { |db| Queries::Delete.call(db, id: row.id) }
      record(row, destroyed: true)
    end

    def muting?(account_id, conversation)
      return false if account_id.nil?

      !with_db { |db| Queries::Exists.call(db, account_id:, conversation_id: id_for(conversation)) }.nil?
    end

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

    # Purge by primary key with one autocommit per batch. Unrelated owners
    # may have interleaved rows; scope both the cursor and the delete.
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

    def find_owned(account_id, conversation_id)
      with_db do |db|
        if conversation_id.nil?
          Queries::OwnedNullConversation.call(db, account_id:)
        else
          Queries::Owned.call(db, account_id:, conversation_id:)
        end
      end
    end

    def insert(account_id, conversation)
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, _transaction|
        conversation.save! if conversation.new_record?
        Queries::Insert.call(db, account_id:, conversation_id: conversation.id)
      end
    rescue PG::UniqueViolation, Mastodon::Persistence::RecordNotUnique
      # Check the same raw lookup key on retry, including an unsaved target's
      # original NULL key when the parent insert was rolled back.
      lookup_id = conversation.id if conversation.persisted?
      row = with_db do |db|
        if lookup_id.nil?
          if ApplicationRecord.current_transaction.open?
            Queries::LockedOwnedNullConversation.call(db, account_id:)
          else
            Queries::OwnedNullConversation.call(db, account_id:)
          end
        elsif ApplicationRecord.current_transaction.open?
          Queries::LockedOwned.call(db, account_id:, conversation_id: lookup_id)
        else
          Queries::Owned.call(db, account_id:, conversation_id: lookup_id)
        end
      end
      raise Mastodon::Persistence::RecordNotFound.new("Couldn't find ConversationMute", 'ConversationMute') unless row

      row
    end

    def with_db(&block)
      Qsql.source.with(connection_owner: ApplicationRecord, &block)
    end

    def record(row, destroyed: false)
      Record.new(id: row.id, account_id: row.account_id, conversation_id: row.conversation_id, destroyed:)
    end

    # Reader predicates accepted primary keys as well as Conversation objects.
    def id_for(conversation)
      conversation.respond_to?(:id) ? conversation.id : conversation
    end
  end
end
