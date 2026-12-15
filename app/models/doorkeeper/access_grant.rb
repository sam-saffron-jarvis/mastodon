# frozen_string_literal: true

module Doorkeeper
  # Plain ActiveModel value object replacing Doorkeeper's ActiveRecord
  # AccessGrant model. All SQL lives in DoorkeeperQueries::AccessGrantQueries.
  class AccessGrant
    extend PlainModelTransaction
    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Validations::Callbacks

    COLUMN_NAMES = %w(
      id application_id code_challenge code_challenge_method created_at expires_in
      redirect_uri resource_owner_id revoked_at scopes token
    ).freeze

    VACUUM_BATCH_SIZE = 1000

    attribute :id, :integer, limit: 8
    attribute :application_id, :integer, limit: 8
    attribute :code_challenge, :string
    attribute :code_challenge_method, :string
    attribute :created_at, :datetime
    attribute :expires_in, :integer
    attribute :redirect_uri, :string
    attribute :resource_owner_id, :integer, limit: 8
    attribute :revoked_at, :datetime
    attribute :scopes, :string, default: ''
    attribute :token, :string

    class << self
      def table_name = 'oauth_access_grants'
      def i18n_scope = :activerecord
      def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Doorkeeper::AccessGrant')
      def column_names = COLUMN_NAMES
      def instantiate(attributes)
        return if attributes.nil?

        attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
        record = allocate
        record.send(:init_from_row, attrs.transform_keys(&:to_s))
        record
      end

      def read(&block)
        translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
      end

      def write(&block)
        translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
      end

      def transaction(&block)
        Qsql.source.transaction(connection_owner: ApplicationRecord, &block)
      end

      def with_primary_role
        yield
      end

      def translate_errors
        yield
      rescue PG::Error => e
        target = Account::PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
        raise unless target

        raise target, "#{e.class}: #{e.message}"
      end

      def find(id)
        cast = cast_id(id)
        row = read { |db| DoorkeeperQueries::AccessGrantQueries::Find.call(db, id: cast) } if cast
        return instantiate(row.attributes) if row

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessGrant with 'id'=#{id.inspect}"
      end

      def latest_for(application_id:, resource_owner_id:)
        row = read do |db|
          DoorkeeperQueries::AccessGrantQueries::LatestForOwner.call(db, application_id:, resource_owner_id:)
        end
        instantiate(row.attributes) if row
      end

      def purge_expired_and_revoked(now: Time.now.utc)
        [DoorkeeperQueries::AccessGrantQueries::DeleteExpired, DoorkeeperQueries::AccessGrantQueries::DeleteRevoked].each do |query|
          loop do
            removed = write { |db| query.call(db, now:, batch_size: VACUUM_BATCH_SIZE) }
            break if removed < VACUUM_BATCH_SIZE
          end
        end
      end

      def revoke_for_owner!(resource_owner_id)
        write { |db| DoorkeeperQueries::AccessGrantQueries::RevokeForOwner.call(db, resource_owner_id:, now: Time.now.utc) }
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

      def by_token(token)
        return nil if token.nil?

        find_by_plaintext_token(token)
      end

      def revoke_all_for(application_id, resource_owner, clock = Time)
        owner_id = resource_owner_id_for(resource_owner)
        write do |db|
          DoorkeeperQueries::AccessGrantQueries::RevokeForApplicationOwner.call(
            db,
            application_id: application_id,
            resource_owner_id: owner_id,
            now: clock.now.utc
          )
        end
      end

      def pkce_supported?
        COLUMN_NAMES.include?('code_challenge')
      end

      def generate_code_challenge(code_verifier)
        Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false)
      end

      def secret_strategy
        Doorkeeper.config.token_secret_strategy
      end

      def fallback_secret_strategy
        Doorkeeper.config.token_secret_fallback_strategy
      end

      def secret_matches?(input, stored)
        secret_strategy.secret_matches?(input, stored)
      end

      private

      def find_by_plaintext_token(token)
        token = token.to_s
        record = find_by_stored_token(secret_strategy.transform_secret(token))
        return record if record
        return nil unless fallback_secret_strategy

        stored = fallback_secret_strategy.transform_secret(token)
        record = find_by_stored_token(stored)
        return nil unless record

        upgraded = secret_strategy.transform_secret(token)
        record.update_attribute(:token, upgraded) unless upgraded == stored
        record
      end

      def find_by_stored_token(stored)
        row = read { |db| DoorkeeperQueries::AccessGrantQueries::FindByToken.call(db, token: stored) }
        row && instantiate(row.attributes)
      end

      def cast_id(value)
        return value if value.is_a?(Integer)
        return nil if value.nil?

        Integer(value.to_s, 10)
      rescue ArgumentError, TypeError
        nil
      end

      def resource_owner_id_for(resource_owner)
        if resource_owner.respond_to?(:to_key)
          resource_owner.id
        else
          cast_id(resource_owner)
        end
      end
    end

    validates :application_id, :token, :expires_in, :redirect_uri, presence: true
    validates :resource_owner_id, presence: true
    validate :validate_token_uniqueness

    before_validation :generate_token, on: :create

    def initialize(attributes = nil)
      @new_record = true
      @destroyed = false
      @application = nil
      @saved_changes = {}
      super()
      @original_attributes = current_attributes
      assign_attributes(attributes) if attributes
    end

    def init_from_row(attributes)
      initialize
      @new_record = false
      @destroyed = false
      @saved_changes = {}
      attributes.each { |key, value| self[key] = value if COLUMN_NAMES.include?(key) }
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

    def attributes
      COLUMN_NAMES.index_with { |name| self[name] }
    end

    def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
    def new_record? = @new_record
    def persisted? = !(@new_record || @destroyed)
    def destroyed? = @destroyed
    def readonly? = false
    def strict_loading? = false
    def marked_for_destruction? = false

    def current_attributes
      COLUMN_NAMES.index_with { |name| self[name] }
    end

    def changes
      baseline = @original_attributes || {}
      current_attributes.each_with_object({}) { |(k, v), out| out[k] = [baseline[k], v] unless baseline[k] == v }
    end

    def changed? = changes.any?
    def has_changes_to_save? = changed?
    def saved_changes = @saved_changes || {}
    def saved_change_to_attribute?(name) = saved_changes.key?(name.to_s)

    def application
      return @application if @application && @application.id == application_id

      @application = Doorkeeper::Application.find_by(id: application_id) if application_id
    end

    def application=(record)
      self.application_id = record&.id
      @application = record
    end

    def application_id? = !application_id.nil?

    def scopes
      Doorkeeper::OAuth::Scopes.from_string(self[:scopes])
    end

    def scopes=(value)
      normalized = if value.is_a?(Array)
                     Doorkeeper::OAuth::Scopes.from_array(value).to_s
                   elsif value.is_a?(Doorkeeper::OAuth::Scopes)
                     value.to_s
                   else
                     Doorkeeper::OAuth::Scopes.from_string(value.to_s).to_s
                   end
      self[:scopes] = normalized
    end

    def scopes_string = self[:scopes]

    def includes_scope?(*required_scopes)
      required_scopes.blank? || required_scopes.any? { |scope| scopes.exists?(scope.to_s) }
    end

    def uses_pkce?
      self.class.pkce_supported? && code_challenge.present?
    end

    def expires_at
      expires_in && created_at && created_at + expires_in.seconds
    end

    def expired?
      !!(expires_in && expires_at && Time.now.utc > expires_at)
    end

    def expires_in_seconds
      return nil if expires_in.nil?
      return 0 unless expires_at

      expires = expires_at - Time.now.utc
      expires_sec = expires.seconds.round(0)
      expires_sec.positive? ? expires_sec : 0
    end

    def revoked?
      !!(revoked_at && revoked_at <= Time.now.utc)
    end

    def accessible?
      !expired? && !revoked?
    end

    def revoke(clock = Time)
      return if revoked?

      update_attribute(:revoked_at, clock.now.utc)
    end

    def plaintext_token
      if self.class.secret_strategy.allows_restoring_secrets?
        self.class.secret_strategy.restore_secret(self, :token)
      else
        @raw_token
      end
    end

    def as_json(_options = {})
      {
        resource_owner_id: resource_owner_id,
        scope: scopes.to_s,
        expires_in_seconds: expires_in_seconds,
        created_at: created_at.to_i,
      }
    end

    def read_attribute_for_serialization(key)
      public_send(key)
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

    def update_attribute(name, value)
      public_send(:"#{name}=", value)
      save(validate: false)
    end

    def transaction(&block)
      self.class.transaction(&block)
    end

    def lock!
      return self if new_record?

      row = self.class.read { |db| DoorkeeperQueries::AccessGrantQueries::FindForUpdate.call(db, id: id) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessGrant with 'id'=#{id.inspect}" unless row

      fresh = self.class.instantiate(row.attributes)
      COLUMN_NAMES.each { |name| self[name] = fresh[name] }
      @original_attributes = current_attributes
      self
    end

    def reload
      return self if new_record?

      row = self.class.read { |db| DoorkeeperQueries::AccessGrantQueries::Find.call(db, id: id) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessGrant with 'id'=#{id.inspect}" unless row

      init_from_row(row.attributes.to_h.transform_keys(&:to_s))
      self
    end

    def destroy
      return false if @destroyed

      self.class.write { |db| DoorkeeperQueries::AccessGrantQueries::Delete.call(db, id: id) }
      @destroyed = true
      true
    end
    alias destroy! destroy

    def ==(other)
      other.instance_of?(self.class) && id.present? && other.id == id
    end
    alias eql? ==

    def hash
      id.nil? ? object_id.hash : [self.class, id].hash
    end

    private

    def insert_record
      self.created_at ||= Time.current.floor(6)
      if token.blank?
        @raw_token = Doorkeeper::OAuth::Helpers::UniqueToken.generate
        self.class.secret_strategy.store_secret(self, :token, @raw_token)
      end
      binds = insert_binds
      row = self.class.write do |db|
        if id.present?
          DoorkeeperQueries::AccessGrantQueries::InsertWithId.call(db, **binds.merge(id: id))
        else
          DoorkeeperQueries::AccessGrantQueries::Insert.call(db, **binds)
        end
      end
      self.id = row.id
      self.created_at = row.created_at
      @original_attributes = current_attributes
      @new_record = false
      @destroyed = false
      true
    end

    def update_record
      binds = update_binds.merge(id: id)
      row = self.class.write { |db| DoorkeeperQueries::AccessGrantQueries::UpdateAll.call(db, **binds) }
      self.created_at = row&.created_at || created_at
      @original_attributes = current_attributes
      @new_record = false
      true
    end

    def insert_binds
      {
        application_id: application_id,
        code_challenge: code_challenge,
        code_challenge_method: code_challenge_method,
        created_at: created_at,
        expires_in: expires_in,
        redirect_uri: redirect_uri,
        resource_owner_id: resource_owner_id,
        revoked_at: revoked_at,
        scopes: self[:scopes].to_s,
        token: token,
      }
    end

    def update_binds
      {
        application_id: application_id,
        code_challenge: code_challenge,
        code_challenge_method: code_challenge_method,
        expires_in: expires_in,
        redirect_uri: redirect_uri,
        resource_owner_id: resource_owner_id,
        revoked_at: revoked_at,
        scopes: self[:scopes].to_s,
        token: token,
      }
    end

    def generate_token
      self.created_at ||= Time.current.floor(6)
      @raw_token = Doorkeeper::OAuth::Helpers::UniqueToken.generate
      self.class.secret_strategy.store_secret(self, :token, @raw_token)
    end

    def validate_token_uniqueness
      return if token.blank?

      exists = self.class.read do |db|
        if persisted? && id
          DoorkeeperQueries::AccessGrantQueries::ExistsToken.variant(:except_id).call(db, token: token, id: id)
        else
          DoorkeeperQueries::AccessGrantQueries::ExistsToken.call(db, token: token)
        end
      end
      errors.add(:token, :taken) if exists
    end
  end
end
