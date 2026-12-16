# frozen_string_literal: true

class StatusRelationshipsPresenter
  PINNABLE_VISIBILITIES = %w(public unlisted private).freeze
  FLAG_MAPS = {
    'reblog' => :reblogs_map, 'favourite' => :favourites_map, 'bookmark' => :bookmarks_map,
    'mute' => :mutes_map, 'pin' => :pins_map,
  }.freeze
  QUOTE_AUTHOR_KINDS = %i(following blocked_by blocking muting domain_blocking_by_domain).freeze
  private_constant :FLAG_MAPS, :QUOTE_AUTHOR_KINDS

  attr_reader(*FLAG_MAPS.values, :filters_map, :attributes_map)

  def initialize(statuses, current_account_id = nil, batch_flags: false, individually: false, **options)
    @current_account_id = current_account_id
    @batch_flags = batch_flags
    @individually = individually

    # Keeping a reference to @statuses is ok since `StatusRelationshipsPresenter`
    # basically never outlives the statuses collection it is passed
    @statuses = statuses

    maps = FLAG_MAPS.values.index_with { {} }
    @filters_map = {}
    @attributes_map = {}
    maps.each { |name, flags| instance_variable_set(:"@#{name}", flags) }
    return if current_account_id.nil?

    status_ids, conversation_ids, pinnable_status_ids, filter_inputs = page_inputs(statuses)
    @filters_map = build_filters_map(filter_inputs).merge(options[:filters_map] || {})
    read_flags(status_ids, conversation_ids, pinnable_status_ids).each { |kind, id| maps.fetch(FLAG_MAPS.fetch(kind))[id] = true }
    copy_original_flags if individually
    maps.each { |name, flags| flags.merge!(options[name] || {}) }
    @attributes_map = options[:attributes_map] || {}
  end

  # The first visible quote has installed the rendering viewer's relations.
  # Doing that eagerly would also change the follow snapshot used to render
  # accounts that appear *before* the first quote in the response.
  def preload_quote_bodies!(viewer, render_media:)
    @quote_bodies_loaded ||= HomeStatusPage.preload_render_quotes(@statuses, viewer, render_media:)
  end

  def preload_quote_author_relations!(viewer)
    # Read on the rendering role, not on the replica that chose the page.
    ids, domains = quote_author_scope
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

  # GET /statuses asks the same questions as a single status for each row.
  # The wrapper uses its own conversation but the original's interactions.
  def copy_original_flags
    @statuses.each do |post|
      next unless post.reblog?

      [favourites_map, bookmarks_map, reblogs_map].each do |flags|
        flags[post.id] = post.proper && flags[post.proper.id]
      end
    end
  end

  def quote_author_scope
    @quote_author_scope ||= begin
      ids, domains = Set.new, Set.new
      @statuses.compact.each do |status|
        author = status.account
        proper = status.proper
        [author, (proper.account if proper && !proper.equal?(status)), proper&.quote&.quoted_account].each do |account|
          next unless account

          ids.add(account.id)
          domains.add(account.domain)
        end
      end
      [ids.to_a, domains.to_a]
    end
  end

  def load_quote_author_relations(viewer_id, author_ids, domains)
    maps = QUOTE_AUTHOR_KINDS.index_with { {} }
    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      NativeTimelineRelationshipQueries::QuoteAuthorFlags.call(db, viewer_id:, author_ids:, domains: domains.compact).each do |kind, id, domain|
        maps.fetch(kind.to_sym)[id || domain] = true
      end
    end
    maps
  end

  def page_inputs(statuses)
    # Resolve the immediate graph before filter or flag reads. Do not walk
    # nested targets here: the shallow serializer authorizes them at render.
    page = statuses.filter_map do |status|
      proper = status&.proper
      [status, proper] if proper
    end
    quotes = page.map { |_, proper| proper.quote }
    ids, conversations, pins = Array.new(3) { Set.new }
    filter_inputs = {}
    page.zip(quotes) do |(status, proper), quote|
      target = quote&.quoted_status
      ids.add(status.id).add(status.reblog_of_id).add(quote&.quoted_status_id)
      conversations.add(status.conversation_id) if @individually
      conversations.add(proper.conversation_id).add(target&.conversation_id)
      pins.add(proper.id) if pinnable?(proper)
      pins.add(target.id) if target && pinnable?(target)

      filter_inputs[status.id || status] ||= status
      filter_inputs[proper.id || proper] ||= proper if @individually
      filter_inputs[target.id || target] ||= target if target
    end
    ids.delete(nil)
    conversations.delete(nil)
    pins.delete(nil)
    [ids.to_a, conversations.to_a, pins.to_a, filter_inputs.values]
  end

  def pinnable?(status)
    status.account_id == @current_account_id && PINNABLE_VISIBILITIES.include?(status.visibility)
  end

  def read_flags(status_ids, conversation_ids, pinnable_status_ids)
    return [] if status_ids.empty? && (@batch_flags || (conversation_ids.empty? && pinnable_status_ids.empty?))

    source = @batch_flags ? HomeTimelineDatabase : Qsql.source
    source.with(connection_owner: ApplicationRecord) do |db|
      # List flags still count discarded boosts until removal, unlike show.
      NativeTimelineRelationshipQueries::StatusFlags.call(db, viewer_id: @current_account_id,
                                                             status_ids:, conversation_ids:, pinnable_status_ids:, standalone: @individually)
    end
  end

  def build_filters_map(statuses)
    return {} if statuses.empty?

    active_filters = FilterCache.for_account(@current_account_id, home: @batch_flags)
    HomeStatusPage.preload_filter_inputs(statuses) if @batch_flags && active_filters.any? { |_, rules| rules[:keywords] }
    # Two boosts may share a proper status, but two snapshots of an ID need
    # not have the same content. Cache formatting by object identity only.
    text = {}.compare_by_identity
    statuses.each_with_object({}) do |status, matches|
      filters = FilterCache.apply(active_filters, status) { |proper| text.fetch(proper) { text[proper] = proper.searchable_text } }
      next if filters.empty?

      matches[status.id] = filters
      matches[status.reblog_of_id] = filters if status.reblog? && !@individually
    end
  end
end
