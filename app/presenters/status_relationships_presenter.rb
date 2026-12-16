# frozen_string_literal: true

class StatusRelationshipsPresenter
  PINNABLE_VISIBILITIES = %w(public unlisted private).freeze
  FLAG_KINDS = %w(reblog favourite bookmark mute pin).freeze
  QUOTE_AUTHOR_KINDS = %i(following blocked_by blocking muting domain_blocking_by_domain).freeze
  private_constant :FLAG_KINDS, :QUOTE_AUTHOR_KINDS

  attr_reader :reblogs_map, :favourites_map, :mutes_map, :pins_map,
              :bookmarks_map, :filters_map, :attributes_map

  def initialize(statuses, current_account_id = nil, batch_flags: false, **options)
    @current_account_id = current_account_id
    @batch_flags = batch_flags

    # Keeping a reference to @statuses is ok since `StatusRelationshipsPresenter`
    # basically never outlives the statuses collection it is passed
    @statuses = statuses

    if current_account_id.nil?
      @preloaded_account_relations = {}
      @filters_map     = {}
      @reblogs_map     = {}
      @favourites_map  = {}
      @bookmarks_map   = {}
      @mutes_map       = {}
      @pins_map        = {}
      @attributes_map  = {}
    else
      @preloaded_account_relations = nil

      statuses            = statuses.compact.select(&:proper)
      status_ids          = statuses.flat_map { |s| [s.id, s.reblog_of_id, s.proper.quote&.quoted_status_id] }.uniq.compact
      conversation_ids    = statuses.flat_map { |s| [s.proper.conversation_id, s.proper.quote&.quoted_status&.conversation_id] }.uniq.compact
      pinnable_status_ids = statuses.flat_map { |s| [s.proper, s.proper.quote&.quoted_status] }.compact.filter_map { |s| s.id if s.account_id == current_account_id && PINNABLE_VISIBILITIES.include?(s.visibility) }

      # The page and a quote can represent the same post with different
      # classes. Keep the first snapshot in page order, as for two Statuses.
      inputs = statuses.flat_map { |s| [s, s.proper.quote&.quoted_status] }.compact
      inputs = inputs.uniq { |post| post.id || post }
      @filters_map = build_filters_map(inputs, current_account_id).merge(options[:filters_map] || {})
      flags = if batch_flags
                load_flags(status_ids, conversation_ids, pinnable_status_ids, current_account_id)
              else
                [Status.reblogs_map(status_ids, current_account_id),
                 Status.favourites_map(status_ids, current_account_id),
                 Status.bookmarks_map(status_ids, current_account_id),
                 Status.mutes_map(conversation_ids, current_account_id),
                 Status.pins_map(pinnable_status_ids, current_account_id)]
              end
      @reblogs_map, @favourites_map, @bookmarks_map, @mutes_map, @pins_map = flags
      @reblogs_map    = @reblogs_map.merge(options[:reblogs_map] || {})
      @favourites_map = @favourites_map.merge(options[:favourites_map] || {})
      @bookmarks_map  = @bookmarks_map.merge(options[:bookmarks_map] || {})
      @mutes_map      = @mutes_map.merge(options[:mutes_map] || {})
      @pins_map       = @pins_map.merge(options[:pins_map] || {})
      @attributes_map = options[:attributes_map] || {}
    end
  end

  # The first visible quote has installed the rendering viewer's relations.
  # Doing that eagerly would also change the follow snapshot used to render
  # accounts that appear *before* the first quote in the response.
  def preload_quote_bodies!(viewer, render_media:)
    @quote_bodies_loaded ||= HomeStatusPage.preload_render_quotes(@statuses, viewer, render_media:)
  end

  # This one is currently on-demand as it is only used for quote posts
  def authoring_accounts
    @authoring_accounts ||= @statuses.compact.flat_map { |s| [s.account, s.proper&.account, s.proper&.quote&.quoted_account] }.uniq.compact
  end

  def preload_quote_author_relations!(viewer)
    # Read on the rendering role, not on the replica that chose the page.
    ids = @author_ids ||= authoring_accounts.map(&:id).uniq
    domains = @author_domains ||= authoring_accounts.map(&:domain).uniq
    relations = if @batch_flags && viewer.id == @current_account_id
                  @quote_author_relations ||= load_quote_author_relations(viewer.id, ids, domains)
                else
                  viewer.relations_map(ids, domains)
                end
    # A nested quote can have an author outside this page. Missing from
    # the incoming-block query does not mean that author permits access.
    relations[:blocked_by_scope] ||= ids.to_set
    viewer.use_preloaded_relations!(relations)
  end

  private

  def load_quote_author_relations(viewer_id, author_ids, domains)
    maps = QUOTE_AUTHOR_KINDS.index_with { {} }
    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      NativeTimelineRelationshipQueries::QuoteAuthorFlags.call(db, viewer_id:, author_ids:, domains: domains.compact).each do |kind, id, domain|
        maps.fetch(kind.to_sym)[id || domain] = true
      end
    end
    maps
  end

  def load_flags(status_ids, conversation_ids, pinnable_status_ids, viewer_id)
    maps = Array.new(5) { {} }
    return maps if status_ids.empty?

    rows = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      NativeTimelineRelationshipQueries::StatusFlags.call(db, viewer_id:, status_ids:, conversation_ids:, pinnable_status_ids:, standalone: false)
    end
    rows.each do |kind, id|
      maps.fetch(FLAG_KINDS.index(kind))[id] = true
    end
    maps
  end

  def build_filters_map(statuses, current_account_id)
    active_filters = FilterCache.for_account(current_account_id, home: @batch_flags)
    HomeStatusPage.preload_filter_inputs(statuses) if @batch_flags && active_filters.any? { |_, rules| rules[:keywords] }

    @filters_map = statuses.each_with_object({}) do |status, h|
      filter_matches = FilterCache.apply(active_filters, status)

      unless filter_matches.empty?
        h[status.id] = filter_matches
        h[status.reblog_of_id] = filter_matches if status.reblog?
      end
    end
  end
end
