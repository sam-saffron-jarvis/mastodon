# frozen_string_literal: true

module FederationReplies
  module OutboxSelfReplies
    module_function

    def load(statuses, limit:)
      ids = statuses.reject(&:reblog?).map(&:id)
      return {} if ids.empty?

      replies = Status.read { |db| Queries::OutboxSelfReplies.call(db, ids:, limit:) }
      ids.index_with { |id| replies.fetch(id, []).map { |reply| [reply.id, reply.uri] } }
    end
  end
end
