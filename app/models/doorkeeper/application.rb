# frozen_string_literal: true

require 'uri'

module Doorkeeper
  # Plain ActiveModel value object replacing Doorkeeper's ActiveRecord
  # Application model. Every query is a named statement in
  # DoorkeeperQueries::ApplicationQueries.
  class Application
    extend PlainModelTransaction
    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Validations::Callbacks
    include Redisable

    APP_NAME_LIMIT = 60
    APP_REDIRECT_URI_LIMIT = 2_000
    APP_WEBSITE_LIMIT = 2_000
    COLUMN_NAMES = %w(
      id confidential created_at name owner_id owner_type redirect_uri scopes
      secret superapp uid updated_at website
    ).freeze

    class Collection
      include Enumerable

      attr_reader :conditions

      def initialize(parts: [], binds: {}, conditions: {}, rows: nil)
        @parts = parts.dup
        @binds = binds.dup
        @conditions = conditions.dup
        @rows = rows
      end

      def self.from_rows(rows)
        new(rows: rows)
      end

      def where(conditions = nil)
        return self if conditions.nil? || conditions.empty?

        dup_collection.tap { |c| c.send(:apply_conditions, conditions) }
      end

      def not(conditions = nil)
        dup_collection.tap { |c| c.send(:apply_negated_conditions, conditions || {}) }
      end

      def order(ordering)
        dup_collection.tap do |c|
          h = ordering.is_a?(Hash) ? ordering : { ordering => :asc }
          raise NotImplementedError, 'multi-column Application order is not supported' unless h.size == 1

          column, direction = h.first
          part = case [column.to_sym, direction.to_s.downcase]
                 when [:id, 'asc'] then :by_id_asc
                 when [:id, 'desc'] then :by_id_desc
                 when [:created_at, 'asc'] then :by_created_at_asc
                 when [:created_at, 'desc'] then :by_created_at_desc
                 else raise NotImplementedError, "unsupported Application order #{ordering.inspect}"
                 end
          c.parts << part
        end
      end

      def limit(value)
        dup_collection.tap do |c|
          c.parts << :limit
          c.binds[:limit] = value.to_i
        end
      end

      def offset(value)
        dup_collection.tap do |c|
          c.parts << :offset
          c.binds[:offset] = value.to_i
        end
      end

      def includes(*_args) = self
      def preload(*_args) = self

      def each(&block)
        return to_a.each unless block

        to_a.each(&block)
      end

      def to_a
        @rows ||= self.class.load_rows(@parts, @binds)
      end
      alias to_ary to_a
      alias all to_a
      alias load to_a

      def empty? = to_a.empty?
      def any?(*args, &block) = to_a.any?(*args, &block)
      def size = to_a.size
      alias length size
      def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
      def first(*) = to_a.first(*)
      def last(*) = to_a.last(*)
      def find_each(&block) = to_a.each(&block)
      def pluck(*columns) = to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }

      def find(id)
        cast = cast_id(id)
        record = cast && to_a.find { |r| r.id == cast }
        return record if record

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::Application with 'id'=#{id.inspect}"
      end

      def find_by(conditions)
        where(conditions).first
      end

      def find_by!(conditions)
        find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::Application")
      end

      def exists?(*args, &block)
        return any? if args.empty? && !block

        to_a.any?(*args, &block)
      end

      def page(number = 1, per: Kaminari.config.default_per_page)
        Kaminari.paginate_array(to_a, total_count: to_a.size).page(number).per(per)
      end

      def build(attributes = {})
        Application.new(@conditions.merge(attributes))
      end

      def create(attributes = {})
        record = build(attributes)
        record.save
        record
      end

      def create!(attributes = {})
        record = build(attributes)
        record.save!
        record
      end

      def delete_all
        ids = to_a.map(&:id)
        return 0 if ids.empty?

        Application.write { |db| DoorkeeperQueries::ApplicationQueries::DeleteByIds.call(db, ids: ids) }
        ids.size
      end

      def update_all(attributes)
        attrs = attributes.transform_keys(&:to_sym)
        ids = to_a.map(&:id)
        return 0 if ids.empty?

        if attrs.keys == [:name]
          Application.write { |db| DoorkeeperQueries::ApplicationQueries::UpdateNameByIds.call(db, ids: ids, name: attrs[:name]) }
          ids.size
        else
          raise NotImplementedError, "unsupported Application update_all #{attrs.keys.inspect}"
        end
      end

      def ==(other)
        to_a == (other.respond_to?(:to_a) ? other.to_a : other)
      end
      alias eql? ==
      def hash = to_a.hash
      def inspect = to_a.inspect

      def self.load_rows(parts, binds)
        rows = Application.read do |db|
          DoorkeeperQueries::ApplicationQueries::Collection.variant(*parts.uniq).call(db, **binds)
        end
        rows.map { |row| Application.instantiate(row.attributes) }
      end

      protected

      attr_reader :parts, :binds

      private

      def dup_collection
        self.class.new(parts: @parts, binds: @binds, conditions: @conditions, rows: @rows)
      end

      def apply_conditions(conditions)
        conditions.each do |key, value|
          key = key.to_sym
          case key
          when :id
            if value.nil?
              parts << :id_null
            elsif value.is_a?(Array)
              ids = value.map { |v| cast_id(v) }.compact
              if ids.empty?
                parts << :id_null
              else
                parts << :ids
                binds[:ids] = ids
              end
            else
              cast = cast_id(value)
              if cast
                parts << :id
                binds[:id] = cast
              else
                parts << :id_null
              end
            end
          when :uid
            parts << :uid
            binds[:uid] = value.to_s
          when :name
            parts << :name
            binds[:name] = value
          when :owner_id
            parts << :owner_id
            binds[:owner_id] = value
          when :owner_type
            parts << :owner_type
            binds[:owner_type] = value
          when :superapp
            parts << (value ? :superapp : :not_superapp)
          when :confidential
            parts << (value ? :confidential : :not_confidential)
          when :secret
            parts << :secret
            binds[:secret] = value
          else
            raise NotImplementedError, "unsupported Application filter #{key}"
          end
        end
        @conditions.merge!(conditions.transform_keys(&:to_sym))
        @rows = nil
      end

      def apply_negated_conditions(conditions)
        conditions.each do |key, value|
          case key.to_sym
          when :superapp
            raise NotImplementedError, 'unsupported negated Application superapp filter' unless value == true

            parts << :not_superapp
          when :confidential
            raise NotImplementedError, 'unsupported negated Application confidential filter' unless value == true

            parts << :not_confidential
          else
            raise NotImplementedError, "unsupported negated Application filter #{key}"
          end
        end
        @rows = nil
      end

      def cast_id(value)
        return value if value.is_a?(Integer)
        return nil if value.nil?

        Integer(value.to_s, 10)
      rescue ArgumentError, TypeError
        nil
      end
    end

    class PreloadedAssociation
      attr_reader :name

      def initialize(name)
        @name = name
        @loaded = false
        @target = nil
      end

      def target = @target
      def target=(value)
        @loaded = true
        @target = value
      end
      def loaded? = @loaded
      def loaded! = @loaded = true
      def set_inverse_instance(record) = record
      def set_strict_loading(record) = record
      def klass = nil
      def reflection = nil
      def mark_unloaded
        @loaded = false
        @target = nil
      end
    end

    attribute :id, :integer, limit: 8
    attribute :confidential, :boolean, default: true
    attribute :created_at, :datetime
    attribute :name, :string
    attribute :owner_id, :integer, limit: 8
    attribute :owner_type, :string
    attribute :redirect_uri, :string
    attribute :scopes, :string, default: ''
    attribute :secret, :string
    attribute :superapp, :boolean, default: false
    attribute :uid, :string
    attribute :updated_at, :datetime
    attribute :website, :string

    class << self
      def table_name = 'oauth_applications'
      def i18n_scope = :activerecord
      def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Doorkeeper::Application')
      def column_names = COLUMN_NAMES
      def ignored_columns = []
      def primary_key = 'id'

      # Plain models have no Rails connection; native fast paths must decline.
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

      def find(*ids)
        expects_array = ids.first.is_a?(Array)
        ids = ids.first if expects_array
        return [] if expects_array && ids.empty?

        results = ids.map { |id| find_one(id) }
        expects_array ? results : results.first
      end

      def find_one(id)
        cast = cast_id(id)
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::Application with 'id'=#{id.inspect}" unless cast

        row = read { |db| DoorkeeperQueries::ApplicationQueries::Find.call(db, id: cast) }
        return instantiate(row.attributes) if row

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::Application with 'id'=#{id.inspect}"
      end

      def find_by(attributes)
        return nil if attributes.nil?

        attrs = attributes.transform_keys(&:to_sym)
        if attrs.size == 1
          key, value = attrs.first
          case key
          when :id
            return nil if value.nil?

            row = read { |db| DoorkeeperQueries::ApplicationQueries::Find.call(db, id: value.to_i) }
            return row && instantiate(row.attributes)
          when :uid
            return nil if value.nil?

            row = read { |db| DoorkeeperQueries::ApplicationQueries::FindByUid.call(db, uid: value.to_s) }
            return row && instantiate(row.attributes)
          end
        end
        where(attrs).first
      rescue Mastodon::Persistence::RecordNotFound
        nil
      end

      def find_by!(attributes)
        find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::Application")
      end

      def where(conditions = nil)
        Collection.new.where(conditions)
      end

      def all = Collection.new
      def order(ordering) = Collection.new.order(ordering)
      def ordered_by(attribute, direction = :asc) = Collection.new.order(attribute => direction)
      def limit(value) = Collection.new.limit(value)
      def offset(value) = Collection.new.offset(value)
      def pluck(*columns) = Collection.new.pluck(*columns)
      def find_each(&block) = Collection.new.find_each(&block)

      def count(conditions = nil)
        return where(conditions).count unless conditions.nil?

        read { |db| DoorkeeperQueries::ApplicationQueries::CountAll.call(db) }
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

      def authorized_for(resource_owner)
        owner_id = resource_owner_id_for(resource_owner)
        rows = read { |db| DoorkeeperQueries::ApplicationQueries::AuthorizedFor.call(db, resource_owner_id: owner_id) }
        Collection.from_rows(rows.map { |row| instantiate(row.attributes) })
      end

      def revoke_tokens_and_grants_for(application_id, resource_owner)
        AccessToken.revoke_all_for(application_id, resource_owner)
        AccessGrant.revoke_all_for(application_id, resource_owner)
      end

      def by_uid(uid)
        find_by(uid: uid.to_s)
      end

      def by_uid_and_secret(uid, secret)
        app = by_uid(uid)
        return unless app
        return app if secret.blank? && !app.confidential?
        return unless app.secret_matches?(secret)

        app
      end

      def secret_strategy
        Doorkeeper.config.application_secret_strategy
      end

      def fallback_secret_strategy
        Doorkeeper.config.application_secret_fallback_strategy
      end

      private

      def cast_id(value)
        return value if value.is_a?(Integer)
        return nil if value.nil?

        Integer(value.to_s, 10)
      rescue ArgumentError, TypeError
        nil
      end

      def resource_owner_id_for(resource_owner)
        resource_owner.respond_to?(:to_key) ? resource_owner.id : resource_owner
      end
    end

    validates :name, presence: true, length: { maximum: APP_NAME_LIMIT }
    validates :redirect_uri, length: { maximum: APP_REDIRECT_URI_LIMIT }
    validates :website, length: { maximum: APP_WEBSITE_LIMIT }, if: :website?
    validates_with URLValidator, attributes: [:website], if: :website?
    validates :uid, presence: true
    validates :secret, presence: true, if: :secret_required?
    validates :confidential, inclusion: { in: [true, false] }
    validate :validate_redirect_uri
    validate :validate_uid_uniqueness
    validate :scopes_match_configured, if: :enforce_scopes?

    before_validation :generate_uid, :generate_secret, on: :create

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
    def scopes_previously_changed? = saved_change_to_attribute?('scopes')

    def association(name)
      @preloaded ||= {}
      @preloaded[name.to_sym] ||= PreloadedAssociation.new(name)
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

    def redirect_uri=(uris)
      self[:redirect_uri] = uris.is_a?(Array) ? uris.join("\n") : uris
    end

    def confirmation_redirect_uri
      redirect_uri.to_s.lines.first.to_s.strip
    end

    def redirect_uris
      redirect_uri.to_s.split
    end

    def confidential? = !!self[:confidential]
    def superapp? = !!self[:superapp]
    def website? = website.present?
    def owner? = owner_id.present?

    def owner
      return @owner if defined?(@owner) && @owner
      return nil if owner_id.blank? || owner_type.blank?

      @owner = if owner_type == 'User'
                 User.find_by(id: owner_id)
               end
    end

    def owner=(record)
      if record
        self.owner_type = record.class.name
        self.owner_id = record.id
        @owner = record
      else
        self.owner_type = nil
        self.owner_id = nil
        @owner = nil
      end
    end

    def access_tokens
      AccessToken.where(application_id: id)
    end

    def access_grants
      AccessGrant.where(application_id: id)
    end

    def created_users
      return [] if id.nil?

      rows = self.class.read { |db| ApplicationRegistrations::Queries::RegisteredUsers.call(db, application_id: id) }
      rows.map { |row| User.instantiate(row.user_attributes) }
    end

    def secret_matches?(input)
      return false if input.nil? || secret.nil?

      return true if self.class.secret_strategy.secret_matches?(input, secret)

      fallback = self.class.fallback_secret_strategy
      fallback ? fallback.secret_matches?(input, secret) : false
    end

    def plaintext_secret
      if self.class.secret_strategy.allows_restoring_secrets?
        self.class.secret_strategy.restore_secret(self, :secret)
      else
        @raw_secret
      end
    end

    def renew_secret
      @raw_secret = secret_generator.generate
      self.class.secret_strategy.store_secret(self, :secret, @raw_secret)
      @raw_secret
    end

    def authorized_for_resource_owner?(resource_owner)
      Doorkeeper.configuration.authorize_resource_owner_for_client.call(self, resource_owner)
    end

    def close_streaming_sessions(resource_owner = nil)
      scope = access_tokens
      scope = scope.where(resource_owner_id: resource_owner.id) unless resource_owner.nil?
      ids = scope.pluck(:id)
      return if ids.empty?

      payload = { event: :kill }.to_json
      ids.each_slice(1_000) do |batch|
        redis.pipelined do |pipeline|
          batch.each { |token_id| pipeline.publish("timeline:access_token:#{token_id}", payload) }
        end
      end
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

    def destroy
      return false if @destroyed

      close_streaming_sessions
      self.class.write do |db|
        DoorkeeperQueries::AccessTokenQueries::DeleteByApplicationId.call(db, application_id: id)
        DoorkeeperQueries::AccessGrantQueries::DeleteByApplicationId.call(db, application_id: id)
        DoorkeeperQueries::ApplicationQueries::Delete.call(db, id: id)
      end
      @destroyed = true
      true
    end
    alias destroy! destroy

    def reload
      return self if new_record?

      row = self.class.read { |db| DoorkeeperQueries::ApplicationQueries::Find.call(db, id: id) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::Application with 'id'=#{id.inspect}" unless row

      init_from_row(row.attributes.to_h.transform_keys(&:to_s))
      self
    end

    def as_json(options = {})
      if options[:as_owner] || (owner && owner_id == options[:current_resource_owner]&.id)
        {
          'id' => id,
          'name' => name,
          'uid' => uid,
          'secret' => plaintext_secret || secret,
          'redirect_uri' => redirect_uri,
          'scopes' => scopes.to_s,
          'confidential' => confidential?,
          'website' => website,
          'created_at' => created_at,
        }
      else
        json = { 'id' => id, 'name' => name, 'created_at' => created_at }
        json['uid'] = uid unless confidential?
        json
      end
    end

    def read_attribute_for_serialization(key)
      return plaintext_secret || secret if key.to_s == 'secret'

      public_send(key)
    end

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
      self.updated_at ||= Time.current.floor(6)
      generate_uid if uid.blank?
      generate_secret if secret.blank?
      binds = insert_binds
      row = self.class.write do |db|
        if id.present?
          DoorkeeperQueries::ApplicationQueries::InsertWithId.call(db, **binds.merge(id: id))
        else
          DoorkeeperQueries::ApplicationQueries::Insert.call(db, **binds)
        end
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @previously_changed = changes
      @original_attributes = current_attributes
      @new_record = false
      @destroyed = false
      true
    end

    def update_record
      self.updated_at = Time.current.floor(6)
      @previously_changed = changes
      binds = update_binds.merge(id: id, updated_at: updated_at)
      row = self.class.write { |db| DoorkeeperQueries::ApplicationQueries::UpdateAll.call(db, **binds) }
      self.updated_at = row&.updated_at || updated_at
      @saved_changes = @previously_changed
      @original_attributes = current_attributes
      @new_record = false
      true
    end

    def insert_binds
      {
        confidential: confidential?,
        created_at: created_at,
        name: name,
        owner_id: owner_id,
        owner_type: owner_type,
        redirect_uri: redirect_uri,
        scopes: self[:scopes].to_s,
        secret: secret,
        superapp: superapp?,
        uid: uid,
        updated_at: updated_at,
        website: website,
      }
    end

    def update_binds
      {
        confidential: confidential?,
        name: name,
        owner_id: owner_id,
        owner_type: owner_type,
        redirect_uri: redirect_uri,
        scopes: self[:scopes].to_s,
        secret: secret,
        superapp: superapp?,
        uid: uid,
        website: website,
      }
    end

    def generate_uid
      self.uid = Doorkeeper::OAuth::Helpers::UniqueToken.generate if uid.blank?
    end

    def generate_secret
      return if secret.present? || !secret_required?

      renew_secret
    end

    def secret_generator
      generator_name = Doorkeeper.config.application_secret_generator
      generator = generator_name.constantize
      return generator if generator.respond_to?(:generate)

      raise Doorkeeper::Errors::UnableToGenerateToken, "#{generator} does not respond to `.generate`."
    rescue NameError
      raise Doorkeeper::Errors::TokenGeneratorNotFound, "#{generator_name} not found"
    end

    def secret_required?
      true
    end

    def enforce_scopes?
      Doorkeeper.config.enforce_configured_scopes?
    end

    def scopes_match_configured
      return if scopes_string.blank?
      return if Doorkeeper::OAuth::Helpers::ScopeChecker.valid?(
        scope_str: scopes.to_s,
        server_scopes: Doorkeeper.config.scopes,
      )

      errors.add(:scopes, :not_match_configured)
    end

    def validate_uid_uniqueness
      return if uid.blank?

      exists = self.class.read do |db|
        if persisted? && id
          DoorkeeperQueries::ApplicationQueries::ExistsUid.variant(:except_id).call(db, uid: uid, id: id)
        else
          DoorkeeperQueries::ApplicationQueries::ExistsUid.call(db, uid: uid)
        end
      end
      errors.add(:uid, :taken) if exists
    end

    def validate_redirect_uri
      value = redirect_uri
      if value.blank?
        return if Doorkeeper.config.allow_blank_redirect_uri?(self)

        errors.add(:redirect_uri, :blank)
        return
      end

      value.split.each do |val|
        next if Doorkeeper::OAuth::NonStandard::IETF_WG_OAUTH2_OOB_METHODS.include?(val)

        uri = ::URI.parse(val)
        errors.add(:redirect_uri, :forbidden_uri) if forbidden_uri?(uri)
        errors.add(:redirect_uri, :fragment_present) unless uri.fragment.nil?
        errors.add(:redirect_uri, :unspecified_scheme) if unspecified_scheme?(uri)
        errors.add(:redirect_uri, :relative_uri) if relative_uri?(uri)
        errors.add(:redirect_uri, :secured_uri) if invalid_ssl_uri?(uri)
        errors.add(:redirect_uri, :invalid_uri) if unspecified_host?(uri)
      end
    rescue URI::InvalidURIError
      errors.add(:redirect_uri, :invalid_uri)
    end

    def forbidden_uri?(uri)
      Doorkeeper::OAuth::Helpers::URIChecker.script_scheme?(uri) ||
        Doorkeeper.config.forbid_redirect_uri.call(uri)
    end

    def unspecified_scheme?(uri)
      return true if uri.opaque.present?

      %w(localhost).include?(uri.try(:scheme))
    end

    def unspecified_host?(uri)
      uri.is_a?(URI::HTTP) && uri.host.blank?
    end

    def relative_uri?(uri)
      uri.scheme.nil? && uri.host.blank?
    end

    def invalid_ssl_uri?(uri)
      forces_ssl = Doorkeeper.config.force_ssl_in_redirect_uri
      non_https = uri.try(:scheme) == 'http'

      if forces_ssl.respond_to?(:call)
        forces_ssl.call(uri) && non_https
      else
        forces_ssl && non_https
      end
    end
  end
end
