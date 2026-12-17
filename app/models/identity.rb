# frozen_string_literal: true

class Identity
  include ActiveModel::Model
  include ActiveModel::Attributes

  COLUMN_NAMES = %w(id provider uid created_at updated_at user_id).freeze

  attribute :id, :integer, limit: 8
  attribute :provider, :string, default: ''
  attribute :uid, :string, default: ''
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :user_id, :integer, limit: 8

  class << self
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Identity')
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

    def count
      read { |db| IdentityQueries::Count.call(db) }
    end

    def find(id)
      cast = ActiveModel::Type::Integer.new(limit: 8).cast(id)
      row = cast && read { |db| IdentityQueries::Find.call(db, id: cast) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Identity with 'id'=#{id.inspect}"
    end

    def lookup(uid:, provider:)
      row = read { |db| IdentityQueries::FindByUidProvider.call(db, uid: uid.to_s, provider: provider.to_s) }
      instantiate(row&.attributes)
    end

    def count_for_login(uid:, provider:)
      read { |db| IdentityQueries::CountForLogin.call(db, uid:, provider:) }
    end

    def first_for_user(user_id)
      return unless user_id

      row = read { |db| IdentityQueries::FirstForUser.call(db, user_id:) }
      instantiate(row&.attributes)
    end

    def provider_linked?(user_id:, provider:)
      return false unless user_id

      !!read { |db| IdentityQueries::ProviderLinked.call(db, user_id:, provider:) }
    end

    # Resolves the provider identity row used by a sign-in attempt. Linking to a
    # user happens separately once the callback knows which user owns it.
    def find_for_omniauth(auth)
      lookup(uid: auth.uid, provider: auth.provider) || insert_for_auth(auth)
    end

    def link_user(identity, user)
      raise ArgumentError, 'identity and user must be persisted' unless identity.persisted? && user.persisted?

      row = write do |db|
        IdentityQueries::LinkUnassigned.call(db, id: identity.id, user_id: user.id, updated_at: Time.current.floor(6))
      end
      unless row
        identity.errors.add(:user, :taken)
        raise Mastodon::Persistence::RecordInvalid, identity
      end

      identity.user_id = user.id
      identity.updated_at = row.updated_at
      identity
    end

    private

    def insert_for_auth(auth)
      identity = new(uid: auth.uid, provider: auth.provider)
      raise Mastodon::Persistence::RecordInvalid, identity unless identity.valid?

      now = Time.current.floor(6)
      row = write do |db|
        IdentityQueries::Insert.call(db, uid: identity.uid, provider: identity.provider, user_id: nil, created_at: now, updated_at: now)
      end
      identity.id = row.id
      identity.created_at = row.created_at
      identity.updated_at = row.updated_at
      identity
    end
  end

  validates :uid, :provider, presence: true
  validate :validate_uniqueness

  def persisted? = id.present?
  def new_record? = !persisted?

  def ==(other)
    return true if equal?(other)

    other.is_a?(Identity) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [Identity, id].hash
  end

  private

  def validate_uniqueness
    return if uid.blank? || provider.blank?

    existing = self.class.lookup(uid:, provider:)
    errors.add(:uid, :taken) if existing && existing.id != id
  end
end
