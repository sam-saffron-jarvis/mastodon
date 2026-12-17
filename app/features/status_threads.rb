# frozen_string_literal: true

module StatusThreads
  # Bulk lookup uses the same visibility policy as thread members, but the
  # API returns kept posts in descending status order, not request order.
  def self.lookup(ids, viewer)
    visible_rows(ids.filter_map { |id| Status.cast_id(id) }.sort.reverse!, viewer)
  end

  def self.ancestors(status, viewer, limit:)
    return [] unless status.in_reply_to_id

    visible_rows(ancestor_ids(status, limit), viewer)
  end

  def self.descendants(status_id, viewer, limit:, depth: nil)
    descendants_from_ids(status_id, descendant_ids(status_id, limit:, depth:), viewer)
  end

  # Ancestor and descendant walks are independent once the root is known.
  # Load both paths in one round trip when the ancestor cache misses.
  def self.context(status, viewer, ancestor_limit:, descendant_limit:, descendant_depth:)
    unless status.in_reply_to_id
      return [[], descendants(status.id, viewer, limit: descendant_limit, depth: descendant_depth)]
    end

    key = "ancestors:#{status.id}"
    cached = Rails.cache.fetch(key)
    if cached && cached[:limit] >= ancestor_limit
      return [visible_rows(cached[:ids].last(ancestor_limit), viewer),
              descendants(status.id, viewer, limit: descendant_limit, depth: descendant_depth)]
    end

    path, descendant_path = HomeTimelineDatabase.with do |db|
      ancestor_result, descendant_result = db.pipeline do |batch|
        [batch.call(NativeStatusContextQueries::Ancestors, parent_id: status.in_reply_to_id, limit: ancestor_limit),
         batch.call(NativeStatusContextQueries::Descendants, id: status.id, limit: descendant_limit&.next, depth: descendant_depth&.next)]
      end
      [ancestor_result.value, descendant_result.value]
    end
    ids = path.reverse!.tap { |ancestor_path| Rails.cache.write(key, limit: ancestor_limit, ids: ancestor_path) }
    [visible_rows(ids, viewer), descendants_from_ids(status.id, descendant_path, viewer)]
  end

  def self.ancestor_ids(status, limit)
    key = "ancestors:#{status.id}"
    cached = Rails.cache.fetch(key)
    return cached[:ids].last(limit) if cached && cached[:limit] >= limit

    HomeTimelineDatabase.with do |db|
      NativeStatusContextQueries::Ancestors.call(db, parent_id: status.in_reply_to_id, limit:)
    end.reverse!.tap { |path| Rails.cache.write(key, limit:, ids: path) }
  end
  private_class_method :ancestor_ids

  def self.descendant_ids(status_id, limit:, depth:)
    HomeTimelineDatabase.with do |db|
      NativeStatusContextQueries::Descendants.call(db, id: status_id, limit: limit&.next, depth: depth&.next)
    end
  end
  private_class_method :descendant_ids

  def self.descendants_from_ids(status_id, ids, viewer)
    statuses = visible_rows(ids - [status_id], viewer)
    self_replies, other_replies = statuses.partition { |status| status.in_reply_to_account_id == status.account_id }
    self_replies + other_replies
  end
  private_class_method :descendants_from_ids

  def self.visible_rows(ids, viewer)
    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      members = NativeStatusContextQueries::MemberStatuses.call(db, ids:, viewer_id: viewer&.id, viewer_domain: viewer&.domain)
      preload_viewer_relations(db, viewer, members.values) if viewer
      # Do not refetch these by ID. An edit made after the visibility check
      # might replace a public post with the text of a private one.
      ids.uniq.filter_map { |id| members[id] if members[id]&.allowed }
    end
  end
  private_class_method :visible_rows

  # Stock replaces these maps after each walk, before removing invisible
  # members. The quote serializer installs its own map before checking a quote.
  def self.preload_viewer_relations(db, viewer, members)
    ids = members.map(&:account_id).uniq
    domains = members.filter_map(&:account_domain).uniq
    viewer.use_preloaded_relations!(Relationships::Reads.post_authors(db, viewer.id, ids, domains))
  end
  private_class_method :preload_viewer_relations
end
