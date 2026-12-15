# frozen_string_literal: true

class WebauthnCredential
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes

  SIGN_COUNT_LIMIT = (2**63)
  COLUMN_NAMES = %w(id nickname public_key sign_count created_at updated_at external_id user_id).freeze

  attribute :id, :integer, limit: 8
  attribute :nickname, :string
  attribute :public_key, :string
  attribute :sign_count, :integer, limit: 8, default: 0
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :external_id, :string
  attribute :user_id, :integer, limit: 8

  class Collection
    include Enumerable
    def initialize(rows) = @rows = rows
    def each(&b) = @rows.each(&b)
    def to_a = @rows
    def empty? = @rows.empty?
    def any?(*a, &b) = @rows.any?(*a, &b)
    def first = @rows.first
    def last = @rows.last
    def size = @rows.size
    alias length size
    def count = conditions ? WebauthnCredential.count(conditions) : @rows.size
    def take = @rows.first
    def pluck(*cols) = @rows.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def find_by(attributes)
      filters = attributes.symbolize_keys
      filters[:id] = WebauthnCredential.type_for_attribute(:id).cast(filters[:id]) if filters.key?(:id)
      @rows.find { |record| filters.all? { |key, value| record.public_send(key) == value } }
    end
    def find_by!(attributes) = find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find WebauthnCredential')
    def destroy_all = @rows.each(&:destroy)
    def build(attrs = {}) = WebauthnCredential.new(attrs.symbolize_keys.merge(conditions.to_h.symbolize_keys))
    def create(attrs = {}) = build(attrs).tap(&:save)
    def create!(attrs = {}) = build(attrs).tap(&:save!)
    attr_accessor :conditions
  end

  class << self
    def table_name = 'webauthn_credentials'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'WebauthnCredential')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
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
      row = read { |db| WebauthnCredentialQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find WebauthnCredential with 'id'=#{id.inspect}"
    end

    def all = where
    def first = where.first

    def find_by(attributes)
      attrs = attributes.transform_keys(&:to_sym)
      row = if attrs.key?(:id)
              attrs[:id] && read { |db| WebauthnCredentialQueries::Find.call(db, id: attrs[:id].to_i) }
            elsif attrs.key?(:external_id)
              read { |db| WebauthnCredentialQueries::FindByExternalId.call(db, external_id: attrs[:external_id]) }
            end
      row && instantiate(row.attributes)
    end

    def where(conditions = nil)
      conditions ||= {}
      rows = query_with_filters(WebauthnCredentialQueries::Collection, conditions)
      Collection.new(rows.map { |row| instantiate(row.attributes) }).tap { |collection| collection.conditions = conditions }
    end

    def count(conditions = {})
      query_with_filters(WebauthnCredentialQueries::Count, conditions)
    end

    def query_with_filters(query, conditions)
      parts = []
      binds = {}
      conditions.each do |key, value|
        case key.to_sym
        when :user_id
          if value.nil?
            parts << :user_id_null
          elsif (user_id = Account.cast_id(value))
            parts << :user_id
            binds[:user_id] = user_id
          else
            parts << :no_match
          end
        when :external_id
          parts << :external_id
          binds[:external_id] = value
        when :nickname
          parts << :nickname
          binds[:nickname] = value
        else
          raise NotImplementedError, "unsupported WebauthnCredential filter #{key}"
        end
      end
      read { |db| query.variant(*parts).call(db, **binds) }
    end
    private :query_with_filters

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
  end

  validates :external_id, :public_key, :nickname, :sign_count, presence: true
  validates :sign_count, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than: SIGN_COUNT_LIMIT }

  # Explicit qsql uniqueness validator. In Rails mode it inherits the stock
  # validator so schemas/reflection see the same scope metadata, while the
  # actual check still uses WebauthnCredentialQueries.
  validator_base = if defined?(ActiveRecord::Validations::UniquenessValidator)
                     ActiveRecord::Validations::UniquenessValidator
                   else
                     ActiveModel::EachValidator
                   end
  class UniquenessValidator < validator_base
    def validate_each(record, attribute, _value)
      record.validate_plain_uniqueness(attribute)
    end
  end

  validates_with UniquenessValidator, attributes: [:external_id]
  validates_with UniquenessValidator, attributes: [:nickname], scope: :user_id

  def sign_count_before_type_cast
    @attributes['sign_count']&.value_before_type_cast
  end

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
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def new_record? = @new_record

  def initialize_dup(other)
    super
    @attributes = @attributes.deep_dup if @attributes.respond_to?(:deep_dup)
    self[:id] = nil
    @new_record = true
    @destroyed = false
    @errors = nil
    @original_attributes = current_attributes
  end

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

  def validate_plain_uniqueness(attribute)
    query, binds = case attribute.to_sym
                   when :external_id then [WebauthnCredentialQueries::ExistsExternalId, { external_id: external_id }]
                   when :nickname then [WebauthnCredentialQueries::ExistsNickname, { nickname: nickname, user_id: user_id }]
                   end
    if persisted?
      query = query.variant(:except_id)
      binds[:id] = id
    end
    errors.add(attribute, :taken) if self.class.read { |db| query.call(db, **binds) }
  end

  def reload
    fresh = self.class.find(id)
    init_from_row(fresh.attributes)
    errors.clear
    self
  end

  def save(**options)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys
      row = self.class.write do |db|
        id.present? ? WebauthnCredentialQueries::InsertWithId.call(db, **binds) : WebauthnCredentialQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| WebauthnCredentialQueries::UpdateAll.call(db, **attributes.symbolize_keys.except(:created_at)) }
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

  def destroy
    self.class.write { |db| WebauthnCredentialQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
end
