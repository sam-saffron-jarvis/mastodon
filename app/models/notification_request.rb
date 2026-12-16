# frozen_string_literal: true

# == Schema Information
#
# Table name: notification_requests
#
#  id                  :bigint(8)        not null, primary key
#  notifications_count :bigint(8)        default(0), not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  account_id          :bigint(8)        not null
#  from_account_id     :bigint(8)        not null
#  last_status_id      :bigint(8)
#

class NotificationRequest
  include StatusGraph::Record

  MAX_MEANINGFUL_COUNT = 100
  CLEANUP_BATCH_SIZE = 1_000

  I = ActiveModel::Type::Integer.new(limit: 8)

  attribute :id, I
  attribute :notifications_count, I, default: 0
  attribute :created_at, StatusGraph::Record::TimeType.new
  attribute :updated_at, StatusGraph::Record::TimeType.new
  attribute :account_id, I
  attribute :from_account_id, I
  attribute :last_status_id, I

  validate :associated_records_present

  class << self
    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| NotificationRequestQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find NotificationRequest with 'id'=#{id.inspect}"
    end

    def create(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save!
      record
    end

    def exists?(id)
      cast = cast_id(id)
      cast ? !read { |db| NotificationRequestQueries::Exists.call(db, id: cast) }.nil? : false
    end

    def count
      read { |db| NotificationRequestQueries::Count.call(db) }
    end

    def destroy_for_account(account_id)
      each_batch(NotificationRequestQueries::OwnedBatch, account_id:) do |rows|
        rows.each { |row| from_row(row).destroy }
      end
    end

    def each_sent_by(from_account_id)
      return enum_for(__method__, from_account_id) unless block_given?

      each_batch(NotificationRequestQueries::SenderBatch, from_account_id:) do |rows|
        rows.each { |row| yield from_row(row) }
      end
    end

    def from_row(row)
      instantiate(
        id: row.id,
        notifications_count: row.notifications_count,
        created_at: row.created_at,
        updated_at: row.updated_at,
        account_id: row.account_id,
        from_account_id: row.from_account_id,
        last_status_id: row.last_status_id
      )
    end

    private

    def each_batch(query, **scope)
      before_id = nil
      loop do
        statement = before_id ? query.variant(:before) : query
        binds = before_id ? scope.merge(before_id:) : scope
        rows = read { |db| statement.call(db, **binds, limit: CLEANUP_BATCH_SIZE) }
        break if rows.empty?

        yield rows
        break if rows.size < CLEANUP_BATCH_SIZE

        before_id = rows.last.id
      end
    end
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def from_account=(value)
    @from_account = value
    self.from_account_id = value&.id
  end

  def last_status=(value)
    @last_status = value
    self.last_status_id = value&.id
  end

  def preload_last_status(status)
    @last_status = status
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def from_account
    return @from_account if defined?(@from_account)

    @from_account = from_account_id && Account.find_by(id: from_account_id)
  end

  def last_status
    return @last_status if defined?(@last_status)

    @last_status = last_status_id && Status.find_by(id: last_status_id)
  end

  def reconsider_existence!
    write { |db| reconcile_after_removal(db) }
  end

  # The caller holds the notification lock first. Count in a new statement
  # after waiting for the request, so concurrent dismissals are visible.
  def reconcile_after_removal(db)
    locked = write_request(db, lock_only: true, replace_last_status: false)
    return unless locked

    assign_row(locked)
    prepare_notifications_count
    if notifications_count.zero?
      delete_request(db)
      mark_destroyed
      return true
    end

    # A deleted preview can leave last_status_id NULL. Refresh the count
    # without validating or replacing that unrelated association.
    assign_row(write_request(db, replace_last_status: false))
    true
  end

  def save(validate: true)
    save_associated_records!
    prepare_notifications_count
    return false if validate && !valid?

    @new_record ? insert_record : update_record
    true
  end

  def save!
    save || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def update!(attributes = {})
    attributes.each { |key, value| public_send(:"#{key}=", value) }
    save!
  end

  def reassign_sender!(sender_id)
    previous_sender_id = from_account_id
    self.from_account_id = sender_id
    remove_instance_variable(:@from_account) if defined?(@from_account)
    prepare_notifications_count
    update_record(new_sender_id: sender_id, previous_sender_id:, replace_last_status: false)
  end

  def reload
    row = self.class.read { |db| NotificationRequestQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find NotificationRequest with 'id'=#{id.inspect}" unless row

    assign_row(row)
    %i[@account @from_account @last_status].each do |name|
      remove_instance_variable(name) if instance_variable_defined?(name)
    end
    mark_persisted
    self
  end

  def destroy
    return true if destroyed?

    write { |db| delete_request(db) }
    mark_destroyed
    true
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed.new('Failed to destroy NotificationRequest', self))
  end

  private

  def save_associated_records!
    { account: :account_id, from_account: :from_account_id, last_status: :last_status_id }.each do |name, foreign_key|
      record = instance_variable_get(:"@#{name}")
      next if record.nil? || !record.respond_to?(:new_record?) || !record.new_record?

      record.save!
      public_send(:"#{foreign_key}=", record.id)
    end
  end

  def associated_records_present
    errors.add(:account, :blank) if account_id.nil? && !defined?(@account)
    errors.add(:from_account, :blank) if from_account_id.nil? && !defined?(@from_account)
    errors.add(:last_status, :blank) if last_status_id.nil? && !defined?(@last_status)
  end

  def prepare_notifications_count
    self.notifications_count = NotificationRequests.filtered_count(account_id, from_account_id, limit: MAX_MEANINGFUL_COUNT)
  end

  def delete_request(db)
    NotificationRequestQueries::Delete.call(db, id:, account_id:, from_account_id:)
  end

  def insert_record
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    row = write do |db|
      NotificationRequestQueries::Insert.call(db, notifications_count: notifications_count || 0,
                                              created_at:, updated_at:, account_id:, from_account_id:, last_status_id:)
    end
    assign_row(row)
    mark_persisted
  end

  def update_record(new_sender_id: nil, previous_sender_id: from_account_id, replace_last_status: true)
    row = write do |db|
      write_request(db, new_sender_id:, previous_sender_id:, replace_last_status:)
    end
    assign_row(row) if row
  end

  def write_request(db, replace_last_status:, previous_sender_id: from_account_id, new_sender_id: nil, lock_only: false)
    NotificationRequestQueries::Update.call(
      db,
      id:,
      account_id:,
      previous_sender_id:,
      new_sender_id:,
      lock_only:,
      notifications_count: (notifications_count || 0 unless lock_only),
      replace_last_status:,
      last_status_id: (last_status_id if replace_last_status),
      updated_at: (Time.now.utc unless lock_only)
    )
  end

  def assign_row(row)
    remove_instance_variable(:@last_status) if defined?(@last_status) && @last_status&.id != row.last_status_id
    self.id = row.id
    self.notifications_count = row.notifications_count
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.account_id = row.account_id
    self.from_account_id = row.from_account_id
    self.last_status_id = row.last_status_id
  end

  private

  def write(&block)
    self.class.write(&block)
  end
end
