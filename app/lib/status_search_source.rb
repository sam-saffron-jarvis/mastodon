# frozen_string_literal: true

module StatusSearchSource
  module_function

  def each_public_candidate_batch(limit:)
    query = Queries::PublicCandidateIds
    # Match Active Record's LIMIT coercion without changing the batch stop condition.
    sql_limit = limit.to_i
    after_id = nil
    loop do
      ids = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        if after_id.nil?
          query.call(db, limit: sql_limit)
        else
          query.variant(:after).call(db, after_id: after_id, limit: sql_limit)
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

  def public_documents(ids: nil)
    documents(Queries::PublicDocuments, ids)
  end

  def private_documents(ids: nil)
    documents(Queries::PrivateDocuments, ids)
  end

  def each_account_public_document_batch(account_id, limit:)
    after_id = 0
    loop do
      rows = Status.read { |db| Queries::AccountPublicDocuments.call(db, account_id:, after_id:, limit:) }
      break if rows.empty?

      after_id = rows.last.id
      yield rows.map { |row| Status.instantiate(row.to_h) }
      break if rows.length < limit
    end
  end

  def documents(query, ids)
    return [] if ids == []

    rows = Status.read { |db| ids ? query.variant(:ids).call(db, ids:) : query.call(db) }
    rows.map { |row| Status.instantiate(row.to_h) }
  end
  private_class_method :documents
end
