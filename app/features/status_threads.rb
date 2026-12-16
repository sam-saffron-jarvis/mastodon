# frozen_string_literal: true

module StatusThreads
  # Bulk lookup uses the same visibility policy as thread members, but the
  # API returns kept posts in descending status order, not request order.
  def self.lookup(ids, viewer)
    visible_rows(ids.filter_map { |id| Status.cast_id(id) }.sort.reverse!, viewer)
  end

  def self.ancestors(status, viewer, limit:)
    return [] unless status.in_reply_to_id

    key = "ancestors:#{status.id}"
    cached = Rails.cache.fetch(key)
    ids = if cached && cached[:limit] >= limit
            cached[:ids].last(limit)
          else
            HomeTimelineDatabase.with do |db|
              NativeStatusContextQueries::Ancestors.call(db, parent_id: status.in_reply_to_id, limit:)
            end.reverse!.tap { |path| Rails.cache.write(key, limit:, ids: path) }
          end

    visible_rows(ids, viewer)
  end

  def self.descendants(status_id, viewer, limit:, depth: nil)
    ids = HomeTimelineDatabase.with do |db|
      NativeStatusContextQueries::Descendants.call(db, id: status_id, limit: limit&.next, depth: depth&.next)
    end
    statuses = visible_rows(ids - [status_id], viewer)
    self_replies, other_replies = statuses.partition { |status| status.in_reply_to_account_id == status.account_id }
    self_replies + other_replies
  end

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
    maps = %i(following blocked_by blocking muting domain_blocking_by_domain).index_with { {} }
    if members.any?
      NativeTimelineRelationshipQueries::QuoteAuthorFlags.call(db, viewer_id: viewer.id,
                                                                   author_ids: members.map(&:account_id).uniq,
                                                                   domains: members.filter_map(&:account_domain).uniq).each do |kind, id, domain|
        maps.fetch(kind.to_sym)[id || domain] = true
      end
    end
    maps[:blocked_by_scope] = members.map(&:account_id).to_set
    viewer.use_preloaded_relations!(maps)
  end
  private_class_method :preload_viewer_relations
end
