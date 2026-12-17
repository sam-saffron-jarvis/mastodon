# frozen_string_literal: true

class BulkImportWorker
  include Sidekiq::Worker

  sidekiq_options queue: 'pull', retry: false

  def perform(import_id)
    import = BulkImport.start_scheduled(import_id)
    return if import.nil?

    BulkImportService.new.call(import)
  end
end
