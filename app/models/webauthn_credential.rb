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

  # The old count and fixture callers still use this owning-user view; the
  # security-key flows read and write via named operations below.
  class Collection
    def initialize(user_id)
      @user_id = user_id
    end

    def take = WebauthnCredential.for_user(@user_id).first
    def pluck(column) = WebauthnCredential.for_user(@user_id).map { |key| key.public_send(column) }
    def count = WebauthnCredential.count_for_user(@user_id)
    def create(**attributes) = WebauthnCredential.register_for_user(@user_id, **attributes)
  end

  ExternalIdCount = Data.define(:external_id) do
    def count
      WebauthnCredential.read { |db| WebauthnCredentialQueries::CountWithExternalId.call(db, external_id:) }
    end
  end

  Enrollment = Data.define(:credential, :recovery_codes, :first_key)
  Removal = Data.define(:credential, :event)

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

    def all
      read { |db| WebauthnCredentialQueries::AllRegistered.call(db) }.map { |row| instantiate(row.attributes) }
    end

    def first
      row = read { |db| WebauthnCredentialQueries::FirstById.call(db) }
      instantiate(row&.attributes)
    end

    def for_user(user_id)
      return [] unless user_id

      read { |db| WebauthnCredentialQueries::ForUser.call(db, user_id:) }.map { |row| instantiate(row.attributes) }
    end

    def allowed_ids_for(user_id)
      return [] unless user_id

      read { |db| WebauthnCredentialQueries::AllowedIdsForUser.call(db, user_id:) }.map(&:external_id)
    end

    def enabled_for?(user_id)
      return false unless user_id

      !!read { |db| WebauthnCredentialQueries::EnabledForUser.call(db, user_id:) }
    end

    def count_for_user(user_id)
      return 0 unless user_id

      read { |db| WebauthnCredentialQueries::CountForUser.call(db, user_id:) }
    end

    def find_for_authentication!(user_id, external_id)
      row = read { |db| WebauthnCredentialQueries::OwnedForAuthentication.call(db, user_id:, external_id:) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find WebauthnCredential"
    end

    def register_for_user(user_id, external_id:, nickname:, public_key:, sign_count:)
      new(user_id:, external_id:, nickname:, public_key:, sign_count:).tap(&:save)
    end

    def remove_owned(user_id, credential_id)
      id = Account.cast_id(credential_id)
      return unless user_id && id

      row = write { |db| WebauthnCredentialQueries::Delete.call(db, user_id:, id:) }
      record = instantiate(row&.attributes)
      record&.send(:mark_destroyed)
    end

    def remove_all_for_user(user_id)
      return unless user_id

      write { |db| WebauthnCredentialQueries::DeleteByUser.call(db, user_id:) }
    end

    # The maintenance CLI's existing deduplication check needs a live count.
    def where(external_id:)
      ExternalIdCount.new(external_id:)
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
    raise ArgumentError, 'A security key can only be enrolled once' unless new_record?
    return false unless options[:validate] == false || valid?(:create)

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
    @original_attributes = current_attributes
    true
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def record_verified_use!(authenticator_count)
    # WebAuthn decodes the counter as an integer-like BinData field. Convert
    # only after verification, while retaining the checked bigint range.
    new_count = Integer(authenticator_count, exception: false)
    return false unless persisted? && user_id && new_count && (0...SIGN_COUNT_LIMIT).cover?(new_count)

    # The authenticator verified this exact public key and counter. A replay,
    # concurrent advance, or deletion must not accept that stale verification.
    row = self.class.write do |db|
      WebauthnCredentialQueries::AdvanceVerifiedSignCount.call(
        db, id:, user_id:, verified_key: public_key, verified_count: sign_count,
            new_count:, used_at: Time.current.floor(6)
      )
    end
    return false unless row

    self.sign_count = row.sign_count
    self.updated_at = row.updated_at
    @original_attributes.merge!(current_attributes.slice('sign_count', 'updated_at'))
    true
  end

  def destroy
    self.class.write { |db| WebauthnCredentialQueries::Delete.call(db, id:, user_id:) }
    mark_destroyed
    true
  end

  private

  def mark_destroyed
    @destroyed = true
    self
  end
end
