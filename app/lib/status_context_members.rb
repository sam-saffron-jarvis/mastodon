# frozen_string_literal: true

module StatusContextMembers
  RELATIONS = %i(following blocked_by blocking muting domain_blocking_by_domain).freeze
  private_constant :RELATIONS

  def self.load(ids, viewer)
    HomeTimelineDatabase.with do |db|
      members = NativeStatusContextQueries::Members.call(db, ids:, viewer_id: viewer&.id, viewer_domain: viewer&.domain)
      preload_viewer_relations(db, viewer, members.values) if viewer
      kept = ids.select { |id| members[id]&.allowed }
      statuses = HomeStatusPage.load_related(kept)
      kept.filter_map { |id| statuses[id] }
    end
  end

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
