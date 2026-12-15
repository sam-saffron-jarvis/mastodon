# frozen_string_literal: true

module Relationships::Blocks::Lifecycle
  Queries = Relationships::Blocks::Queries

  module_function

  def block!(account, target_account, uri: nil)
    account_id = account.id
    target_account_id = target_account&.id
    unless account_id && target_account_id
      invalid = Block.new(account_id:, target_account_id:)
      invalid.valid?
      raise Mastodon::Persistence::RecordInvalid, invalid
    end

    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
      existing = Queries::ByPair.call(db, account_id:, target_account_id:)
      next block_record(existing, account:, target_account:) if existing

      uri = (uri || ActivityPub::TagManager.instance.generate_uri_for(nil)).to_s
      inserted = Queries::InsertPair.call(db, account_id:, target_account_id:, uri:, now: Time.current.floor(6))
      if inserted
        block_record(inserted, account:, target_account:).tap do |block|
          transaction.after_commit { block.invalidate_caches }
        end
      else
        # The unique key chose a concurrent winner. Read it in a new statement;
        # the INSERT snapshot may not see it. No write is retried.
        winner = Queries::ByPair.call(db, account_id:, target_account_id:) || raise(Mastodon::Persistence::RecordNotFound)
        block_record(winner, account:, target_account:)
      end
    end
  end

  def find_pair(account, target_account)
    row = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      Queries::ByPair.call(db, account_id: account.id, target_account_id: target_account.id)
    end
    block_record(row, account:, target_account:) if row
  end

  def find_by_federation_uri(account, uri)
    return if uri.nil?

    row = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      Queries::ByFederationUri.call(db, account_id: account.id, uri:)
    end
    block_record(row, account:) if row
  end

  def update_federation_uri!(block, uri)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
      updated = Queries::UpdateFederationUri.call(db, id: block.id, account_id: block.account_id, target_account_id: block.target_account_id, uri:, now: Time.current.floor(6))
      transaction.after_commit { block.invalidate_caches } if updated
    end
  end

  def unblock!(account, target_account, expected_block: nil)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
      row = Queries::DeletePair.call(db, account_id: account.id, target_account_id: target_account.id,
                                     expected_id: expected_block&.id, match_uri: !expected_block.nil?, expected_uri: expected_block&.uri)
      next unless row

      block_record(row, account:, target_account:).tap do |block|
        block.mark_destroyed!(transaction)
        transaction.after_commit { block.invalidate_caches }
      end
    end
  end

  def block_record(row, account:, target_account: nil)
    Block.instantiate(row.to_h).tap do |block|
      block.account = account
      block.target_account = target_account if target_account
    end
  end
  private_class_method :block_record
end
