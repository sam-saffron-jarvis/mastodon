# frozen_string_literal: true

module StatusPins
  module_function

  def pin!(account:, status_id:, created_at: nil)
    Status.write do |db|
      # Serialize the local pin limit across different posts by the same author.
      AccountPersistence::Queries::LockAccount.call(db, id: account.id) if account.local?
      row = StatusGraphQueries::LockStatus.call(db, id: status_id)
      pin = StatusPin.new(account:)
      if row.nil? || row.deleted_at
        pin.errors.add(:status, :required)
        raise Mastodon::Persistence::RecordInvalid, pin
      end

      pin.status = Status.instantiate(row.to_h)
      raise Mastodon::Persistence::RecordInvalid, pin unless pin.valid?

      now = Time.now.utc.floor(6)
      Queries::InsertStatusPin.call(db, account_id: account.id, status_id:, created_at: created_at || now, updated_at: now)
    end
  end

  def unpin(account_id:, status_id:, account: nil, status: nil, db: nil)
    removed = if db
                Mastodon::Persistence.with_pg_errors { Queries::DeleteStatusPin.call(db, account_id:, status_id:) }
              else
                Status.write { |connection| Queries::DeleteStatusPin.call(connection, account_id:, status_id:) }
              end
    return false unless removed

    account ||= Account.find_by(id: account_id)
    if account&.local?
      status ||= Status.find_by(id: status_id)
      account.statuses_cleanup_policy&.invalidate_last_inspected(status, :unpin) if status&.account_id == account_id
    end
    true
  end

  def for_status(status_id)
    Status.read { |db| Queries::StatusPinByStatus.call(db, status_id:) }
  end

  def exists?(account:, status:)
    return false unless account&.id && status&.id

    Status.read { |db| NativeTimelineRelationshipQueries::RenderPinned.call(db, viewer_id: account.id, status_id: status.id) }
  end

  def count_for_account(account_id)
    Status.read { |db| Queries::CountForAccount.call(db, account_id:) }
  end

  def status_ids(account_id)
    Status.read { |db| Queries::StatusPinIdsByAccount.call(db, account_id:) }
  end

  def pinned_statuses(account)
    return [] unless account.persisted?

    rows = Status.read { |db| Queries::PinnedStatusesForAccount.call(db, account_id: account.id) }
    rows.map do |row|
      status = Status.instantiate(row.to_h)
      status.preload_account(account) if status.account_id == account.id
      status
    end
  end
end
