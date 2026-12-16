# frozen_string_literal: true

module StaffNotifications
  class Recipient
    def initialize(row)
      @row = row
    end

    def account_id = @row.account_id
    def settings = @settings ||= UserSettingsSerializer.load(@row.settings)
    def account = @account ||= Account.instantiate(@row.account_attributes)
  end

  def self.active_moderator?(since:)
    role_ids = UserRole.that_can(:manage_reports).map(&:id)
    role_ids.any? && User.read { |db| Queries::ActiveModerator.call(db, role_ids:, cutoff: since) }
  end

  # Preserve the record-returning User API for callers that need writable
  # users. Delivery and scheduler paths use the narrow reads below instead.
  def self.each_user(*privileges, with_accounts:)
    query = with_accounts ? Queries::UsersAndAccounts : Queries::Users
    each_batch(query, *privileges) do |row|
      user = User.instantiate(row.user_attributes)
      user.preload_account(Account.instantiate(row.account_attributes)) if with_accounts
      yield user
    end
  end

  def self.each_account_id(permission)
    each_batch(Queries::AccountIds, permission) { |row| yield row.account_id }
  end

  def self.each_subscriber_id(permission, setting)
    each_batch(Queries::Preferences, permission) do |row|
      yield row.account_id if UserSettingsSerializer.load(row.settings)[setting]
    end
  end

  def self.each_recipient(permission)
    each_batch(Queries::MailRecipients, permission) { |row| yield Recipient.new(row) }
  end

  # Resolve permissions once; release the read lease before any enqueue.
  def self.each_batch(query, *privileges)
    role_ids = UserRole.that_can(*privileges).map(&:id)
    return if role_ids.empty?

    after_id = nil
    loop do
      rows = User.read { |db| query.call(db, role_ids:, after_id:, limit: User::READ_BATCH_SIZE) }
      rows.each { |row| yield row }
      break if rows.size < User::READ_BATCH_SIZE

      after_id = rows.last.id
    end
  end
  private_class_method :each_batch
end
