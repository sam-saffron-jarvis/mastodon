# frozen_string_literal: true

module AppealQueries
  extend Qsql::Queries

  COLUMNS = 'id, account_id, account_warning_id, approved_at, approved_by_account_id, rejected_at, rejected_by_account_id, text, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM appeals WHERE id = :id LIMIT 1"
  FindByAccountWarningId = one "SELECT #{COLUMNS} FROM appeals WHERE account_warning_id = :account_warning_id ORDER BY id ASC LIMIT 1"
  ByAccountWarningId = many "SELECT #{COLUMNS} FROM appeals WHERE account_warning_id = :account_warning_id ORDER BY id ASC"
  All = many "SELECT #{COLUMNS} FROM appeals ORDER BY id ASC"
  First = one "SELECT #{COLUMNS} FROM appeals ORDER BY id ASC LIMIT 1"
  Last = one "SELECT #{COLUMNS} FROM appeals ORDER BY id DESC LIMIT 1"

  fragment :state_scope, 'FROM appeals WHERE TRUE /*state*/'
  InState = many "SELECT #{COLUMNS} {state_scope} ORDER BY id ASC"
  ReviewPage = many "SELECT #{COLUMNS} {state_scope} ORDER BY id DESC LIMIT :limit OFFSET :offset"
  Count = value 'SELECT COUNT(*) {state_scope}'
  [InState, ReviewPage, Count].each do |query|
    query.optional(:approved, state: 'AND approved_at IS NOT NULL')
      .optional(:rejected, state: 'AND rejected_at IS NOT NULL')
      .optional(:pending, state: 'AND approved_at IS NULL AND rejected_at IS NULL')
  end

  FiledByAccount = many "SELECT #{COLUMNS} FROM appeals WHERE account_id = :account_id ORDER BY id ASC"

  Insert = one <<~SQL
    INSERT INTO appeals (account_id, account_warning_id, approved_at, approved_by_account_id, rejected_at, rejected_by_account_id, text, created_at, updated_at)
    VALUES (:account_id, :account_warning_id, :approved_at, :approved_by_account_id, :rejected_at, :rejected_by_account_id, :text, :created_at, :updated_at)
    ON CONFLICT (account_warning_id) DO NOTHING
    RETURNING #{COLUMNS}
  SQL

  Approve = exec <<~SQL
    UPDATE appeals SET approved_at = :approved_at, approved_by_account_id = :approved_by_account_id, updated_at = :updated_at
    WHERE id = :id AND approved_at IS NULL AND rejected_at IS NULL
  SQL

  Reject = exec <<~SQL
    UPDATE appeals SET rejected_at = :rejected_at, rejected_by_account_id = :rejected_by_account_id, updated_at = :updated_at
    WHERE id = :id AND approved_at IS NULL AND rejected_at IS NULL
  SQL

  ReassignAccountId = exec <<~SQL
    UPDATE appeals SET account_id = :value, updated_at = :updated_at WHERE id = :id
  SQL

  Delete = exec 'DELETE FROM appeals WHERE id = :id'
  DeleteByAccountWarningId = exec 'DELETE FROM appeals WHERE account_warning_id = :account_warning_id'
end
