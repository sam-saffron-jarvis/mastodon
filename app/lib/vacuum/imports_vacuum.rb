# frozen_string_literal: true

class Vacuum::ImportsVacuum
  BATCH_SIZE = 1000

  def perform
    prune(BulkImports::Queries::ExpireBatch.variant(:unconfirmed), BulkImport::CONFIRM_PERIOD.ago, state: BulkImport.state_code(:unconfirmed))
    prune(BulkImports::Queries::ExpireBatch, BulkImport::ARCHIVE_PERIOD.ago)
  end

  private

  def prune(query, before, **binds)
    loop do
      ids = BulkImport.write { |db| query.call(db, **binds, before: before.getutc.floor(6), limit: BATCH_SIZE) }
      break if ids.size < BATCH_SIZE
    end
  end
end
