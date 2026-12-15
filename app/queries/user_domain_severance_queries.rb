# frozen_string_literal: true

# Scope cleanup to the actor and the exact domain selected for the block.
module UserDomainSeveranceQueries
  extend Qsql::Queries

  SenderAccounts = many(<<~SQL).optional(:after, 'AND a.id > :after_id')
    SELECT a.id FROM accounts a
    WHERE a.domain = :domain /*after*/
    ORDER BY a.id LIMIT :limit
  SQL

  OutgoingFollows = many(<<~SQL).optional(:after, 'AND f.id > :after_id')
    SELECT f.id, to_jsonb(f) AS follow_attributes, to_jsonb(peer) - 'private_key' AS peer_attributes
    FROM follows f
    JOIN accounts peer ON peer.id = f.target_account_id
    WHERE f.account_id = :account_id AND peer.domain = :domain /*after*/
    ORDER BY f.id LIMIT :limit
  SQL

  IncomingFollows = many(<<~SQL).optional(:after, 'AND f.id > :after_id')
    SELECT f.id, to_jsonb(f) AS follow_attributes, to_jsonb(peer) - 'private_key' AS peer_attributes
    FROM follows f
    JOIN accounts peer ON peer.id = f.account_id
    WHERE f.target_account_id = :account_id AND peer.domain = :domain /*after*/
    ORDER BY f.id LIMIT :limit
  SQL
end
