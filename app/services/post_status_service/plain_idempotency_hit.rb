# frozen_string_literal: true

# A read-only shortcut for an immediate duplicate. Unsupported rows or
# connections leave the caller to perform the same owned, kept Rails find.
class PostStatusService::PlainIdempotencyHit
  class << self
    def find(account, raw_id)
      # Let the association handle any noncanonical or out-of-range Redis value.
      return unless raw_id.is_a?(String) && raw_id.match?(/\A[1-9]\d{0,18}\z/) && (id = raw_id.to_i) < (2**63)
      return unless supported?(account)

      row = HomeTimelineDatabase.with(connection_owner: Status) do |db|
        read(db, account.id, id)
      end
      # Children were checked by the query; this keeps rich text formatting on
      # the normal path too, even when the row has no associated render data.
      return unless row && !row.status.fetch('text').match?(%r{[#@:/]})

      hydrate(row, account)
    end

    private

    def supported?(account)
      return false unless HomeTimelineDatabase.direct_available? && ActiveRecord.default_timezone == :utc && !DatabaseHelper.replica_enabled?
      return false unless Status.current_role == :writing && !Status.current_preventing_writes && Status.current_shard == :default
      return false unless account.instance_of?(Account) && account.persisted? && account.local? && !account.unavailable? && !account.moved?

      pool = Status.connection_pool
      return false if pool.active_connection? || !pool.equal?(ApplicationRecord.connection_pool)
      # Status's built-in default scope only orders and excludes discarded rows.
      return false if Status.current_scope || Status.default_scopes.size != 1 || Status.discard_column != :deleted_at

      [Account, AccountStat, Conversation, Doorkeeper::Application, MediaAttachment, Mention,
       Poll, PreviewCardsStatus, Quote, StatusStat, Tag, TaggedObject].all? do |model|
        model.connection_pool.equal?(pool) && !model.current_scope && !model.default_scopes?
      end
    end

    def read(db, account_id, id)
      NativeStatusCreationQueries::OwnedPlainRetry.call(db, id:, account_id:, visibility: Status.visibilities.fetch('public'))
    rescue Qsql::SchemaMismatch, PG::InvalidSqlStatementName, PG::DuplicatePstatement, PG::QueryCanceled
      pg = db.pg
      raise if pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_IDLE || pg.pipeline_status != PG::PQ_PIPELINE_OFF

      nil
    end

    def hydrate(row, account)
      Status.instantiate(row.status).tap do |status|
        status.association(:account).target = account
        status.association(:conversation).target = row.conversation && Conversation.instantiate(row.conversation)
        status.association(:application).target = row.application && Doorkeeper::Application.instantiate(row.application)
        %i(quote preloadable_poll preview_cards_status).each { |name| status.association(name).target = nil }
        %i(active_mentions media_attachments tagged_objects tags).each { |name| status.association(name).target = [] }
      end
    end
  end
end
