# frozen_string_literal: true

module QsqlReadFallback
  def self.recoverable?(error, db)
    return false unless eligible_error?(error)

    pg = db.pg
    !pg.finished? && pg.status == PG::CONNECTION_OK && pg.transaction_status == PG::PQTRANS_IDLE && pg.pipeline_status == PG::PQ_PIPELINE_OFF
  end

  def self.eligible_error?(error)
    error = error.cause if error.is_a?(Mastodon::Persistence::StatementInvalid)

    case error
    when Qsql::SchemaMismatch, PG::InvalidSqlStatementName, PG::DuplicatePstatement, PG::QueryCanceled
      true
    else
      false
    end
  end
end
