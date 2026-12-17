# frozen_string_literal: true

module ExportSummaryQueries
  extend Qsql::Queries

  Totals = one <<~SQL
    SELECT (SELECT count(*) FROM blocks WHERE account_id = :account_id) AS blocks,
           (SELECT count(*) FROM account_domain_blocks WHERE account_id = :account_id) AS domain_blocks,
           (SELECT count(*) FROM mutes WHERE account_id = :account_id) AS muting,
           (SELECT coalesce(sum(file_file_size), 0) FROM media_attachments WHERE account_id = :account_id) AS storage
  SQL
end
