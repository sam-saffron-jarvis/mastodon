# frozen_string_literal: true

module StatusSearchSource
  module Queries
    extend Qsql::Queries

    fragment :kept_original, 's.deleted_at IS NULL AND s.reblog_of_id IS NULL'
    fragment :public_original, '{kept_original} AND s.visibility = 0'
    fragment :public_indexable, '{public_original} AND a.indexable'

    PublicCandidateIds = column <<~SQL
      SELECT s.id FROM statuses s JOIN accounts a ON a.id = s.account_id
      WHERE {public_indexable} /*after*/
      ORDER BY s.id ASC LIMIT :limit
    SQL
    PublicCandidateIds.optional(:after, 'AND s.id > :after_id')

    PublicDocuments = many <<~SQL
      SELECT s.* FROM statuses s JOIN accounts a ON a.id = s.account_id
      WHERE {public_indexable} /*ids*/
      ORDER BY s.id ASC
    SQL
    PublicDocuments.optional(:ids, 'AND s.id = ANY(:ids::bigint[])')

    # Account-wide opt-in already checks indexability on the primary. Its
    # replica scan must not depend on that author flag having replicated yet.
    AccountPublicDocuments = many <<~SQL
      SELECT s.* FROM statuses s WHERE s.account_id = :account_id AND s.id > :after_id
        AND {public_original}
      ORDER BY s.id ASC LIMIT :limit
    SQL

    PrivateDocuments = many <<~SQL
      SELECT s.*,
             ARRAY(SELECT m.account_id FROM mentions m INNER JOIN accounts a ON a.id = m.account_id
                   WHERE m.status_id = s.id AND NOT m.silent AND a.domain IS NULL ORDER BY m.id) AS local_mentioned_ids,
             ARRAY(SELECT b.account_id FROM statuses b INNER JOIN accounts a ON a.id = b.account_id
                   WHERE b.reblog_of_id = s.id AND b.deleted_at IS NULL AND a.domain IS NULL) AS local_reblogged_ids,
             ARRAY(SELECT f.account_id FROM favourites f INNER JOIN accounts a ON a.id = f.account_id
                   WHERE f.status_id = s.id AND a.domain IS NULL) AS local_favouriter_ids,
             ARRAY(SELECT b.account_id FROM bookmarks b INNER JOIN accounts a ON a.id = b.account_id
                   WHERE b.status_id = s.id AND a.domain IS NULL) AS local_bookmarker_ids,
             ARRAY(SELECT a.id FROM accounts a INNER JOIN poll_votes v ON a.id = v.account_id
                   WHERE v.poll_id = s.poll_id AND a.domain IS NULL GROUP BY a.id) AS local_poll_voter_ids
      FROM statuses s
      WHERE {kept_original} /*ids*/
      ORDER BY s.id ASC
    SQL
    PrivateDocuments.optional(:ids, 'AND s.id = ANY(:ids::bigint[])')

    # Candidate discovery only. The Chewy reload decides who may search each document.
    LocalCandidateRows = many <<~SQL
      SELECT statuses.id, COALESCE(statuses.reblog_of_id, statuses.id) AS status_id
      FROM statuses
      WHERE statuses.deleted_at IS NULL AND (statuses.local = :local OR statuses.uri IS NULL) /*after*/
      ORDER BY statuses.id ASC LIMIT :limit
    SQL
    LocalCandidateRows.optional(:after, 'AND statuses.id > :after_id')

    LocalMentionRows = many <<~SQL
      SELECT m.id, m.status_id FROM mentions m
      JOIN accounts a ON a.id = m.account_id
      WHERE a.domain IS NULL AND NOT m.silent /*after*/
      ORDER BY m.id ASC LIMIT :limit
    SQL
    LocalMentionRows.optional(:after, 'AND m.id > :after_id')
  end
end
