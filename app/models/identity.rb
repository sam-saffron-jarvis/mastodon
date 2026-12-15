# frozen_string_literal: true

class Identity
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  COLUMN_NAMES = %w(id provider uid created_at updated_at user_id).freeze

  attribute :id, :integer, limit: 8
  attribute :provider, :string, default: ''
  attribute :uid, :string, default: ''
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :user_id, :integer, limit: 8

  class Collection
    include Enumerable
    def initialize(rows) = @rows = rows
    def each(&b) = @rows.each(&b)
    def to_a = @rows
    def empty? = @rows.empty?
    def first = @rows.first
    def last = @rows.last
    def size = @rows.size
    alias length size
    def any?(*a, &b) = @rows.any?(*a, &b)
  end

  class << self
    def table_name = 'identities'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Identity')
    def column_names = COLUMN_NAMES
    def ignored_columns = []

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

    def count
      read { |db| IdentityQueries::Count.call(db) }
    end

    def find(id)
      cast = ActiveModel::Type::Integer.new(limit: 8).cast(id)
      row = cast && read { |db| IdentityQueries::Find.call(db, id: cast) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Identity with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.transform_keys(&:to_sym)
      if attrs.key?(:user)
        attrs[:user_id] = attrs.delete(:user)&.id
        return if attrs[:user_id].nil?
      end

      row = case attrs.keys.sort
            when [:id]
              attrs[:id] && read { |db| IdentityQueries::Find.call(db, id: attrs[:id].to_i) }
            when [:provider, :uid]
              read { |db| IdentityQueries::FindByUidProvider.call(db, **attrs) }
            when [:user_id], [:provider, :user_id]
              by_user(**attrs).first
            end
      row && instantiate(row.attributes)
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find Identity')
    end

    def where(conditions = nil)
      conditions ||= {}
      ids = Array(conditions[:user_id] || conditions['user_id']).map(&:to_i)
      rows = ids.empty? ? [] : read { |db| IdentityQueries::ByUser.call(db, user_id: ids.first) }
      Collection.new(rows.map { |row| instantiate(row.attributes) })
    end

    def exists?(attributes)
      find_by(attributes).present?
    end

    def by_user(user_id:, **filters)
      query = IdentityQueries::ByUser.variant(*filters.keys)
      read { |db| query.call(db, user_id:, **filters) }
    end
    private :by_user

    def find_for_omniauth(auth)
      find_or_create_by(uid: auth.uid, provider: auth.provider)
    end

    def find_or_create_by(attributes)
      find_by(attributes) || create!(attributes)
    end

    def create!(attributes = nil)
      record = new(attributes)
      record.save!
      record
    end
  end

  validates :uid, presence: true
  validates :provider, presence: true
  validate :validate_uniqueness

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    attributes.each { |k, v| self[k] = v if COLUMN_NAMES.include?(k) }
    @original_attributes = current_attributes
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
  def will_save_change_to_uid? = changes.key?('uid')
  def will_save_change_to_provider? = changes.key?('provider')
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

  def validate_uniqueness
    return if uid.blank? || provider.blank?

    query = IdentityQueries::ExistsUidProvider.variant(*(persisted? ? [:except_id] : []))
    binds = { uid: uid, provider: provider }
    binds[:id] = id if persisted?
    exists = self.class.read { |db| query.call(db, **binds) }
    errors.add(:uid, :taken) if exists && persisted?
    if !persisted?
      existing = self.class.find_by(uid: uid, provider: provider)
      errors.add(:uid, :taken) if existing
    end
  end

  def save(**options)
    persist_assigned_association(:user, :user_id)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys
      row = self.class.write do |db|
        id.present? ? IdentityQueries::InsertWithId.call(db, **binds) : IdentityQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| IdentityQueries::UpdateAll.call(db, **attributes.symbolize_keys.except(:created_at)) }
      self.updated_at = row&.updated_at || updated_at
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

  def link_user!(record)
    raise ArgumentError, 'identity and user must be persisted' unless persisted? && record.persisted?

    row = self.class.write { |db| IdentityQueries::LinkUnassigned.call(db, id: id, user_id: record.id, updated_at: Time.current.floor(6)) }
    unless row
      errors.add(:user, :taken)
      raise Mastodon::Persistence::RecordInvalid, self
    end

    self.user = record
    self.updated_at = row.updated_at
    @original_attributes = current_attributes
  end

  def user
    assigned_association(:user) || (User.find_by(id: user_id) if user_id)
  end

  def user=(record)
    remember_association(:user, record)
    self.user_id = record&.id
  end

  def destroy
    self.class.write { |db| IdentityQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
end
