# frozen_string_literal: true

class WebauthnCredential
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

  class << self
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'WebauthnCredential')
    def ignored_columns = []

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      new(attrs.stringify_keys.slice(*COLUMN_NAMES))
    end

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def find(id)
      row = read { |db| WebauthnCredentialQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find WebauthnCredential with 'id'=#{id.inspect}"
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

    def register_for_user(user_id, external_id:, nickname:, public_key:, sign_count:)
      record = new(user_id:, external_id:, nickname:, public_key:, sign_count:)
      return record unless record.valid?(:create)

      now = Time.current.floor(6)
      row = write do |db|
        WebauthnCredentialQueries::Insert.call(
          db,
          nickname: record.nickname,
          public_key: record.public_key,
          sign_count: record.sign_count,
          created_at: now,
          updated_at: now,
          external_id: record.external_id,
          user_id: record.user_id
        )
      end
      record.id = row.id
      record.created_at = row.created_at
      record.updated_at = row.updated_at
      record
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

    def count_named_for_user(user_id, nickname)
      read { |db| WebauthnCredentialQueries::CountNamedForUser.call(db, user_id:, nickname:) }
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

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def destroyed? = @destroyed == true
  def persisted? = id.present? && !destroyed?
  def new_record? = id.nil?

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

  def ==(other)
    return true if equal?(other)

    other.is_a?(WebauthnCredential) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [WebauthnCredential, id].hash
  end

  private

  def mark_destroyed
    @destroyed = true
    self
  end
end
