# frozen_string_literal: true

# Viewer flags and filters for a preloaded singleton status.
class StatusShowRelationships
  class ReadError < StandardError; end

  attr_reader :favourites_map, :reblogs_map, :mutes_map, :bookmarks_map, :pins_map, :attributes_map

  def initialize(status, account)
    @status = status
    @account = account
    @direct = HomeTimelineDatabase.direct_available? || HomeTimelineDatabase.ar_free?
    conversation_id = status.conversation&.id
    pinnable = status.account_id == account.id && StatusRelationshipsPresenter::PINNABLE_VISIBILITIES.include?(status.visibility)
    flags = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      NativeTimelineRelationshipQueries::StatusFlags.call(
        db,
        viewer_id: account.id,
        status_ids: [status.id],
        conversation_ids: [conversation_id],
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
  rescue Qsql::SchemaMismatch, PG::Error => e
    raise ReadError, e.message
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
end
