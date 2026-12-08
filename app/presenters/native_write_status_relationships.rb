# frozen_string_literal: true

# Batch only the scalar relationship checks of the standalone stock serializer.
# The mutation, visibility/policy, filter cache, and bytes produced by AMS stay
# stock. The controller scopes this to ordinary plain creates; an already
# serializer-required quote lookup keeps unexpected quote rows stock as well.
class NativeWriteStatusRelationships
  class ReadError < StandardError; end

  attr_reader :favourites_map, :reblogs_map, :mutes_map, :bookmarks_map, :pins_map, :attributes_map

  def self.for(status, account)
    return unless status.instance_of?(Status) && status.public_visibility? && !status.reblog? && status.quote.nil?

    new(status, account)
  end

  def initialize(status, account)
    @status = status
    @account = account
    # Stock checks the associated conversation, not a dangling status column.
    conversation = status.conversation
    pinnable = status.account_id == account.id && StatusRelationshipsPresenter::PINNABLE_VISIBILITIES.include?(status.visibility)
    flags = Qsql.source.with(connection_owner: Status) do |db|
      read_flags(
        db,
        viewer_id: account.id,
        status_ids: [status.id],
        conversation_ids: [conversation&.id],
        pinnable_status_ids: pinnable ? [status.id] : [],
        standalone: true
      )
    end
    maps = flags.group_by(&:first).transform_values { |rows| rows.to_h { |_, id| [id, true] } }
    @favourites_map = maps.fetch('favourite', {})
    @reblogs_map = maps.fetch('reblog', {})
    @mutes_map = maps.fetch('mute', {})
    @bookmarks_map = maps.fetch('bookmark', {})
    @pins_map = maps.fetch('pin', {})
    @attributes_map = {}
  end

  def filters_map
    @filters_map ||= { @status.id => @account.status_matches_filters(@status) }
  end

  private

  def read_flags(db, **binds)
    NativeTimelineRelationshipQueries::StatusFlags.call(db, **binds)
  rescue Qsql::SchemaMismatch, PG::InvalidSqlStatementName, PG::DuplicatePstatement, PG::QueryCanceled => e
    # Rails shares this libpq session and cannot transparently reconnect after
    # qsql has used it. Fall back only from an error confined to the read.
    pg = db.pg
    raise if pg.finished? || pg.status != PG::CONNECTION_OK || pg.transaction_status != PG::PQTRANS_IDLE || pg.pipeline_status != PG::PQ_PIPELINE_OFF

    raise ReadError, e.message
  end
end
