# frozen_string_literal: true

module Account::Counters
  extend ActiveSupport::Concern

  ALLOWED_COUNTER_KEYS = %i(statuses_count following_count followers_count).freeze

  included do
    has_one :account_stat, inverse_of: :account, dependent: nil
    after_save :save_account_stat
  end

  delegate :statuses_count,
           :statuses_count=,
           :following_count,
           :following_count=,
           :followers_count,
           :followers_count=,
           :last_status_at,
           to: :account_stat

  # @param [Symbol] key
  def increment_count!(key, status_created_at: nil)
    update_count!(key, 1, status_created_at:)
  end

  def increment_status_count_with_qsql!(status_created_at:)
    return increment_count!(:statuses_count, status_created_at:) if association(:account_stat).loaded? || AccountStat.current_scope

    status_created_at = normalized_status_created_at(status_created_at)
    # Rails truncates timestamps to microseconds; PostgreSQL rounds text binds.
    status_created_at = status_created_at.getutc.floor(6)
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NativeStatusCreationQueries::IncrementAccountStatusCount.call(db, account_id: id, status_created_at:)
    end
    nil
  end

  # @param [Symbol] key
  def decrement_count!(key)
    update_count!(key, -1)
  end

  # @param [Symbol] key
  # @param [Integer] value
  def update_count!(key, value, status_created_at: nil)
    raise ArgumentError, "Invalid key #{key}" unless ALLOWED_COUNTER_KEYS.include?(key)
    raise ArgumentError, 'Do not call update_count! on dirty objects' if association(:account_stat).loaded? && account_stat&.changed? && account_stat.changed_attribute_names_to_save == %w(id)

    result = updated_account_stat(key, value.to_i, status_created_at:)

    # Reload account_stat if it was loaded, taking into account newly-created unsaved records
    if association(:account_stat).loaded?
      account_stat.id = result.id if account_stat.new_record?
      account_stat.reload
    end
  end

  def with_account_stat_reader(reader)
    previous_reader = @account_stat_reader
    @account_stat_reader = reader
    yield
  ensure
    @account_stat_reader = previous_reader
  end

  def account_stat
    @account_stat_reader&.call(self)
    super || build_account_stat
  end

  private

  def normalized_status_created_at(status_created_at)
    return Time.now.utc if status_created_at.nil? || status_created_at > Time.now.utc

    status_created_at
  end

  def updated_account_stat(key, value, status_created_at: nil)
    status_created_at = normalized_status_created_at(status_created_at)

    AccountStat.apply_delta(account_id: id, key:, delta: value, status_created_at:)
  end

  def save_account_stat
    return unless association(:account_stat).loaded? && account_stat&.changed?

    account_stat.save
  end
end
