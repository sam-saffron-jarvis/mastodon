# frozen_string_literal: true

module StatusSearchSource
  PUBLIC_VISIBILITY = 0 # statuses.visibility

  module_function

  def each_public_candidate_batch(limit:)
    query = StatusSearchQueries::PublicCandidateIds
    # Match Active Record's LIMIT coercion without changing the batch stop condition.
    sql_limit = limit.to_i
    after_id = nil
    loop do
      ids = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        if after_id.nil?
          query.call(db, visibility: PUBLIC_VISIBILITY, indexable: true, limit: sql_limit)
        else
          query.variant(:after).call(db, visibility: PUBLIC_VISIBILITY, indexable: true, after_id: after_id, limit: sql_limit)
        end
      end
      break if ids.empty?

      # Snapshot the cursor before yielding; the caller owns the batch.
      after_id = ids.last
      full_batch = ids.size == limit
      yield ids
      break unless full_batch
    end
  end
end
