# frozen_string_literal: true

# == Schema Information
#
# Table name: status_pins
#
#  id         :bigint(8)        not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#  status_id  :bigint(8)        not null
#
class StatusPin
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :account_id, I
  attribute :status_id, I
  attribute :created_at, T
  attribute :updated_at, T

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def preload_account(record)
    @account = record
    self
  end

  def status
    return @status if defined?(@status)

    @status = status_id && Status.find_by(id: status_id)
  end

  def preload_status(record)
    @status = record
    self
  end

  class << self
    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindStatusPin.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise ActiveRecord::RecordNotFound, "Couldn't find StatusPin with 'id'=#{id.inspect}"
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
  end

  def save(**options)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    row = if new_record?
            self.class.write { |db| StatusGraphQueries::InsertStatusPin.call(db, account_id: account_id, status_id: status_id, created_at: created_at.getutc.floor(6), updated_at: updated_at.getutc.floor(6)) }
          else
            row = self.class.read { |db| StatusGraphQueries::FindStatusPin.call(db, id: id) }
          end
    row&.to_h&.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    mark_persisted
    true
  end

  def save!(**)
    raise ActiveRecord::RecordInvalid, self unless save(**)

    true
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeleteStatusPin.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end
end
