# frozen_string_literal: true

module QsqlReadFallback
  def self.eligible_error?(error)
    error = error.cause if error.is_a?(ActiveRecord::StatementInvalid)

    case error
    when Qsql::SchemaMismatch, PG::InvalidSqlStatementName, PG::DuplicatePstatement, PG::QueryCanceled
      true
    else
      false
    end
  end
end
