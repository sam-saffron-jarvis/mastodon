# frozen_string_literal: true

# Batch the read-only inputs of the standalone stock serializer.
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
    @direct = HomeTimelineDatabase.direct_available? || HomeTimelineDatabase.ar_free?
    conversation_id = status.conversation&.id
    pinnable = status.account_id == account.id && StatusRelationshipsPresenter::PINNABLE_VISIBILITIES.include?(status.visibility)
    flags = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      rows = NativeTimelineRelationshipQueries::StatusFlags.call(
        db,
        viewer_id: account.id,
        status_ids: [status.id],
        conversation_ids: [conversation_id],
        pinnable_status_ids: pinnable ? [status.id] : [],
        standalone: true
      )
      load_render_snapshot(db) unless preloaded_render
      rows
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

  def load_render_snapshot(db)
    row = NativeStatusCreationQueries::ResponseSnapshot.call(db, account_id: @account.id, status_id: @status.id)
    stat = row.status_stat ? StatusStat.instantiate(row.status_stat.stringify_keys) : StatusStat.new(status_id: @status.id)
    stat.preload_status(@status)
    @status.preload_status_stat(stat)
    if row.account_stat
      account_stat = AccountStat.instantiate(row.account_stat.stringify_keys)
      if @account.respond_to?(:preload_account_stat)
        @account.preload_account_stat(account_stat)
      else
        @account.association(:account_stat).target = account_stat
      end
    end
    @status.preload_active_mentions([]) unless row.active_mentions
    @status.preload_tagged_objects([]) unless row.tagged_objects
    @status.preload_preview_cards_status(nil) unless row.preview_cards_status
    @status.preload_media_attachments([]) unless row.media_attachments
  end
end
