# frozen_string_literal: true

# Batch the read-only inputs of the standalone stock serializer.
# The mutation, visibility/policy, filter cache, and bytes produced by AMS stay
# stock. The controller scopes this to ordinary plain creates and qualifying
# retries; an unexpected quote on a new post still leaves rendering stock.
class NativeWriteStatusRelationships
  class ReadError < StandardError; end

  attr_reader :favourites_map, :reblogs_map, :mutes_map, :bookmarks_map, :pins_map, :attributes_map

  def self.for(status, account)
    return unless status.instance_of?(Status) && status.public_visibility? && !status.reblog? && status.quote.nil?

    new(status, account)
  end

  def initialize(status, account, preloaded_render: false)
    @status = status
    @account = account
    @direct = HomeTimelineDatabase.direct_available? && !DatabaseHelper.replica_enabled? && Status.current_role == :writing &&
              !Status.current_preventing_writes && !Status.connection_pool.active_connection?
    source = @direct ? HomeTimelineDatabase : Qsql.source
    association = status.association(:conversation)
    direct_conversation = @direct && status.reply? && can_preload?(association) && !association.target
    conversation_id = status.conversation&.id unless direct_conversation
    pinnable = status.account_id == account.id && StatusRelationshipsPresenter::PINNABLE_VISIBILITIES.include?(status.visibility)
    flags = source.with(connection_owner: Status) do |db|
      read_for_render(db) do
        # Stock checks for an associated row, not just the inherited ID.
        conversation_id = NativeStatusCreationQueries::ResponseConversationId.call(db, id: status.conversation_id) if direct_conversation && status.conversation_id
        rows = NativeTimelineRelationshipQueries::StatusFlags.call(
          db,
          viewer_id: account.id,
          status_ids: [status.id],
          conversation_ids: [conversation_id],
          pinnable_status_ids: pinnable ? [status.id] : [],
          standalone: true
        )
        load_render_snapshot(db) if !preloaded_render && render_snapshot_supported?
        rows
      end
    end
    maps = flags.group_by(&:first).transform_values { |rows| rows.to_h { |_, id| [id, true] } }
    @favourites_map = maps.fetch('favourite', {})
    @reblogs_map = maps.fetch('reblog', {})
    @mutes_map = maps.fetch('mute', {})
    @bookmarks_map = maps.fetch('bookmark', {})
    @pins_map = maps.fetch('pin', {})
    @attributes_map = {}
  end

  def direct?
    @direct
  end

  def filters_map
    @filters_map ||= { @status.id => matching_filters }
  end

  private

  def matching_filters
    return @account.status_matches_filters(@status) unless @direct

    FilterCache.apply(FilterCache.for_account(@account.id, home: true), @status)
  end

  def render_snapshot_supported?
    @status.association(:account).target.equal?(@account) && !@account.unavailable? &&
      [@status.association(:status_stat), @account.association(:account_stat)].all? { |association| can_preload?(association) }
  end

  def load_render_snapshot(db)
    row = NativeStatusCreationQueries::ResponseSnapshot.call(db, account_id: @account.id, status_id: @status.id)
    install_stat(@status.association(:status_stat), row.status_stat, status: @status)
    install_stat(@account.association(:account_stat), row.account_stat, account: @account)
    preload_empty(:active_mentions, []) unless row.active_mentions
    preload_empty(:tagged_objects, []) unless row.tagged_objects
    preload_empty(:preview_cards_status, nil) unless row.preview_cards_status
    preload_empty(:media_attachments, []) unless row.media_attachments
  end

  def preload_empty(name, value)
    association = @status.association(name)
    # A collection may have unsaved targets even when it has not loaded SQL rows.
    return unless can_preload?(association) && association.target.blank?

    association.target = value
  end

  def can_preload?(association)
    model = association.klass
    !association.loaded? && !model.current_scope && !model.default_scopes? && model.connection_pool.equal?(Status.connection_pool)
  end

  def install_stat(association, attributes, **owner)
    model = association.klass
    stat = if attributes
             model.instantiate(attributes.stringify_keys)
           elsif @direct
             # The stock reader builds a new stats object if no row exists.
             # Set its inverse directly; has_one#build borrows a Rails lease
             # even when there is no previous record to replace.
             model.new(owner)
           end
    association.set_inverse_instance(stat) if stat
    association.target = stat
  end

  def read_for_render(db)
    yield
  rescue Qsql::SchemaMismatch, PG::Error, ActiveRecord::StatementInvalid => e
    raise unless QsqlReadFallback.eligible_error?(e)

    # Rails shares this libpq session and cannot transparently reconnect after
    # qsql has used it. Fall back only from an error confined to the read.
    pg = db.pg
    raise if pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_IDLE || pg.pipeline_status != PG::PQ_PIPELINE_OFF

    raise ReadError, e.message
  end
end
