# frozen_string_literal: true

require 'ipaddr'

module Doorkeeper
  # Plain ActiveModel value object replacing Doorkeeper's ActiveRecord
  # AccessToken model. All SQL lives in DoorkeeperQueries::AccessTokenQueries.
  class AccessToken
    extend PlainModelTransaction
    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Validations::Callbacks
    include Redisable

    BATCH_SIZE = 1_000

    # Store inet values as IPAddr, matching PostgreSQL's inet type.
    class InetType < ActiveModel::Type::String
      def cast(value)
        return nil if value.nil?
        return value if value.is_a?(IPAddr)

        IPAddr.new(value.to_s)
      rescue IPAddr::InvalidAddressError, ArgumentError
        nil
      end

      def serialize(value)
        value.nil? ? nil : value.to_s
      end
    end

    attribute :id, :integer, limit: 8
    attribute :application_id, :integer, limit: 8
    attribute :created_at, :datetime
    attribute :expires_in, :integer
    attribute :last_used_at, :datetime
    attribute :last_used_ip, InetType.new
    attribute :refresh_token, :string
    attribute :resource_owner_id, :integer, limit: 8
    attribute :revoked_at, :datetime
    attribute :scopes, :string, default: ''
    attribute :token, :string

    COLUMN_NAMES = attribute_names.freeze

    class << self
      def table_name = 'oauth_access_tokens'
      def i18n_scope = :activerecord
      def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Doorkeeper::AccessToken')
      def column_names = COLUMN_NAMES
      def ignored_columns = []
      def primary_key = 'id'

      def current_scope = nil
      def global_current_scope = nil
      def default_scopes? = false
      def scope_attributes? = false
      def current_role
        return nil if Mastodon::QsqlRuntime.ar_free?

        ActiveRecord::Base.current_role if defined?(ActiveRecord::Base) && ActiveRecord::Base.respond_to?(:current_role)
      end

      def current_shard
        return nil if Mastodon::QsqlRuntime.ar_free?

        ActiveRecord::Base.current_shard if defined?(ActiveRecord::Base) && ActiveRecord::Base.respond_to?(:current_shard)
      end

      def current_preventing_writes
        return true if Mastodon::QsqlRuntime.ar_free?

        ActiveRecord::Base.current_preventing_writes if defined?(ActiveRecord::Base) && ActiveRecord::Base.respond_to?(:current_preventing_writes)
      end
      def refresh_token_revoked_on_use? = false

      def cache(&block)
        if !Mastodon::QsqlRuntime.ar_free? && defined?(ActiveRecord::Base) && ActiveRecord::Base.respond_to?(:cache)
          ActiveRecord::Base.cache(&block)
        else
          yield
        end
      end

      def instantiate(attributes)
        return if attributes.nil?

        record = allocate
        record.send(:init_from_row, attributes)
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
        find_by(id:) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessToken with 'id'=#{id.inspect}")
      end

      def find_by(id:)
        id = cast_id(id)
        return unless id && StatusGraph::Record::ID_RANGE.cover?(id)

        row = read { |db| DoorkeeperQueries::AccessTokenQueries::Find.call(db, id:) }
        instantiate(row.attributes) if row
      end

      def for_owner(application_id:, resource_owner_id:)
        row = read { |db| DoorkeeperQueries::AccessTokenQueries::FirstForOwner.call(db, application_id:, resource_owner_id:) }
        instantiate(row.attributes) if row
      end

      def purge_expired_and_revoked(now: Time.now.utc)
        [DoorkeeperQueries::AccessTokenQueries::DeleteExpired, DoorkeeperQueries::AccessTokenQueries::DeleteRevoked].each do |query|
          loop do
            removed = write { |db| query.call(db, now:, batch_size: BATCH_SIZE) }
            break if removed < BATCH_SIZE
          end
        end
      end

      def erase_old_ips(before:)
        loop do
          cleared = write { |db| DoorkeeperQueries::AccessTokenQueries::ClearLastUsedIp.call(db, before:, batch_size: BATCH_SIZE) }
          break if cleared < BATCH_SIZE
        end
      end

      # Move backwards so tokens created after the password change do not
      # enter a subsequent batch. Return only the IDs changed by this write.
      def revoke_for_owner!(resource_owner_id)
        before_id = nil
        loop do
          rows = write do |db|
            DoorkeeperQueries::AccessTokenQueries::RevokeForOwner.call(db, resource_owner_id:, before_id:, now: Time.now.utc, batch_size: BATCH_SIZE)
          end
          break if rows.empty?

          ids = rows.map(&:id)
          before_id = ids.min
          yield ids
          break if ids.size < BATCH_SIZE
        end
      end

      def each_streaming_batch(application_id, resource_owner)
        query = DoorkeeperQueries::AccessTokenQueries::StreamingIds
        binds = { application_id:, limit: BATCH_SIZE }
        binds[:resource_owner_id] = resource_owner.id if resource_owner
        loop do
          parts = []
          parts << :owner if resource_owner
          parts << :after if binds.key?(:after_id)
          rows = read { |db| query.variant(*parts).call(db, **binds) }
          break if rows.empty?

          yield rows.map(&:id)
          break if rows.size < BATCH_SIZE

          binds[:after_id] = rows.last.id
        end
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

        find_by_plaintext_token(:token, token)
      end

      def by_refresh_token(refresh_token)
        return nil if refresh_token.nil?

        find_by_plaintext_token(:refresh_token, refresh_token)
      end

      def matching_token_for(application, resource_owner, scopes, custom_attributes: nil, include_expired: true)
        resource_owner_id = resource_owner_id_for(resource_owner)
        return if resource_owner && !resource_owner_id

        limit = Doorkeeper.configuration.token_lookup_batch_size
        binds = { application_id: application&.id, resource_owner_id:, limit: }
        binds[:now] = Time.now.utc unless include_expired
        best = nil
        loop do
          parts = []
          parts << :unexpired unless include_expired
          parts << :after if binds.key?(:after_id)
          rows = read { |db| DoorkeeperQueries::AccessTokenQueries::AuthorizedCandidates.variant(*parts).call(db, **binds) }
          break if rows.empty?

          rows.each do |row|
            token = instantiate(row.attributes)
            next if best && best.created_at >= token.created_at
            next unless scopes_match?(token.scopes, scopes, application&.scopes) && custom_attributes_match?(token, custom_attributes)

            best = token
          end
          break if rows.size < limit

          binds[:after_id] = rows.last.id
        end
        best
      end

      def scopes_match?(token_scopes, param_scopes, app_scopes)
        return true if token_scopes.empty? && param_scopes.empty?

        token_scopes.sort == param_scopes.sort &&
          Doorkeeper::OAuth::Helpers::ScopeChecker.valid?(
            scope_str: param_scopes.to_s,
            server_scopes: Doorkeeper.config.scopes,
            app_scopes: app_scopes,
          )
      end

      def custom_attributes_match?(token, custom_attributes)
        return true if custom_attributes.nil?

        token_attribs = token.custom_attributes
        return true if token_attribs.blank? && custom_attributes.blank?

        Doorkeeper.config.custom_access_token_attributes.all? do |attribute|
          token_attribs[attribute] == custom_attributes[attribute]
        end
      end

      def extract_custom_attributes(attributes)
        attributes.with_indifferent_access.slice(*Doorkeeper.configuration.custom_access_token_attributes)
      end

      def find_or_create_for(application:, resource_owner:, scopes:, **token_attributes)
        scopes = Doorkeeper::OAuth::Scopes.from_string(scopes) if scopes.is_a?(String)

        if Doorkeeper.config.reuse_access_token
          custom_attributes = extract_custom_attributes(token_attributes)
          access_token = matching_token_for(
            application, resource_owner, scopes, custom_attributes: custom_attributes, include_expired: false,
          )
          return access_token if access_token&.reusable?
        end

        create_for(
          application: application,
          resource_owner: resource_owner,
          scopes: scopes,
          **token_attributes,
        )
      end

      def create_for(application:, resource_owner:, scopes:, **token_attributes)
        token_attributes[:application] = application
        token_attributes[:scopes] = scopes.to_s
        token_attributes[:resource_owner_id] = resource_owner_id_for(resource_owner)
        with_primary_role { create!(token_attributes) }
      end

      def revoke_all_for(application_id, resource_owner, clock = Time)
        owner_id = resource_owner_id_for(resource_owner)
        write do |db|
          DoorkeeperQueries::AccessTokenQueries::RevokeForApplicationOwner.call(
            db,
            application_id: application_id,
            resource_owner_id: owner_id,
            now: clock.now.utc
          )
        end
      end

      def last_used_by_application(resource_owner_id)
        rows = read { |db| DoorkeeperQueries::AccessTokenQueries::LastUsedByApplication.call(db, resource_owner_id: resource_owner_id) }
        rows.to_h { |row| [row.application_id, row.last_used_at] }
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

      def find_by_plaintext_token(attr, token)
        token = token.to_s
        record = find_by_stored(attr, secret_strategy.transform_secret(token))
        return record if record
        return nil unless fallback_secret_strategy

        stored = fallback_secret_strategy.transform_secret(token)
        record = find_by_stored(attr, stored)
        return nil unless record

        upgraded = secret_strategy.transform_secret(token)
        record.update_attribute(attr, upgraded) unless upgraded == stored
        record
      end

      def find_by_stored(attr, stored)
        case attr
        when :token
          attributes = Mastodon::RequestToken.fetch(stored) do
            read { |db| DoorkeeperQueries::AccessTokenQueries::FindByToken.call(db, token: stored)&.attributes }
          end
        when :refresh_token
          attributes = read { |db| DoorkeeperQueries::AccessTokenQueries::FindByRefreshToken.call(db, refresh_token: stored)&.attributes }
        else
          raise ArgumentError, "unsupported token attribute #{attr.inspect}"
        end

        instantiate(attributes) if attributes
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

    validates :token, presence: true
    validate :validate_token_uniqueness
    validate :validate_refresh_token_uniqueness, if: :use_refresh_token?

    before_validation :generate_token, on: :create
    before_validation :generate_refresh_token, on: :create, if: :use_refresh_token?

    def initialize(attributes = nil)
      @new_record = true
      @destroyed = false
      @application = nil
      @loaded_application_id = nil
      @saved_changes = {}
      @use_refresh_token = false
      super()
      @original_attributes = current_attributes
      assign_attributes(attributes) if attributes
    end

    def init_from_row(attributes)
      initialize
      @new_record = false
      @destroyed = false
      @saved_changes = {}
      assign_row_attributes(attributes)
      @original_attributes = current_attributes
      self
    end
    private :init_from_row

    def assign_row_attributes(attributes)
      attributes.to_h.each do |name, value|
        key = name.to_s
        @attributes.write_from_user(key, value) if @attributes.key?(key)
      end
    end
    private :assign_row_attributes

    def [](attribute)
      @attributes.fetch_value(attribute.to_s)
    end

    def []=(attribute, value)
      @attributes.write_from_user(attribute.to_s, value)
    end

    def attributes
      super.tap { |values| values['last_used_ip'] = values['last_used_ip']&.to_s }
    end

    def has_attribute?(name) = @attributes.key?(name.to_s)
    def new_record? = @new_record
    def persisted? = !(@new_record || @destroyed)
    def destroyed? = @destroyed
    def readonly? = false
    def strict_loading? = false
    def marked_for_destruction? = false

    def current_attributes = @attributes.to_hash
    private :current_attributes

    def changes
      COLUMN_NAMES.each_with_object({}) do |column, out|
        previous = @original_attributes[column]
        value = self[column]
        out[column] = [previous, value] unless previous == value
      end
    end

    def attribute_changed?(column) = @original_attributes[column] != self[column]
    private :attribute_changed?

    def changed? = COLUMN_NAMES.any? { |column| attribute_changed?(column) }
    def has_changes_to_save? = changed?
    def saved_changes = @saved_changes || {}
    def saved_change_to_attribute?(name) = saved_changes.key?(name.to_s)

    def changes_applied
      diff = changes
      @original_attributes = current_attributes
      @saved_changes = diff
    end

    COLUMN_NAMES.each do |column|
      define_method(:"will_save_change_to_#{column}?") { attribute_changed?(column) }
    end

    # Both hits and misses belong to this token only, never the next request.
    def application
      return @application if @loaded_application_id == application_id

      preload_application(Doorkeeper::Application.find_by(id: application_id))
    end

    def preload_application(record)
      @loaded_application_id = application_id
      @application = record
    end

    def application=(record)
      self.application_id = record&.id
      preload_application(record)
    end

    def web_push_subscriptions
      return [] unless persisted?

      Web::PushSubscription.for_token(id)
    end

    def application_id? = !application_id.nil?
    def resource_owner_id? = !resource_owner_id.nil?

    def use_refresh_token=(value)
      @use_refresh_token = !!value
    end

    def use_refresh_token?
      !!@use_refresh_token
    end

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

    def token_type = 'Bearer'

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

    def reusable?
      return false if expired?
      return true unless expires_in

      threshold_limit = 100 - Doorkeeper.config.token_reuse_limit
      expires_in_seconds >= threshold_limit * expires_in / 100
    end

    def acceptable?(scopes)
      accessible? && includes_scope?(*scopes)
    end

    def revoke(clock = Time)
      return if revoked?

      update_attribute(:revoked_at, clock.now.utc)
    end

    def update_last_used(request, clock = Time)
      update(last_used_at: clock.now.utc.floor(6), last_used_ip: request.remote_ip)
    end

    def push_to_streaming_api
      return unless revoked? || destroyed?

      redis.publish("timeline:access_token:#{id}", { event: :kill }.to_json)
    end

    def same_credential?(access_token)
      application_id == access_token.application_id && same_resource_owner?(access_token)
    end

    def same_resource_owner?(access_token)
      resource_owner_id == access_token.resource_owner_id
    end

    def plaintext_token
      if self.class.secret_strategy.allows_restoring_secrets?
        self.class.secret_strategy.restore_secret(self, :token)
      else
        @raw_token
      end
    end

    def plaintext_refresh_token
      if self.class.secret_strategy.allows_restoring_secrets?
        self.class.secret_strategy.restore_secret(self, :refresh_token)
      else
        @raw_refresh_token
      end
    end

    def revoke_previous_refresh_token!
      return unless self.class.refresh_token_revoked_on_use?

      old = previous_refresh_token.present? ? self.class.by_refresh_token(previous_refresh_token) : nil
      old&.revoke
      update_attribute(:previous_refresh_token, '') if respond_to?(:previous_refresh_token=)
    end

    def custom_attributes
      self.class.extract_custom_attributes(attributes)
    end

    def as_json(_options = {})
      {
        resource_owner_id: resource_owner_id,
        scope: scopes.to_s,
        expires_in: expires_in_seconds,
        application: { uid: application_id ? application&.uid : nil },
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

    def update_column(name, value)
      update_columns(name => value)
    end

    def update_columns(attributes)
      return false unless persisted?

      columns = attributes.keys.map(&:to_s)
      raise ArgumentError, 'unsupported access token column' unless (columns - (COLUMN_NAMES - ['id'])).empty?
      return true if columns.empty?

      assign_attributes(attributes)
      return false unless write_changed_columns(columns)

      columns.each { |column| @original_attributes[column] = self[column] }
      true
    end

    def transaction(&block)
      self.class.transaction(&block)
    end

    def with_lock
      self.class.transaction do
        lock!
        yield
      end
    end

    def lock!
      return self if new_record?

      row = self.class.read { |db| DoorkeeperQueries::AccessTokenQueries::FindForUpdate.call(db, id: id) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessToken with 'id'=#{id.inspect}" unless row

      assign_row_attributes(row.attributes)
      @original_attributes = current_attributes
      self
    end

    def reload
      return self if new_record?

      row = self.class.read { |db| DoorkeeperQueries::AccessTokenQueries::Find.call(db, id: id) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessToken with 'id'=#{id.inspect}" unless row

      init_from_row(row.attributes)
      self
    end

    def destroy
      return false if @destroyed

      self.class.write { |db| DoorkeeperQueries::AccessTokenQueries::Delete.call(db, id: id) }
      @destroyed = true
      push_to_streaming_api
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
      self.created_at ||= Time.now.utc
      if token.blank?
        @raw_token = Doorkeeper::OAuth::Helpers::UniqueToken.generate
        self.class.secret_strategy.store_secret(self, :token, @raw_token)
      end
      if use_refresh_token? && refresh_token.blank?
        @raw_refresh_token = Doorkeeper::OAuth::Helpers::UniqueToken.generate
        self.class.secret_strategy.store_secret(self, :refresh_token, @raw_refresh_token)
      end
      binds = insert_binds
      row = self.class.write do |db|
        if id.present?
          DoorkeeperQueries::AccessTokenQueries::InsertWithId.call(db, **binds.merge(id: id))
        else
          DoorkeeperQueries::AccessTokenQueries::Insert.call(db, **binds)
        end
      end
      self.id = row.id
      self.created_at = row.created_at
      @original_attributes = current_attributes
      @new_record = false
      @destroyed = false
      push_to_streaming_api
      true
    end

    def update_record
      raise ArgumentError, 'cannot change the ID of a persisted access token' if attribute_changed?('id')

      changed = COLUMN_NAMES.select { |column| attribute_changed?(column) }
      write_changed_columns(changed) if changed.any?
      @original_attributes = current_attributes
      @new_record = false
      push_to_streaming_api
      true
    end

    def write_changed_columns(columns)
      self.class.write do |db|
        DoorkeeperQueries::AccessTokenQueries::UpdateAll.call(db, id:, changed: columns, **insert_binds)
      end
    end

    def insert_binds
      {
        application_id: application_id,
        created_at: created_at&.floor(6),
        expires_in: expires_in,
        last_used_at: last_used_at&.floor(6),
        last_used_ip: last_used_ip&.to_s,
        refresh_token: refresh_token,
        resource_owner_id: resource_owner_id,
        revoked_at: revoked_at&.floor(6),
        scopes: self[:scopes].to_s,
        token: token,
      }
    end

    def generate_token
      self.created_at ||= Time.now.utc
      @raw_token = token_generator.generate(attributes_for_token_generator)
      self.class.secret_strategy.store_secret(self, :token, @raw_token)
      @raw_token
    end

    def generate_refresh_token
      @raw_refresh_token = Doorkeeper::OAuth::Helpers::UniqueToken.generate
      self.class.secret_strategy.store_secret(self, :refresh_token, @raw_refresh_token)
    end

    def attributes_for_token_generator
      {
        resource_owner_id: resource_owner_id,
        scopes: scopes,
        application: application,
        expires_in: expires_in,
        created_at: created_at,
      }.tap do |attributes|
        Doorkeeper.config.custom_access_token_attributes.each do |attribute_name|
          attributes[attribute_name] = public_send(attribute_name) if respond_to?(attribute_name)
        end
      end
    end

    def token_generator
      generator_name = Doorkeeper.config.access_token_generator
      generator = generator_name.constantize
      return generator if generator.respond_to?(:generate)

      raise Doorkeeper::Errors::UnableToGenerateToken, "#{generator} does not respond to `.generate`."
    rescue NameError
      raise Doorkeeper::Errors::TokenGeneratorNotFound, "#{generator_name} not found"
    end

    def validate_token_uniqueness
      return if token.blank?

      exists = self.class.read do |db|
        if persisted? && id
          DoorkeeperQueries::AccessTokenQueries::ExistsToken.variant(:except_id).call(db, token: token, id: id)
        else
          DoorkeeperQueries::AccessTokenQueries::ExistsToken.call(db, token: token)
        end
      end
      errors.add(:token, :taken) if exists
    end

    def validate_refresh_token_uniqueness
      return if refresh_token.blank?

      exists = self.class.read do |db|
        if persisted? && id
          DoorkeeperQueries::AccessTokenQueries::ExistsRefresh.variant(:except_id).call(db, refresh_token: refresh_token, id: id)
        else
          DoorkeeperQueries::AccessTokenQueries::ExistsRefresh.call(db, refresh_token: refresh_token)
        end
      end
      errors.add(:refresh_token, :taken) if exists
    end
  end
end
