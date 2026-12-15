# frozen_string_literal: true

class UserIp
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes

  COLUMN_NAMES = %w(user_id ip used_at).freeze

  class Collection
    include Enumerable

    attr_reader :conditions

    def initialize(parts: [], binds: {}, conditions: {}, rows: nil)
      @parts = parts.dup
      @binds = binds.dup
      @conditions = conditions.dup
      @rows = rows
    end

    def where(conditions = nil)
      return self if conditions.nil? || conditions.empty?

      dup_collection.tap { |c| c.send(:apply_conditions, conditions) }
    end

    def contained_by(value)
      dup_collection.tap do |c|
        c.parts << :contained_by
        c.binds[:value] = value.to_s
      end
    end

    def containing(value)
      dup_collection.tap do |c|
        c.parts << :containing
        c.binds[:value] = value.to_s
      end
    end

    def overlapping_with(value)
      dup_collection.tap do |c|
        c.parts << :overlapping_with
        c.binds[:value] = value.to_s
      end
    end

    def by_latest_used = order(used_at: :desc)

    def order(ordering)
      dup_collection.tap do |c|
        h = ordering.is_a?(Hash) ? ordering : { ordering => :asc }
        column, direction = h.first
        raise NotImplementedError, "unsupported UserIp order #{ordering.inspect}" unless column.to_sym == :used_at

        c.parts.delete_if { |part| %i(by_used_at_desc by_used_at_asc).include?(part) }
        c.parts << (direction.to_s.downcase == 'desc' ? :by_used_at_desc : :by_used_at_asc)
      end
    end

    def limit(value)
      dup_collection.tap { |c| c.parts << :limit; c.binds[:limit] = value.to_i }
    end

    def offset(value)
      dup_collection.tap { |c| c.parts << :offset; c.binds[:offset] = value.to_i }
    end

    def includes(*) = self
    def preload(*) = self
    def each(&block) = to_a.each(&block)
    def to_a
      @rows ||= self.class.load_rows(@parts, @binds)
    end
    alias to_ary to_a
    alias all to_a
    alias load to_a
    def empty? = to_a.empty?
    def any?(*args, &block) = to_a.any?(*args, &block)
    def exists?(*args, &block) = args.empty? && !block ? any? : to_a.any?(*args, &block)
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*) = to_a.first(*)
    def last = to_a.last
    def find_each(&block) = to_a.each(&block)
    def pluck(*columns) = to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)

    def self.load_rows(parts, binds)
      rows = UserIp.read do |db|
        UserIpQueries::Collection.variant(*parts.uniq).call(db, **binds)
      end
      rows.map { |row| UserIp.instantiate(row.attributes) }
    end

    protected

    attr_reader :parts, :binds

    private

    def dup_collection
      self.class.new(parts: @parts, binds: @binds, conditions: @conditions)
    end

    def apply_conditions(conditions)
      conditions.each do |key, value|
        case key.to_sym
        when :user_id
          if value.is_a?(Array)
            parts << :user_ids
            binds[:user_ids] = value.map(&:to_i)
          elsif value.respond_to?(:id)
            parts << :user_id
            binds[:user_id] = value.id
          else
            parts << :user_id
            binds[:user_id] = value.to_i
          end
        when :user
          parts << :user_id
          binds[:user_id] = value.respond_to?(:id) ? value.id : value.to_i
        else
          raise NotImplementedError, "unsupported UserIp filter #{key}"
        end
      end
      @conditions.merge!(conditions.transform_keys(&:to_sym))
      @rows = nil
    end
  end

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
    def connection_pool = nil
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def scope_attributes? = false

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def where(conditions = nil)
      Collection.new.where(conditions)
    end

    def all
      Collection.new
    end
    alias unscoped all

    def by_latest_used = all.by_latest_used
    def contained_by(value) = all.contained_by(value)

    def count(conditions = nil)
      return where(conditions).count unless conditions.nil?

      read { |db| UserIpQueries::Count.call(db) }
    end

    def find_by(attributes)
      where(attributes).first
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
