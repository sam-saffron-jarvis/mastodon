# frozen_string_literal: true

class UserInviteRequest
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes

  TEXT_SIZE_LIMIT = 420
  COLUMN_NAMES = %w(id text created_at updated_at user_id).freeze

  class Collection
    include Enumerable

    attr_reader :conditions

    def initialize(rows = [], conditions = {})
      @rows = rows
      @conditions = conditions
    end

    def each(&block) = @rows.each(&block)
    def to_a = @rows
    def empty? = @rows.empty?
    def any?(*args, &block) = @rows.any?(*args, &block)
    def first(*) = @rows.first(*)
    def last = @rows.last
    def size = @rows.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? @rows.size : @rows.count(*args, &block)
    def find_each(&block) = @rows.each(&block)
    def pluck(*columns) = @rows.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
    def includes(*) = self
    def preload(*) = self
    def find(id)
      cast = Integer(id.to_s, 10)
      @rows.find { |r| r.id == cast } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find UserInviteRequest with 'id'=#{id.inspect}")
    rescue ArgumentError, TypeError
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find UserInviteRequest with 'id'=#{id.inspect}"
    end
    def find_by(conditions) = where(conditions).first
    def find_by!(conditions) = find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find UserInviteRequest")
    def where(conditions = nil)
      return self if conditions.nil? || conditions.empty?

      filtered = @rows.select { |r| conditions.all? { |k, v| r.public_send(k.to_s) == v } }
      Collection.new(filtered, @conditions.merge(conditions.transform_keys(&:to_sym)))
    end
    def order(ordering)
      h = ordering.is_a?(Hash) ? ordering : { ordering => :asc }
      column, direction = h.first
      sorted = @rows.sort_by { |r| r.public_send(column.to_s) || 0 }
      sorted.reverse! if direction.to_s.downcase == 'desc'
      Collection.new(sorted, @conditions)
    end
    def limit(value) = Collection.new(@rows.first(value.to_i), @conditions)
    def offset(value) = Collection.new(@rows.drop(value.to_i), @conditions)
    def destroy_all
      ids = @rows.map(&:id)
      return 0 if ids.empty?

      UserInviteRequest.write { |db| UserInviteRequestQueries::DeleteByIds.call(db, ids: ids) }
      @rows = []
      ids.size
    end
    alias delete_all destroy_all
    def create(attrs = {}) = UserInviteRequest.create(@conditions.merge(attrs))
    def create!(attrs = {}) = UserInviteRequest.create!(@conditions.merge(attrs))
    def ==(other) = @rows == (other.respond_to?(:to_a) ? other.to_a : other)
  end

  attribute :id, :integer, limit: 8
  attribute :text, :string
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :user_id, :integer, limit: 8

  class << self
    def table_name = 'user_invite_requests'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'UserInviteRequest')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'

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

    def write(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def find(id)
      cast = cast_id(id)
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find UserInviteRequest with 'id'=#{id.inspect}" unless cast

      row = read { |db| UserInviteRequestQueries::Find.call(db, id: cast) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find UserInviteRequest with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      return nil if attributes.nil?

      attrs = attributes.transform_keys(&:to_sym)
      if attrs.size == 1
        key, value = attrs.first
        case key
        when :user_id
          return nil if value.nil?

          row = read { |db| UserInviteRequestQueries::FindByUserId.call(db, user_id: value.to_i) }
          return row && instantiate(row.attributes)
        when :id
          return nil if value.nil?

          cast = cast_id(value)
          return nil unless cast

          row = read { |db| UserInviteRequestQueries::Find.call(db, id: cast) }
          return row && instantiate(row.attributes)
        end
      end
      where(attrs).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find UserInviteRequest")
    end

    def all
      where
    end
    alias unscoped all

    def where(conditions = nil)
      normalized = (conditions || {}).transform_keys(&:to_sym)
      parts = []
      binds = {}
      normalized.each do |key, value|
        case key
        when :user_id
          if value.nil?
            parts << :user_id_null
          elsif value.is_a?(Array)
            raise NotImplementedError, 'UserInviteRequest user_id arrays are not supported'
          else
            parts << :user_id
            binds[:user_id] = value.to_i
          end
        when :user
          parts << :user_id
          binds[:user_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :id
          if value.nil?
            parts << :id_null
          else
            parts << :id
            binds[:id] = value.to_i
          end
        else
          raise NotImplementedError, "unsupported UserInviteRequest filter #{key}"
        end
      end
      rows = if parts.empty?
               read { |db| UserInviteRequestQueries::Collection.call(db) }
             else
               read { |db| UserInviteRequestQueries::Collection.variant(*parts.uniq).call(db, **binds) }
             end
      Collection.new(rows.map { |row| instantiate(row.attributes) }, normalized)
    end

    def count(conditions = nil)
      return where(conditions).count unless conditions.nil?

      read { |db| UserInviteRequestQueries::Count.call(db) }
    end

    def create(attributes = nil)
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = nil)
      record = new(attributes)
      record.save!
      record
    end

    private

    def cast_id(value)
      return value if value.is_a?(Integer)
      return nil if value.nil?

      Integer(value.to_s, 10)
    rescue ArgumentError, TypeError
      nil
    end
  end

  validates :text, presence: true, length: { maximum: TEXT_SIZE_LIMIT }

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @preloaded = {}
    @saved_changes = {}
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    @preloaded = {}
    @saved_changes = {}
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

  def new_record? = @new_record
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false

  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) { |(k, v), out| out[k] = [baseline[k], v] unless baseline[k] == v }
  end
  def changed? = changes.any?
  def has_changes_to_save? = changed?

  def user
    return @preloaded[:user] if @preloaded&.key?(:user)

    record = user_id ? User.find_by(id: user_id) : nil
    (@preloaded ||= {})[:user] = record
  end

  def user=(record)
    self.user_id = record&.id
  end

  def save(**options)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    @new_record ? insert_record : update_record
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    assign_attributes(attributes)
    save!
  end

  def reload
    return self if new_record?

    row = self.class.read { |db| UserInviteRequestQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find UserInviteRequest with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    self
  end

  def destroy
    return false if @destroyed

    self.class.write { |db| UserInviteRequestQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  alias destroy! destroy

  def ==(other) = other.instance_of?(self.class) && id.present? && other.id == id
  alias eql? ==
  def hash = id.nil? ? object_id.hash : [self.class, id].hash

  private

  def insert_record
    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= Time.current.floor(6)
    binds = { text: text, created_at: created_at, updated_at: updated_at, user_id: user_id }
    row = self.class.write do |db|
      if id.present?
        UserInviteRequestQueries::InsertWithId.call(db, **binds.merge(id: id))
      else
        UserInviteRequestQueries::Insert.call(db, **binds)
      end
    end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @original_attributes = current_attributes
    @new_record = false
    @destroyed = false
    true
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      UserInviteRequestQueries::UpdateAll.call(db, text: text, updated_at: updated_at, user_id: user_id, id: id)
    end
    self.updated_at = row&.updated_at || updated_at
    @original_attributes = current_attributes
    @new_record = false
    true
  end
end


class UserInviteRequest
  def self.reflect_on_association(name)
    return nil unless name.to_sym == :user

    User::AssociationReflection.new(
      name: :user,
      macro: :belongs_to,
      options: { class_name: 'User', inverse_of: :invite_request, active_record: self }
    )
  end
end
