# frozen_string_literal: true

module PollVoteQueries
  extend Qsql::Queries

  Insert = value <<~SQL.squish
    INSERT INTO poll_votes (poll_id, account_id, choice, uri, created_at, updated_at)
    VALUES (:poll_id, :account_id, :choice, :uri, :now, :now) RETURNING id
  SQL

  Exists = value 'SELECT 1 AS present FROM poll_votes WHERE poll_id = :poll_id LIMIT 1'
  Voted = value 'SELECT 1 AS present FROM poll_votes WHERE poll_id = :poll_id AND account_id = :account_id LIMIT 1'
  Duplicate = value <<~SQL.squish
    SELECT 1 AS present FROM poll_votes WHERE poll_id = :poll_id AND account_id = :account_id /*choice*/ /*except_id*/ LIMIT 1
  SQL
  Duplicate.optional(:choice, 'AND choice = :choice').optional(:except_id, 'AND id <> :except_id')

  Choices = column 'SELECT choice FROM poll_votes WHERE poll_id = :poll_id AND account_id = :account_id'
  VoterAccounts = column 'SELECT account_id FROM poll_votes WHERE poll_id = :poll_id'
  DeleteForPoll = exec 'DELETE FROM poll_votes WHERE poll_id = :poll_id'

  LocalVoterIds = column <<~SQL.squish
    SELECT accounts.id FROM accounts INNER JOIN poll_votes ON accounts.id = poll_votes.account_id
    WHERE poll_votes.poll_id = :poll_id AND accounts.domain IS NULL GROUP BY accounts.id
  SQL

  LocalVoterBatch = column <<~SQL.squish
    SELECT accounts.id FROM accounts INNER JOIN poll_votes ON accounts.id = poll_votes.account_id
    WHERE poll_votes.poll_id = :poll_id AND accounts.domain IS NULL /*after*/
    GROUP BY accounts.id ORDER BY accounts.id LIMIT 1000
  SQL
  LocalVoterBatch.optional(:after, 'AND accounts.id > :after_id')

  LocalVotedStatusBatch = many <<~SQL.squish
    SELECT polls.id, polls.status_id FROM polls INNER JOIN poll_votes ON poll_votes.poll_id = polls.id
    WHERE poll_votes.account_id IN (SELECT id FROM accounts WHERE domain IS NULL) /*after*/
    ORDER BY polls.id LIMIT :limit
  SQL
  LocalVotedStatusBatch.optional(:after, 'AND polls.id > :after_id')

  AccountBatch = column <<~SQL.squish
    SELECT id FROM poll_votes WHERE account_id = :account_id /*after*/ ORDER BY id LIMIT 1000
  SQL
  AccountBatch.optional(:after, 'AND id > :after_id')

  Reassign = exec 'UPDATE poll_votes SET account_id = :account_id, updated_at = :now WHERE id = :id'
end
