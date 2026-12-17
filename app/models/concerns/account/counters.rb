# frozen_string_literal: true

module Account::Counters
  def account_stat
    @preloaded[:account_stat] = AccountStat.for_account(id) unless preloaded?(:account_stat)
    @preloaded[:account_stat] || build_account_stat
  end

  def build_account_stat(attributes = {})
    stat = AccountStat.new({ account_id: id }.merge(attributes))
    @preloaded[:account_stat] = stat
    stat
  end

  def create_account_stat!(attributes = {})
    build_account_stat(attributes).tap(&:save!)
  end

  def statuses_count = account_stat&.statuses_count
  def statuses_count=(value)
    account_stat.statuses_count = value
  end

  def following_count = account_stat&.following_count
  def following_count=(value)
    account_stat.following_count = value
  end

  def followers_count = account_stat&.followers_count
  def followers_count=(value)
    account_stat.followers_count = value
  end

  def last_status_at = account_stat&.last_status_at

  def increment_count!(key, status_created_at: nil)
    update_count!(key, 1, status_created_at:)
  end

  def decrement_count!(key)
    update_count!(key, -1)
  end

  def update_count!(key, value, status_created_at: nil)
    loaded = preloaded?(:account_stat)
    snapshot = account_stat if loaded
    raise ArgumentError, 'Do not call update_count! on dirty objects' if snapshot&.changed_attribute_names_to_save == [:id]

    # A later read inside this transaction can also prime a previously cold
    # counter. On rollback the next access must fetch committed data again.
    ApplicationRecord.current_transaction.after_rollback { @preloaded.delete(:account_stat) } unless loaded
    AccountStat.apply_delta(account_id: id, key:, delta: value, status_created_at:, snapshot:)
  end
end
