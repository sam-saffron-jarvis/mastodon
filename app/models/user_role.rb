# frozen_string_literal: true

class UserRole
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes

  FLAGS = {
    administrator: (1 << 0),
    view_devops: (1 << 1),
    view_audit_log: (1 << 2),
    view_dashboard: (1 << 3),
    manage_reports: (1 << 4),
    manage_federation: (1 << 5),
    manage_settings: (1 << 6),
    manage_blocks: (1 << 7),
    manage_taxonomies: (1 << 8),
    manage_appeals: (1 << 9),
    manage_users: (1 << 10),
    manage_invites: (1 << 11),
    manage_rules: (1 << 12),
    manage_announcements: (1 << 13),
    manage_custom_emojis: (1 << 14),
    manage_webhooks: (1 << 15),
    invite_users: (1 << 16),
    manage_roles: (1 << 17),
    manage_user_access: (1 << 18),
    delete_user_data: (1 << 19),
    view_feeds: (1 << 20),
    invite_bypass_approval: (1 << 21),
    manage_email_subscriptions: (1 << 22),
  }.freeze

  EVERYONE_ROLE_ID = -99
  NOBODY_POSITION = -1
  POSITION_LIMIT = (2**31) - 1
  CSS_COLORS = /\A#?(?:[A-F0-9]{3}){1,2}\z/i
  COLUMN_NAMES = %w(id collection_limit color highlighted name permissions position require_2fa created_at updated_at).freeze

  module Flags
    NONE = 0
    ALL = FLAGS.values.reduce(&:|)
    DEFAULT = FLAGS[:invite_users]
    SAFE = FLAGS[:invite_users] | FLAGS[:invite_bypass_approval]
    CATEGORIES = {
      invites: %i(invite_users invite_bypass_approval).freeze,
      email: %i(manage_email_subscriptions).freeze,
      moderation: %i(
        view_dashboard view_audit_log manage_users manage_user_access delete_user_data
        manage_reports manage_appeals manage_federation manage_blocks manage_taxonomies
        manage_invites view_feeds
      ).freeze,
      administration: %i(
        manage_settings manage_rules manage_roles manage_webhooks manage_custom_emojis
        manage_announcements
      ).freeze,
      devops: %i(view_devops).freeze,
      special: %i(administrator).freeze,
    }.freeze
  end

  attribute :id, :integer, limit: 8
  attribute :collection_limit, :integer, default: 10
  attribute :color, :string, default: ''
  attribute :highlighted, :boolean, default: false
  attribute :name, :string, default: ''
  attribute :permissions, :integer, limit: 8, default: 0
  attribute :position, :integer, default: 0
  attribute :require_2fa, :boolean, default: false
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  attr_writer :current_account

  class Collection
    include Enumerable
    attr_reader :conditions, :parts, :binds

    def initialize(rows = nil, conditions = {}, parts = [], binds = {}, loader = nil)
      @rows = rows
      @conditions = conditions.dup
      @parts = parts.dup
      @binds = binds.dup
      @loader = loader
    end

    def each(&b) = to_a.each(&b)
    def to_a
      @rows ||= @loader ? @loader.call(self) : []
    end
    alias to_ary to_a
    alias all to_a
    alias load to_a
    def empty? = to_a.empty?
    def any?(*a, &b) = to_a.any?(*a, &b)
    def first = to_a.first
    def last = to_a.last
    def take(n = nil) = n.nil? ? to_a.first : to_a.first(n)
    def size = to_a.size
    alias length size
    def count(*a, &b)
      return to_a.count(*a, &b) if a.any? || b
      @rows = nil if @loader

      to_a.size
    end
    def find(id)
      to_a.find { |r| r.id == id.to_i } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find UserRole with 'id'=#{id.inspect}")
    end
    def find_by(conditions)
      where(conditions).first
    end
    def find_by!(conditions)
      find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find UserRole')
    end
    def find_each(&b) = to_a.each(&b)
    def pluck(*cols) = to_a.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def includes(*)
      self
    end
    def preload(*)
      self
    end
    def order(ordering)
      order_part = case ordering
                   when { position: :asc }, { position: 'asc' } then :by_position
                   when { position: :desc }, { position: 'desc' } then :by_position_desc
                   when { id: :asc }, { id: 'asc' } then :by_id
                   else raise ArgumentError, "unsupported UserRole order #{ordering.inspect}"
                   end
      dup_collection.tap do |scope|
        scope.parts.reject! { |part| %i(by_position by_position_desc by_id).include?(part) }
        scope.parts << order_part
      end
    end
    def limit(value)
      dup_collection.tap { |c| c.send(:parts) << :limit; c.send(:binds)[:limit] = value.to_i }
    end
    def where(conditions = nil, *args)
      return self if conditions.nil?

      if conditions.is_a?(String)
        unless conditions.include?('permissions &') && conditions.include?('!= 0')
          raise NotImplementedError, "unsupported UserRole SQL condition #{conditions}"
        end

        return dup_collection.tap do |c|
          c.instance_variable_set(:@rows, nil)
          c.send(:parts) << :permissions_any
          c.send(:binds)[:mask] = args.first.to_i
        end
      end

      dup_collection.tap { |c| c.send(:apply_conditions, conditions) }
    end
    def not(conditions = nil)
      dup_collection.tap do |c|
        if conditions.is_a?(Hash) && conditions.key?(:id) && conditions[:id] == EVERYONE_ROLE_ID
          c.send(:parts) << :assignable
        else
          raise NotImplementedError, 'unsupported negated UserRole filter'
        end
      end
    end
    def create(attrs = {})
      record = UserRole.new(attrs)
      record.save
      record
    end
    def create!(attrs = {})
      record = UserRole.new(attrs)
      record.save!
      record
    end
    def ids = pluck(:id)
    def destroy_all
      records = to_a
      records.each(&:destroy)
      records.size
    end
    def delete_all
      ids = self.ids
      return 0 if ids.empty?

      UserRole.write { |db| ids.each { |id| UserRoleQueries::Delete.call(db, id: id) } }
      @rows = []
      ids.size
    end
    def update_all(attributes)
      records = to_a
      records.each { |record| record.update(attributes) }
      records.size
    end
    def touch_all(*names, **attrs)
      names = [:updated_at] if names.empty? && attrs.empty?
      timestamp = Time.current
      update_all(names.each_with_object({}) { |name, out| out[name.to_sym] = timestamp }.merge(attrs))
    end

    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    protected

    attr_reader :loader

    def dup_collection
      Collection.new(@loader ? nil : @rows, @conditions, @parts, @binds, @loader)
    end

    private

    def apply_conditions(conditions)
      conditions.each do |key, value|
        case key.to_sym
        when :id
          if value.is_a?(Array)
            parts << :ids
            binds[:ids] = value.map(&:to_i)
          else
            parts << :id
            binds[:id] = value.to_i
          end
        when :name
          parts << :name
          binds[:name] = value.to_s
        else
          raise NotImplementedError, "unsupported UserRole filter #{key}"
        end
      end
      @rows = nil
    end
  end

  class << self
    def table_name = 'user_roles'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'UserRole')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'

    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false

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
      row = read { |db| UserRoleQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find UserRole with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find UserRole')
    end

    def where(conditions = nil, *args)
      if conditions.is_a?(String)
        return Collection.new(nil, {}, [], {}, method(:load_collection)).where(conditions, *args)
      end

      normalized = (conditions || {}).transform_keys(&:to_sym)
      base = Collection.new(nil, normalized, [], {}, method(:load_collection))
      base = base.where(conditions) if conditions && !conditions.empty?
      base
    end

    def all
      Collection.new(nil, {}, [], {}, method(:load_collection))
    end

    def order(ordering)
      all.order(ordering)
    end

    def count
      read { |db| UserRoleQueries::Count.call(db) }
    end

    def exists?(conditions = nil)
      return false if conditions == false

      conditions = { id: conditions } if conditions && !conditions.is_a?(Hash)
      where(conditions).limit(1).any?
    end

    def assignable
      all.not(id: EVERYONE_ROLE_ID).order(position: :asc)
    end

    def load_collection(collection)
      parts = collection.send(:parts).uniq
      binds = collection.send(:binds)
      rows = if parts.empty?
               read { |db| UserRoleQueries::Collection.call(db) }
             else
               read { |db| UserRoleQueries::Collection.variant(*parts).call(db, **binds) }
             end
      rows.map { |row| instantiate(row.attributes) }
    end

    def nobody
      @nobody ||= UserRole.new(permissions: Flags::NONE, position: NOBODY_POSITION)
    end

    def everyone
      find(EVERYONE_ROLE_ID)
    rescue Mastodon::Persistence::RecordNotFound
      create_everyone!
    end

    def create_everyone!
      row = write do |db|
        UserRoleQueries::EnsureEveryone.call(db, permissions: Flags::DEFAULT, position: NOBODY_POSITION, now: Time.current.floor(6))
      end
      row ? instantiate(row.attributes) : find(EVERYONE_ROLE_ID)
    end

    def that_can(*any_of_privileges)
      all.select { |role| role.can?(*any_of_privileges) }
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

    def upsert(attributes, **_options)
      attrs = attributes.to_h.symbolize_keys
      existing = attrs[:id] ? find_by(id: attrs[:id]) : nil
      if existing
        existing.update!(attrs.except(:id, :created_at))
      else
        record = new(attrs)
        record.save!(validate: false)
        record
      end
    end

    def delete_all
      all.delete_all
    end

    def destroy_all
      all.destroy_all
    end

    def update_all(attributes)
      all.update_all(attributes)
    end
  end

  validates :name, presence: true, unless: :everyone?
  validates :color, format: { with: CSS_COLORS }, if: :color?
  validates :position, numericality: { in: (-POSITION_LIMIT..POSITION_LIMIT) }
  validates :collection_limit, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :validate_permissions_elevation
  validate :validate_position_elevation
  validate :validate_dangerous_permissions
  validate :validate_own_role_edition

  def valid?(context = nil)
    set_position
    super
  end

  def position_before_type_cast
    @attributes['position']&.value_before_type_cast
  end

  def collection_limit_before_type_cast
    @attributes['collection_limit']&.value_before_type_cast
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    assign_attributes(attributes) if attributes
    @original_attributes = current_attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    attributes.each { |k, v| self[k] = v if COLUMN_NAMES.include?(k) }
    @original_attributes = current_attributes
    @computed_permissions = nil
    self
  end
  private :init_from_row

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end
  def current_attributes = COLUMN_NAMES.index_with { |n| self[n] }
  def attributes = current_attributes
  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) { |(k, v), out| out[k] = [baseline[k], v] unless baseline[k] == v }
  end
  def changed? = changes.any?
  def permissions_changed? = changes.key?('permissions')
  def position_changed? = changes.key?('position')
  def require_2fa_changed? = changes.key?('require_2fa')
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def new_record? = @new_record

  def ==(other)
    return true if equal?(other)

    other.instance_of?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [self.class, id].hash
  end
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false
  def has_changes_to_save? = changed?

  def color? = color.present?
  def highlighted? = !!self[:highlighted]
  def require_2fa? = !!self[:require_2fa]

  def everyone? = id == EVERYONE_ROLE_ID
  def nobody? = id.nil?

  def permissions=(value)
    @computed_permissions = nil
    self[:permissions] = value
  end

  def permissions_as_keys
    FLAGS.keys.select { |privilege| permissions & FLAGS[privilege] == FLAGS[privilege] }.map(&:to_s)
  end

  def permissions_as_keys=(value)
    self.permissions = value.filter_map(&:presence).reduce(Flags::NONE) do |bitmask, privilege|
      FLAGS.key?(privilege.to_sym) ? (bitmask | FLAGS[privilege.to_sym]) : bitmask
    end
  end

  def can?(*any_of_privileges, &everyone_role)
    any_of_privileges.any? { |privilege| in_permissions?(privilege, &everyone_role) }
  end

  def overrides?(other_role)
    other_role.nil? || position > other_role.position
  end

  def bypass_block?(role)
    overrides?(role) && highlighted? && can?(*Flags::CATEGORIES[:moderation])
  end

  def computed_permissions
    return permissions if everyone?
    return Flags::NONE if nobody?

    @computed_permissions ||= begin
      everyone = block_given? ? yield : self.class.everyone
      perms = everyone.permissions | permissions
      administrator? ? Flags::ALL : perms
    end
  end

  def to_log_human_identifier = name

  def administrator?
    permissions & FLAGS[:administrator] == FLAGS[:administrator]
  end

  def users
    User.where(role_id: id)
  end

  def save(**options)
    set_position
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.collection_limit ||= 10
      self.color ||= ''
      self.highlighted = false if highlighted.nil?
      self.name ||= ''
      self.permissions ||= 0
      self.position ||= 0
      self.require_2fa = false if require_2fa.nil?
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys
      row = self.class.write do |db|
        id.present? ? UserRoleQueries::InsertWithId.call(db, **binds) : UserRoleQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    elsif changed?
      self.updated_at = Time.current.floor(6) unless changes.key?('updated_at')
      row = write_changed_columns(changes.keys)
      return false unless row

      self.updated_at = row.updated_at
    end
    @original_attributes = current_attributes
    true
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update(attrs = {})
    assign_attributes(attrs)
    save
  end

  def update!(attrs = {})
    assign_attributes(attrs)
    save!
  end

  def reload
    row = self.class.read { |db| UserRoleQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find UserRole with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.stringify_keys)
  end

  def update_columns(attributes)
    return false unless persisted?

    attrs = attributes.symbolize_keys
    unless (attrs.keys - [*UserRoleQueries::SELECTED_COLUMNS, :updated_at]).empty?
      raise ArgumentError, 'unsupported UserRole column update'
    end
    return true if attrs.empty?

    assign_attributes(attrs)
    row = write_changed_columns(attrs.keys.map(&:to_s))
    return false unless row

    self.updated_at = row.updated_at if attrs.key?(:updated_at)
    @original_attributes.merge!(current_attributes.slice(*attrs.keys.map(&:to_s)))
    true
  end

  def destroy
    self.class.write { |db| UserRoleQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  alias destroy! destroy

  private

  def write_changed_columns(columns)
    binds = attributes.symbolize_keys.except(:created_at).merge(updated_at: updated_at&.floor(6))
    self.class.write { |db| UserRoleQueries::UpdateAll.call(db, **binds, changed: columns) }
  end

  def in_permissions?(privilege, &everyone_role)
    raise ArgumentError, "Unknown privilege: #{privilege}" unless FLAGS.key?(privilege)

    computed_permissions(&everyone_role) & FLAGS[privilege] == FLAGS[privilege]
  end

  def set_position
    self.position = NOBODY_POSITION if everyone?
  end

  def validate_own_role_edition
    return unless defined?(@current_account) && @current_account.user_role.id == id

    errors.add(:permissions_as_keys, :own_role) if permissions_changed?
    errors.add(:position, :own_role) if position_changed?
    errors.add(:require_2fa, :own_role) if require_2fa_changed? && !administrator?
  end

  def validate_permissions_elevation
    errors.add(:permissions_as_keys, :elevated) if defined?(@current_account) && @current_account.user_role.computed_permissions & permissions != permissions
  end

  def validate_position_elevation
    errors.add(:position, :elevated) if defined?(@current_account) && @current_account.user_role.position < position
  end

  def validate_dangerous_permissions
    errors.add(:permissions_as_keys, :dangerous) if everyone? && Flags::SAFE & permissions != permissions
  end
end
