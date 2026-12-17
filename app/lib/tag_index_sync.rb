# frozen_string_literal: true

module TagIndexSync
  class BulkError < StandardError; end

  module_function

  def enqueue(ids)
    Chewy.strategy.current.update(TagsIndex, ids) if Chewy.enabled?
  end

  def import!(ids)
    ids = ids.filter_map { |id| Tag.cast_id(id) }.uniq
    return if ids.empty?

    records = Tag.read { |db| TagQueries::ListableByIds.call(db, ids: ids) }
                 .map { |row| Tag.instantiate(row.to_h) }
    by_id = records.index_by(&:id)
    crutches = Chewy::Index::Crutch::Crutches.new(TagsIndex, records)
    body = ids.flat_map do |id|
      tag = by_id[id]
      if tag
        [{ index: { _id: id } }, TagsIndex.compose(tag, crutches, fields: [])]
      else
        [{ delete: { _id: id } }]
      end
    end

    result = Chewy.client.bulk(index: TagsIndex.index_name, body: body)
    return unless result['errors']

    # Deleting an already-absent tag is a successful end state. Requeue on
    # everything else by raising before IndexingScheduler removes the IDs.
    failed = result.fetch('items').any? do |item|
      operation, outcome = item.first
      outcome.fetch('status') >= 300 && !(operation == 'delete' && outcome['status'] == 404 && outcome['result'] == 'not_found')
    end
    raise BulkError, 'Elasticsearch did not update every queued tag' if failed
  end
end
