# frozen_string_literal: true

# == Schema Information
#
# Table name: notification_permissions
#
#  id              :bigint(8)        not null, primary key
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  account_id      :bigint(8)        not null
#  from_account_id :bigint(8)        not null
#
# A permission has no record lifecycle. Only grant, revoke and account
# consolidation write it; the latter needs the old sender as a guard.
module NotificationPermission
  CLEANUP_BATCH_SIZE = 1_000

  module_function

  def grant!(account_id:, from_account_id:)
    raise ArgumentError, 'permission requires both accounts' if account_id.blank? || from_account_id.blank?

    now = Time.current.floor(6)
    transaction do |db|
      NotificationPermissionQueries::Insert.call(db, account_id:, from_account_id:, created_at: now, updated_at: now)
    end
  end

  def reassign_sender!(permission, sender_id)
    transaction do |db|
      NotificationPermissionQueries::Update.call(db, id: permission.id, account_id: permission.account_id,
                                                    previous_sender_id: permission.from_account_id,
                                                    from_account_id: sender_id, updated_at: Time.current.floor(6))
    end
  end

  def find(id)
    read { |db| NotificationPermissionQueries::Find.call(db, id:) } ||
      raise(Mastodon::Persistence::RecordNotFound, "Couldn't find NotificationPermission with 'id'=#{id.inspect}")
  end

  def allowed?(account_id, from_account_id)
    read { |db| !NotificationPermissionQueries::Exists.call(db, account_id:, from_account_id:).nil? }
  end

  def revoke_from_sender(account_id, from_account_id)
    transaction do |db|
      NotificationPermissionQueries::Delete.variant(:account, :from_accounts).call(db, account_id:, from_account_ids: [from_account_id])
    end
  end

  def each_sent_by(from_account_id)
    return enum_for(__method__, from_account_id) unless block_given?

    query = NotificationPermissionQueries::SentBy
    after_id = nil
    loop do
      statement = after_id ? query.variant(:after) : query
      cursor = after_id ? { after_id: } : {}
      page = read { |db| statement.call(db, from_account_id:, limit: CLEANUP_BATCH_SIZE, **cursor) }
      page.each { |row| yield row }
      break if page.size < CLEANUP_BATCH_SIZE

      after_id = page.last.id
    end
  end

  def read(&block)
    Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
  end

  def transaction(&block)
    Mastodon::Persistence.with_pg_errors { Qsql.source.transaction(connection_owner: ApplicationRecord, &block) }
  end

  private_class_method :read, :transaction
end
