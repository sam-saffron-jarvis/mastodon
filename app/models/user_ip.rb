# frozen_string_literal: true

class UserIp
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes

  COLUMN_NAMES = %w(user_id ip used_at).freeze

  attribute :user_id, :integer, limit: 8
  attribute :ip, :string
  attribute :used_at, :datetime

  class << self
    def table_name = 'user_ips'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'UserIp')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'user_id'
    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def for_user(user_id)
      return [] unless user_id

      load_addresses(UserIpQueries::ForUser, user_id:)
    end

    def for_users(user_ids)
      return [] if user_ids.empty?

      load_addresses(UserIpQueries::ForUsers, user_ids:)
    end

    def recent_for_user(user_id)
      return [] unless user_id

      load_addresses(UserIpQueries::RecentForUser, user_id:)
    end

    def previously_seen_in_network?(user_id, network)
      return false unless user_id

      !!read { |db| UserIpQueries::KnownNetwork.call(db, user_id:, network:) }
    end

    def by_latest_used
      load_addresses(UserIpQueries::AllByMostRecentUse)
    end

    def contained_by(network)
      load_addresses(UserIpQueries::InNetwork, network: network.to_s)
    end

    private

    def load_addresses(query, **binds)
      read { |db| query.call(db, **binds) }.map { |row| instantiate(row.attributes) }
    end

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end
  end

  def init_from_row(attributes)
    initialize
    attributes.each { |key, value| self[key] = value if COLUMN_NAMES.include?(key) }
    @original_attributes = current_attributes
    self
  end
  private :init_from_row

  def [](attribute) = @attributes.fetch_value(attribute.to_s)
  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end

  def current_attributes = COLUMN_NAMES.index_with { |name| self[name] }
  def attributes = current_attributes
  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def new_record? = false
  def persisted? = true
  def destroyed? = false
  def readonly? = true
  def strict_loading? = false
  def marked_for_destruction? = false

  def user
    return @preloaded[:user] if @preloaded&.key?(:user)

    record = user_id ? User.find_by(id: user_id) : nil
    (@preloaded ||= {})[:user] = record
  end

  def ==(other) = other.instance_of?(self.class) && user_id == other.user_id && ip == other.ip
  alias eql? ==
end
