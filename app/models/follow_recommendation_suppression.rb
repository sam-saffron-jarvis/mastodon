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

    def all
      Collection.new
    end
    alias unscoped all

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def find(id)
      cast = cast_id(id)
      row = (read { |db| FollowRecommendationSuppressionQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find FollowRecommendationSuppression with 'id'=#{id.inspect}"
    end

    def exists? = !to_a.empty?
    def find_by(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      if attrs.keys == [:account_id]
        cast = cast_id(attrs[:account_id])
        return nil unless cast

        row = read { |db| FollowRecommendationSuppressionQueries::FindByAccountId.call(db, account_id: cast) }
        return row && from_row(row)
      end
      where(attrs).first
    end

    def find_by!(attributes = nil, **keywords)
      find_by(attributes, **keywords) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find FollowRecommendationSuppression")
    end

    def exists?(attributes = nil)
      case attributes
      when Hash, Array
        where(attributes).exists?
      when NilClass
        !count.zero?
      else
        cast = cast_id(attributes)
        cast ? !read { |db| FollowRecommendationSuppressionQueries::ExistsByAccountId.call(db, account_id: cast) }.nil? : false
      end
    end

    def count
      read { |db| FollowRecommendationSuppressionQueries::Count.call(db) }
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

  class Collection
    include Enumerable

    def initialize(filters = {})
      @filters = filters
      @loaded = nil
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :account, :account_id
          value = value.respond_to?(:id) ? value.id : value
          if value.is_a?(Array)
            @filters[:account_ids] = value.map(&:to_i)
          else
            @filters[:account_id] = value.to_i
          end
        when :account_ids
          @filters[:account_ids] = Array(value).map(&:to_i)
        when :id
          @filters[:id] = value
        else
          raise ArgumentError, "Unsupported FollowRecommendationSuppression condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      apply_where((attributes || {}).merge(keywords))
    end

    def reorder(*)
      self
    end
    alias order reorder

    def includes(*)
      self
    end

    def to_a
      return @loaded if @loaded

      rows = FollowRecommendationSuppression.read do |db|
        FollowRecommendationSuppressionQueries::Rows.call(db, **query_binds)
      end
      @loaded = rows.map { |row| FollowRecommendationSuppression.from_row(row) }
    end
    alias to_ary to_a

    def each(&block) = block ? to_a.each(&block) : to_a.each
    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*args) = args.empty? ? to_a.first : to_a.first(*args)
    def last(*args) = args.empty? ? to_a.last : to_a.last(*args)
    def map(&block) = to_a.map(&block)
    def find_each(&block) = to_a.each(&block)
    def find_in_batches(batch_size: 1000)
      return enum_for(:find_in_batches, batch_size: batch_size) unless block_given?

      to_a.each_slice(batch_size) { |batch| yield batch }
    end
    def in_batches(of: 1000)
      return self unless block_given?

      to_a.each_slice(of) { |slice| yield self.class.new.tap { |c| c.instance_variable_set(:@loaded, slice) } }
      self
    end
    def pluck(*columns)
      values = to_a.map { |record| columns.map { |column| record.public_send(column) } }
      columns.size == 1 ? values.map(&:first) : values
    end
    def find(id)
      where(id: id).first || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find FollowRecommendationSuppression with 'id'=#{id.inspect}")
    end
    def find_by(attributes = nil, **keywords) = where((attributes || {}).merge(keywords)).first
    def destroy_all
      rows = to_a
      rows.each(&:destroy)
      rows
    end
    def delete_all
      FollowRecommendationSuppression.write do |db|
        FollowRecommendationSuppressionQueries::DeleteWhere.call(db, **query_binds)
      end
      @loaded = []
      self
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def query_binds
      {
        id: @filters[:id]&.to_i,
        account_id: @filters[:account_id]&.to_i,
        account_ids: @filters[:account_ids] || [],
      }
    end
  end

  attr_writer :account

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

  def update_attribute(name, value)
    raise ArgumentError unless name.to_s == 'account_id'

    public_send(:"#{name}=", value.respond_to?(:id) ? value.id : value)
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
