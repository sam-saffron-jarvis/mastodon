# frozen_string_literal: true

class NativeStatusContext
  Queries = NativeStatusContextQueries

  attr_reader :id

  def initialize(id, viewer, ancestors_limit:, descendants_limit:, descendants_depth:)
    @id = id
    @viewer_id = viewer&.id
    @viewer_domain = viewer&.domain
    @ancestors_limit = ancestors_limit
    @descendants_limit = descendants_limit
    @descendants_depth = descendants_depth
  end

  def load
    Qsql.with do |db|
      @root = Queries::Root.call(db, id: id, **viewer_binds)
      next :missing unless @root&.allowed

      ancestors, descendants = tree_ids(db)
      # In a malformed cyclic tree the two walks may overlap. Preserve stock.
      next :unsupported if ancestors.include?(id) || ancestors.intersect?(descendants)

      load_page(db, ancestors, descendants) ? :loaded : :unsupported
    end
  end

  def json
    payload = {
      ancestors: @ancestors.map { |status| @page.render(status) },
      descendants: @descendants.map { |status| @page.render(status) },
    }
    ActiveSupport::JSON.encode(payload, escape: false)
  end

  def should_fetch_replies?
    !@root.local && [0, 1].include?(@root.visibility) &&
      @root.created_at <= Status::FETCH_REPLIES_INITIAL_WAIT_MINUTES.ago &&
      (@root.fetched_replies_at.nil? || @root.fetched_replies_at <= Status::FETCH_REPLIES_COOLDOWN_MINUTES.ago)
  end

  private

  def viewer_binds
    { viewer_id: @viewer_id, viewer_domain: @viewer_domain }
  end

  def tree_ids(db)
    key = "ancestors:#{id}" if @root.in_reply_to_id
    cached = Rails.cache.fetch(key) if key
    read_ancestors = key && (cached.nil? || cached[:limit] < @ancestors_limit)

    ancestors, descendants = db.pipeline do |batch|
      [
        (batch.call(Queries::Ancestors, parent_id: @root.in_reply_to_id, limit: @ancestors_limit) if read_ancestors),
        batch.call(Queries::Descendants, id: id, limit: @descendants_limit + 1, depth: @descendants_depth&.next),
      ]
    end

    ancestor_ids = if ancestors
                     ancestors.value.reverse!.tap { |ids| Rails.cache.write(key, limit: @ancestors_limit, ids: ids) }
                   elsif cached
                     cached[:ids].last(@ancestors_limit)
                   else
                     []
                   end
    [ancestor_ids, descendants.value - [id]]
  end

  def load_page(db, ancestor_ids, descendant_ids)
    members = Queries::Members.call(db, ids: ancestor_ids + descendant_ids, **viewer_binds)
    visible_ancestors = ancestor_ids.select { |member| members[member]&.allowed }
    visible_descendants = descendant_ids.filter_map { |member| members[member] if members[member]&.allowed }
    self_replies, other_replies = visible_descendants.partition { |member| member.in_reply_to_account_id == member.account_id }
    visible_descendant_ids = (self_replies + other_replies).map(&:id)

    if visible_ancestors.empty? && visible_descendant_ids.empty?
      @ancestors = @descendants = []
      return true
    end

    ids = [id] + visible_ancestors + visible_descendant_ids
    rows = NativeTimelineQueries::Related.call(db, ids: ids).index_by(&:id)
    return false unless rows.size == ids.size

    @page = NativeTimeline::StatusPage.new(@viewer_id)
    # Stock's last tree walk preloads all kept descendant authors (even those
    # filtered out). The first serialized accepted quote then replaces that map.
    follow_scope = descendant_ids.filter_map { |member| members[member]&.account_id }.uniq if @viewer_id
    return false unless @page.load(db, ids.map { |member| rows.fetch(member) }, follow_scope: follow_scope)

    @ancestors = @page.statuses[1, visible_ancestors.size]
    @descendants = @page.statuses.drop(1 + visible_ancestors.size)
    true
  end
end
