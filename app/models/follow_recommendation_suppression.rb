# frozen_string_literal: true

# == Schema Information
#
# Table name: follow_recommendation_suppressions
#
#  id         :bigint(8)        not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#

class FollowRecommendationSuppression
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :account_id, I
  attribute :created_at, T
  attribute :updated_at, T

  validates :account_id, presence: true

  class << self
    def table_name = 'follow_recommendation_suppressions'
    def primary_key = 'id'
    def column_names = %w(id account_id created_at updated_at)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, account_id: row.account_id,
        created_at: row.created_at, updated_at: row.updated_at
      )
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| FollowRecommendationSuppressionQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find FollowRecommendationSuppression with 'id'=#{id.inspect}"
    end

    def for_account(account_id)
      id = cast_id(account_id)
      return unless id

      row = read { |db| FollowRecommendationSuppressionQueries::FindByAccountId.call(db, account_id: id) }
      row && from_row(row)
    end

    def remove_for_accounts(account_ids)
      ids = Array(account_ids).filter_map { |id| cast_id(id) }.uniq
      return if ids.empty?

      write { |db| FollowRecommendationSuppressionQueries::DeleteForAccounts.call(db, account_ids: ids) }
    end

    def create(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save!
      record
    end
  end

  def account
    return @account if defined?(@account) && @account
    return nil if account_id.nil?

    @account = Account.find_by(id: account_id)
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def save(validate: true)
    @account.save! if @account&.new_record?
    self.account_id ||= @account&.id
    return false if validate && !valid?

    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at = now
    row = self.class.write do |db|
      FollowRecommendationSuppressionQueries::Insert.call(
        db, account_id: account_id, created_at: created_at, updated_at: updated_at
      )
    end
    assign_row(row)
    mark_persisted
    true
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def reassign_to!(new_account_id)
    self.account_id = new_account_id
    now = Time.current.floor(6)
    row = self.class.write do |db|
      FollowRecommendationSuppressionQueries::UpdateAccountId.call(
        db, id: id, account_id: account_id, updated_at: now
      )
    end
    assign_row(row) if row
    @account = nil
    true
  end

  def destroy
    if persisted?
      self.class.write { |db| FollowRecommendationSuppressionQueries::Delete.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| FollowRecommendationSuppressionQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find FollowRecommendationSuppression with 'id'=#{id.inspect}" unless row

    assign_row(row)
    mark_persisted
    self
  end

  private

  def assign_row(row)
    self.id = row.id
    self.account_id = row.account_id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
  end
end
