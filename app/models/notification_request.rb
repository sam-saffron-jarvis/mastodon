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

# Value object for a notification request. Reads and writes are named
# operations in NotificationRequests and NotificationRequestQueries.
class NotificationRequest
  include ActiveModel::Model
  include ActiveModel::Attributes

  MAX_MEANINGFUL_COUNT = 100

  I = ActiveModel::Type::Integer.new(limit: 8)

  attribute :id, I
  attribute :notifications_count, I, default: 0
  attribute :created_at, StatusGraph::Record::TimeType.new
  attribute :updated_at, StatusGraph::Record::TimeType.new
  attribute :account_id, I
  attribute :from_account_id, I
  attribute :last_status_id, I

  validate :associated_records_present

  def initialize(attributes = nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    account = attrs.delete('account')
    from_account = attrs.delete('from_account')
    last_status = attrs.delete('last_status')
    super(attrs.transform_keys(&:to_sym).slice(*self.class.attribute_names.map(&:to_sym)))
    self.account = account if account
    self.from_account = from_account if from_account
    self.last_status = last_status if last_status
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

  def read_attribute_for_serialization(attribute)
    public_send(attribute)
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

  private

  def associated_records_present
    errors.add(:account, :blank) if account_id.nil? && !defined?(@account)
    errors.add(:from_account, :blank) if from_account_id.nil? && !defined?(@from_account)
    errors.add(:last_status, :blank) if last_status_id.nil? && !defined?(@last_status)
  end
end
