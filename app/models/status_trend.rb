# frozen_string_literal: true

# == Schema Information
#
# Table name: status_trends
#
#  id         :bigint(8)        not null, primary key
#  allowed    :boolean          default(FALSE), not null
#  language   :string
#  rank       :integer          default(0), not null
#  score      :float            default(0.0), not null
#  account_id :bigint(8)        not null
#  status_id  :bigint(8)        not null
#
class StatusTrend
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  B = ActiveModel::Type::Boolean.new
  F = ActiveModel::Type::Float.new

  attribute :id, I
  attribute :allowed, B, default: false
  attribute :language, ActiveModel::Type::String.new
  attribute :rank, ActiveModel::Type::Integer.new, default: 0
  attribute :score, F, default: 0.0
  attribute :account_id, I
  attribute :status_id, I

  def status
    return @status if defined?(@status)

    @status = status_id && Status.find_by(id: status_id)
  end

  def preload_status(record)
    @status = record
    self
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  class << self
    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindStatusTrend.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find StatusTrend with 'id'=#{id.inspect}"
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

  def save(**)
    binds = { allowed: allowed? || false, language: language, rank: rank || 0, score: score || 0.0,
              account_id: account_id, status_id: status_id }
    row = if new_record?
            self.class.write { |db| StatusGraphQueries::InsertStatusTrend.call(db, **binds) }
          else
            self.class.write { |db| StatusGraphQueries::UpdateStatusTrend.call(db, id: id, **binds) }
          end
    row&.to_h&.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    mark_persisted
    true
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeleteStatusTrend.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  def allowed?
    !!self[:allowed]
  end

end
