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

  validates :status, :account, presence: true

  def status
    return @status if defined?(@status) && @status&.id == status_id

    @status = status_id && Status.find_by(id: status_id)
  end

  def status=(record)
    @status = record
    self.status_id = record&.id
  end

  def preload_status(record)
    @status = record
    self
  end

  def account
    return @account if defined?(@account) && @account&.id == account_id

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  class << self
    def locales
      read { |db| RankedTrendQueries::StatusLocales.call(db) }.map(&:language)
    end

    def by_rank
      read { |db| RankedTrendQueries::StatusRankOrder.call(db) }.map { |row| instantiate(row.to_h) }
    end

    def ranked_below(rank)
      read { |db| RankedTrendQueries::StatusRankOrder.variant(:cutoff).call(db, rank: rank) }.map { |row| instantiate(row.to_h) }
    end

    def allowed
      read { |db| StatusGraphQueries::StatusTrendsOrdered.variant(:allowed).call(db) }.map { |row| instantiate(row.to_h) }
    end

    def recalculate_ordered_rank
      write { |db| RankedTrendQueries::RecalculateStatusRanks.call(db) }
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      return super unless attrs.keys == [:status_id]

      row = read { |db| StatusGraphQueries::StatusTrendByStatus.call(db, status_id: attrs[:status_id]) }
      row && instantiate(row.to_h)
    end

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

  def save(validate: true)
    return false if validate && !valid?

    row = self.class.write do |db|
      persist_belongs_to_records!([@status, @account])
      self.status_id = @status.id if @status
      self.account_id = @account.id if @account
      binds = { allowed: allowed?, language: language, rank: rank, score: score, status_id: status_id, account_id: account_id }
      if new_record?
        StatusGraphQueries::InsertStatusTrend.call(db, **binds)
      else
        StatusGraphQueries::UpdateStatusTrend.call(db, id: id, **binds)
      end
    end
    return false unless row

    assign_attributes(row.to_h)
    mark_persisted
    true
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update!(attributes)
    assign_attributes(attributes)
    save!
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeleteStatusTrend.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  def allowed?
    !!self[:allowed]
  end

  private

  def reset_association_caches_for_reload
    %i(@status @account).each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
  end
end
