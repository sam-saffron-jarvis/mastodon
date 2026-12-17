# frozen_string_literal: true

class Importer::BaseImporter
  SOURCES = {
    'InstancesIndex' => ['instances', SearchIndexQueries::ExistingInstances],
    'AccountsIndex' => ['accounts', SearchIndexQueries::ExistingAccounts],
    'TagsIndex' => ['tags', SearchIndexQueries::ExistingTags],
    'PublicStatusesIndex' => ['statuses', SearchIndexQueries::ExistingStatuses],
    'StatusesIndex' => ['statuses', SearchIndexQueries::ExistingStatuses],
  }.freeze
  private_constant :SOURCES

  # @param [Integer] batch_size
  # @param [Concurrent::ThreadPoolExecutor] executor
  def initialize(batch_size:, executor:)
    @batch_size = batch_size
    @executor   = executor
    @wait_for   = Concurrent::Set.new
  end

  # Callback to run when a concurrent work unit completes
  # @param [Proc]
  def on_progress(&block)
    @on_progress = block
  end

  # Callback to run when a concurrent work unit fails
  # @param [Proc]
  def on_failure(&block)
    @on_failure = block
  end

  # Reduce resource usage during and improve speed of indexing
  def optimize_for_import!
    Chewy.client.indices.put_settings index: index.index_name, body: { index: { refresh_interval: -1 } }
  end

  # Restore original index settings
  def optimize_for_search!
    Chewy.client.indices.put_settings index: index.index_name, body: { index: { refresh_interval: index.settings_hash[:settings][:index][:refresh_interval] } }
  end

  # Estimate the amount of documents that would be indexed. Not exact!
  # @returns [Integer]
  def estimate!
    table, = SOURCES.fetch(index.name)
    with_source { |db| SearchIndexQueries::EstimatedRows.call(db, relation: table) }.to_i
  end

  # Import data from the database into the index
  def import!
    raise NotImplementedError
  end

  # Remove documents from the index that no longer exist in the database
  def clean_up!
    index.scroll_batches do |documents|
      ids = documents.pluck('_id')
      next if ids.empty?

      existing = existing_ids(ids)
      missing_ids = ids.reject { |id| existing.include?(id.to_s) }
      next if missing_ids.empty?

      in_work_unit(missing_ids) do |deleted_ids|
        bulk = deleted_ids.map { |id| { delete: { _id: id } } }

        Chewy::Index::Import::BulkRequest.new(index).perform(bulk)

        [0, bulk.size]
      end
    end

    wait!
  end

  protected

  def build_bulk_body(to_import)
    # Specialize `Chewy::Index::Import::BulkBuilder#bulk_body` to avoid a few
    # inefficiencies, as none of our fields or join fields and we do not need
    # `BulkBuilder`'s versatility.
    crutches = Chewy::Index::Crutch::Crutches.new index, to_import
    to_import.map { |object| { index: { _id: object.id, data: index.compose(object, crutches, fields: []) } } }
  end

  def in_work_unit(...)
    work_unit = Concurrent::Promises.future_on(@executor, ...)

    work_unit.on_fulfillment!(&@on_progress)
    work_unit.on_rejection!(&@on_failure)
    work_unit.on_resolution! { @wait_for.delete(work_unit) }

    @wait_for << work_unit
  rescue Concurrent::RejectedExecutionError
    sleep(0.1) && retry # Backpressure
  end

  def wait!
    Concurrent::Promises.zip(*@wait_for).wait
  end

  def existing_ids(ids)
    table, query = SOURCES.fetch(index.name)
    requested_ids = if table == 'instances'
                      ids
                    else
                      ids.filter_map { |id| Integer(id.to_s, 10, exception: false) }.select { |id| id.between?(1, (2**63) - 1) }
                    end
    return Set.new if requested_ids.empty?

    with_source { |db| query.call(db, ids: requested_ids) }.to_set(&:to_s)
  end

  def with_source(&block)
    Qsql.source.with(connection_owner: ApplicationRecord, &block)
  end

  def index
    raise NotImplementedError
  end
end
