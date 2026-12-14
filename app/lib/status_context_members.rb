# frozen_string_literal: true

module StatusContextMembers
  RELATIONS = %i(following blocked_by blocking muting domain_blocking_by_domain).freeze
  private_constant :RELATIONS

  def self.load(ids, viewer)
    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      members = NativeStatusContextQueries::MemberStatuses.call(db, ids:, viewer_id: viewer&.id, viewer_domain: viewer&.domain)
      preload_viewer_relations(db, viewer, members.values) if viewer
      # Materialize the same row that passed visibility, not a newer version
      # fetched by ID after the status may have been edited or made private.
      ids.uniq.filter_map do |id|
        member = members[id]
        Status.instantiate(member.to_h.stringify_keys.except('allowed', 'account_domain')) if member&.allowed
      end
    end
  end

  # Stock replaces these maps after each walk, before removing invisible
  # members. The quote serializer installs its own map before checking a quote.
  def self.preload_viewer_relations(db, viewer, members)
    maps = RELATIONS.index_with { {} }
    if members.any?
      NativeTimelineRelationshipQueries::QuoteAuthorFlags.call(db, viewer_id: viewer.id,
                                                                   author_ids: members.map(&:account_id).uniq,
                                                                   domains: members.filter_map(&:account_domain).uniq).each do |kind, id, domain|
        maps.fetch(kind.to_sym)[id || domain] = true
      end
    end
    viewer.use_preloaded_relations!(maps)
  end
  private_class_method :preload_viewer_relations
end
