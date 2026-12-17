# frozen_string_literal: true

# Viewer flags and filters for a preloaded singleton status.
class StatusShowRelationships
  class ReadError < StandardError; end

  attr_reader :favourites_map, :reblogs_map, :mutes_map, :bookmarks_map, :pins_map, :attributes_map

  def initialize(status, account)
    @status = status
    @account = account
    pinnable = status.account_id == account.id && StatusRelationshipsPresenter::PINNABLE_VISIBILITIES.include?(status.visibility)
    flags = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      NativeTimelineRelationshipQueries::StatusFlags.call(
        db,
        viewer_id: account.id,
        status_ids: [status.id],
        # A mute cannot outlive its conversation (cascading foreign key).
        conversation_ids: [status.conversation_id],
        pinnable_status_ids: pinnable ? [status.id] : [],
        kept_boosts_only: true
      )
    end
    maps = flags.group_by(&:first).transform_values { |rows| rows.to_h { |_, id| [id, true] } }
    @favourites_map = maps.fetch('favourite', {})
    @reblogs_map = maps.fetch('reblog', {})
    @mutes_map = maps.fetch('mute', {})
    @bookmarks_map = maps.fetch('bookmark', {})
    @pins_map = maps.fetch('pin', {})
    @attributes_map = {}
  rescue Qsql::SchemaMismatch, PG::Error => e
    raise ReadError, e.message
  end

  def filters_map
    @filters_map ||= { @status.id => FilterCache.apply(FilterCache.for_account(@account.id, home: true), @status) }
  end
end
