# frozen_string_literal: true

module AccountRelationshipSeveranceEventQueries
  extend Qsql::Queries

  fragment :event_with_details, <<~SQL.squish
    SELECT to_jsonb(e) AS attributes, to_jsonb(details) AS event_details
    FROM account_relationship_severance_events e
    JOIN relationship_severance_events details ON details.id = e.relationship_severance_event_id
  SQL

  Find = one '{event_with_details} WHERE e.id = :id'
  ForAccount = many '{event_with_details} WHERE e.account_id = :account_id'
  FindForAccount = one '{event_with_details} WHERE e.account_id = :account_id AND e.id = :id'
  First = one '{event_with_details} ORDER BY e.id ASC LIMIT 1'

  # Take both counts from the same snapshot as the inserted account event.
  fragment :account_counts, <<~SQL.squish
    FROM (
      SELECT count(*) FILTER (WHERE direction = 0) AS followers_count,
             count(*) FILTER (WHERE direction = 1) AS following_count
      FROM severed_relationships
      WHERE local_account_id = :account_id AND relationship_severance_event_id = :relationship_severance_event_id
    ) counts
  SQL

  Insert = one <<~SQL
    INSERT INTO account_relationship_severance_events (followers_count, following_count, created_at, updated_at, account_id, relationship_severance_event_id)
    SELECT counts.followers_count, counts.following_count, :created_at, :updated_at, :account_id, :relationship_severance_event_id
    {account_counts}
    RETURNING id, followers_count, following_count, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO account_relationship_severance_events (id, followers_count, following_count, created_at, updated_at, account_id, relationship_severance_event_id)
    SELECT :id, counts.followers_count, counts.following_count, :created_at, :updated_at, :account_id, :relationship_severance_event_id
    {account_counts}
    RETURNING id, followers_count, following_count, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE account_relationship_severance_events SET followers_count = :followers_count,
      following_count = :following_count, updated_at = :updated_at, account_id = :account_id,
      relationship_severance_event_id = :relationship_severance_event_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM account_relationship_severance_events WHERE id = :id'
end
