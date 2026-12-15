# frozen_string_literal: true

# == Schema Information
#
# Table name: global_follow_recommendations
#
#  rank       :decimal(, )      not null
#  reason     :string           not null, is an Array
#  stale      :boolean          default(FALSE), not null
#  account_id :bigint(8)        not null, primary key
#

class FollowRecommendation
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  B = ActiveModel::Type::Boolean.new
  S = StatusGraph::Record::ArrayType.new

  class RankType < ActiveModel::Type::Value
    def cast(value)
      return value if value.nil? || value.is_a?(Numeric) || value.is_a?(BigDecimal)

      Float(value)
    rescue ArgumentError, TypeError
      nil
    end
  end

  attribute :account_id, I
  attribute :rank, RankType.new
  attribute :reason, S, default: []
  attribute :stale, B, default: false

  class << self
    def table_name = 'global_follow_recommendations'
    def from_row(row)
      instantiate(
        account_id: row.account_id, rank: row.rank,
        reason: row.reason, stale: row.stale
      )
    end

    def for_account(account_id)
      cast = cast_id(account_id)
      return unless cast

      row = read { |db| FollowRecommendationQueries::Find.call(db, account_id: cast) }
      from_row(row) if row
    end

    def count
      read { |db| FollowRecommendationQueries::Count.call(db) }
    end

    def create!(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save!
      record
    end

    def refresh
      exists_table = read { |db| FollowRecommendationQueries::TableExists.call(db) }
      return unless exists_table

      write do |db|
        FollowRecommendationQueries::MarkStale.call(db)
        FollowRecommendationQueries::Refresh.call(db)
        FollowRecommendationQueries::DeleteStale.call(db)
      end
    end
  end

  attr_writer :account, :account_summary

  def id = account_id

  def account
    return @account if defined?(@account) && @account
    return nil if account_id.nil?

    @account = Account.find_by(id: account_id)
  end

  def preload_account(record)
    @account = record
    self
  end

  def account_summary
    return @account_summary if defined?(@account_summary)
    return nil if account_id.nil?

    @account_summary = AccountSummary.for_account(account_id)
  end

  def preload_account_summary(record)
    @account_summary = record
    self
  end

  def save(validate: true)
    return false if validate && !valid?

    row = self.class.write do |db|
      FollowRecommendationQueries::Insert.call(
        db,
        account_id: account_id,
        rank: rank,
        reason: Array(reason).map(&:to_s),
        stale: stale? || false
      )
    end
    assign_row(row)
    mark_persisted
    self
  rescue PG::UniqueViolation
    raise Mastodon::Persistence::RecordNotUnique, "Duplicate follow recommendation for account #{account_id}"
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def stale? = !!stale

  private

  def assign_row(row)
    self.account_id = row.account_id
    self.rank = row.rank
    self.reason = row.reason
    self.stale = row.stale
  end
end
