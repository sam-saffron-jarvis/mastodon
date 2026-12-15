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

    COLUMN_NAMES = %w(
      id application_id created_at expires_in last_used_at last_used_ip
      refresh_token resource_owner_id revoked_at scopes token
    ).freeze

    SCOPE_ORDER_PARTS = %i(by_id_asc by_id_desc by_created_at_asc by_created_at_desc).freeze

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

    class BatchEnumerator
      include Enumerable

      def initialize(collection, batch_size)
        @collection = collection
        @batch_size = batch_size
      end

      def each
        return enum_for(:each) unless block_given?

        @collection.to_a.each_slice(@batch_size) { |slice| yield Collection.new(rows: slice) }
      end

      def find_each(&block) = each(&block)
      def delete_all = each.sum(&:delete_all)
      def update_all(attributes) = each.sum { |batch| batch.update_all(attributes) }
      def touch_all(*names) = each.sum { |batch| batch.touch_all(*names) }
      def ids = @collection.to_a.map(&:id)
    end

    class Collection
      include Enumerable

      attr_reader :conditions

      def initialize(parts: [], binds: {}, conditions: {}, rows: nil)
        @parts = parts.dup
        @binds = binds.dup
        @conditions = conditions.dup
        @rows = rows
        @static_rows = !rows.nil? && parts.empty? && binds.empty? && conditions.empty?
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
          raise NotImplementedError, 'multi-column AccessToken order is not supported' unless h.size == 1

          column, direction = h.first
          part = case [column.to_sym, direction.to_s.downcase]
                 when [:id, 'asc'] then :by_id_asc
                 when [:id, 'desc'] then :by_id_desc
                 when [:created_at, 'asc'] then :by_created_at_asc
                 when [:created_at, 'desc'] then :by_created_at_desc
                 else raise NotImplementedError, "unsupported AccessToken order #{ordering.inspect}"
                 end
          c.parts.reject! { |p| SCOPE_ORDER_PARTS.include?(p) }
          c.parts << part
        end
      end

      def ordered_by(attribute, direction = :asc) = order(attribute => direction)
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

      def not_revoked = where(revoked_at: nil)
      def revoked
        dup_collection.tap { |c| c.parts << :revoked }
      end
      def expired
        dup_collection.tap { |c| c.parts << :expired }
      end
      def not_expired
        dup_collection.tap { |c| c.parts << :not_expired }
      end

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
      def count(*args, &block)
        return to_a.count(*args, &block) if args.any? || block
        return to_a.size if @static_rows

        @rows = nil
        to_a.size
      end
      def first(*) = to_a.first(*)
      def last(*) = to_a.last(*)
      def pluck(*columns) = to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
      def ids = pluck(:id)
      def exists?(*args, &block) = args.empty? && !block ? any? : to_a.any?(*args, &block)

      def find(id)
        cast = cast_id(id)
        record = cast && to_a.find { |r| r.id == cast }
        return record if record

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessToken with 'id'=#{id.inspect}"
      end

      def find_by(conditions)
        where(conditions).first
      end

      def find_by!(conditions)
        find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessToken")
      end

      def find_each(&block) = to_a.each(&block)

      def find_in_batches(batch_size: 1000)
        to_a.each_slice(batch_size.to_i) { |batch| yield batch }
      end

      def in_batches(of: 1000, &block)
        return BatchEnumerator.new(self, of.to_i) unless block

        to_a.each_slice(of.to_i) { |slice| yield Collection.new(rows: slice) }
        self
      end

      def delete_all
        ids = to_a.map(&:id)
        return 0 if ids.empty?

        AccessToken.write { |db| DoorkeeperQueries::AccessTokenQueries::DeleteByIds.call(db, ids: ids) }
        ids.size
      end

      def update_all(attributes)
        attrs = attributes.transform_keys(&:to_sym)
        if attrs.one? && %i(token scopes resource_owner_id).include?(attrs.keys.first)
          # Credential changes deliberately require an exact token-ID scope.
          return 0 if @parts == [:id_null]
          raise ArgumentError, 'credential changes require an exact token ID' unless @parts == [:id]

          record = AccessToken.new(attrs)
          return record.send(:write_changed_columns, attrs.keys.map(&:to_s), id: @binds.fetch(:id)) ? 1 : 0
        end

        ids = to_a.map(&:id)
        return 0 if ids.empty?

        if attrs.keys == [:last_used_ip] && attrs[:last_used_ip].nil?
          AccessToken.write { |db| DoorkeeperQueries::AccessTokenQueries::ClearLastUsedIp.call(db, ids: ids) }
        elsif attrs.keys == [:revoked_at]
          now = (attrs[:revoked_at] || Time.now.utc).floor(6)
          AccessToken.write { |db| DoorkeeperQueries::AccessTokenQueries::TouchRevokedByIds.call(db, ids: ids, now: now) }
        else
          raise NotImplementedError, "unsupported AccessToken update_all #{attrs.keys.inspect}"
        end
        ids.size
      end

      def touch_all(*names, **attrs)
        updates = attrs.transform_keys(&:to_sym)
        names.each { |name| updates[name.to_sym] = Time.now.utc }
        raise NotImplementedError, 'AccessToken#touch_all requires revoked_at' unless updates.keys == [:revoked_at]

        ids = to_a.map(&:id)
        return 0 if ids.empty?

        now = updates[:revoked_at] || Time.now.utc
        AccessToken.write { |db| DoorkeeperQueries::AccessTokenQueries::TouchRevokedByIds.call(db, ids: ids, now: now) }
        ids.size
      end

      def ==(other)
        to_a == (other.respond_to?(:to_a) ? other.to_a : other)
      end
      alias eql? ==
      def hash = to_a.hash
      def inspect = to_a.inspect

      def self.load_rows(parts, binds)
        binds = binds.dup
        if parts.any? { |p| %i(revoked expired not_expired).include?(p) }
          binds[:now] ||= Time.now.utc
        end
        rows = AccessToken.read do |db|
          DoorkeeperQueries::AccessTokenQueries::Collection.variant(*parts.uniq).call(db, **binds)
        end
        rows.map { |row| AccessToken.instantiate(row.attributes) }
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
          when :token
            raise NotImplementedError, 'AccessToken token nil filter is not supported' if value.nil?

            parts << :token
            binds[:token] = value
          when :refresh_token
            raise NotImplementedError, 'AccessToken refresh_token nil filter is not supported' if value.nil?

            parts << :refresh_token
            binds[:refresh_token] = value
          when :application_id, :application
            value = value.id if key == :application && value.respond_to?(:id)
            if value.nil?
              parts << :application_id_null
            elsif value.is_a?(Array)
              parts << :application_ids
              binds[:application_ids] = value.map { |v| v.respond_to?(:id) ? v.id : cast_id(v) }.compact
            else
              parts << :application_id
              binds[:application_id] = cast_id(value)
            end
          when :resource_owner_id, :resource_owner
            value = value.id if key == :resource_owner && value.respond_to?(:id)
            if value.nil?
              parts << :resource_owner_id_null
            elsif value.is_a?(Array)
              parts << :resource_owner_ids
              binds[:resource_owner_ids] = value.map { |v| v.respond_to?(:id) ? v.id : cast_id(v) }.compact
            else
              parts << :resource_owner_id
              binds[:resource_owner_id] = resource_owner_id_for(value)
            end
          when :revoked_at
            raise NotImplementedError, 'AccessToken revoked_at supports only nil here' unless value.nil?

            parts << :revoked_null
          when :last_used_at
            if value.nil?
              parts << :last_used_null
            elsif value.is_a?(Range)
              if value.begin.nil? && value.end
                parts << :last_used_before
                binds[:cutoff] = value.end
              elsif value.begin && value.end.nil?
                parts << :last_used_after
                binds[:cutoff] = value.begin
              else
                raise NotImplementedError, 'AccessToken last_used_at bounded range is not supported'
              end
            else
              raise NotImplementedError, 'AccessToken last_used_at equality is not supported'
            end
          else
            raise NotImplementedError, "unsupported AccessToken filter #{key}"
          end
        end
        @conditions.merge!(conditions.transform_keys(&:to_sym))
        @rows = nil
      end

      def apply_negated_conditions(conditions)
        conditions.each do |key, value|
          case key.to_sym
          when :id
            ids = Array(value).filter_map { |id| cast_id(id) }
            next if ids.empty?

            parts << :except_ids
            binds[:except_ids] = (Array(binds[:except_ids]) + ids).uniq
          when :last_used_at
            raise NotImplementedError, 'unsupported negated AccessToken last_used_at filter' unless value.nil?

            parts << :last_used_present
          when :revoked_at
            raise NotImplementedError, 'unsupported negated AccessToken revoked_at filter' unless value.nil?

            parts << :revoked_present
          else
            raise NotImplementedError, "unsupported negated AccessToken filter #{key}"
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

      def resource_owner_id_for(value)
        if value.respond_to?(:to_key)
          value.id
        else
          cast_id(value)
        end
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
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessToken with 'id'=#{id.inspect}" unless cast

        row = read { |db| DoorkeeperQueries::AccessTokenQueries::Find.call(db, id: cast) }
        return instantiate(row.attributes) if row

        raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessToken with 'id'=#{id.inspect}"
      end

      def find_by(attributes)
        return nil if attributes.nil?

        attrs = attributes.transform_keys(&:to_sym)
        if attrs.size == 1
          key, value = attrs.first
          case key
          when :id
            return nil if value.nil?

            cast = cast_id(value)
            return nil unless cast

            row = read { |db| DoorkeeperQueries::AccessTokenQueries::Find.call(db, id: cast) }
            return row && instantiate(row.attributes)
          when :token
            return nil if value.nil?

            return find_by_stored(:token, secret_strategy.transform_secret(value.to_s))
          when :refresh_token
            return nil if value.nil?

            return find_by_stored(:refresh_token, secret_strategy.transform_secret(value.to_s))
          end
        end
        where(attrs).first
      rescue Mastodon::Persistence::RecordNotFound
        nil
      end

      def find_by!(attributes)
        find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessToken")
      end

      def where(conditions = nil)
        Collection.new.where(conditions)
      end

      def all = Collection.new
      def order(ordering) = Collection.new.order(ordering)
      def ordered_by(attribute, direction = :asc) = Collection.new.order(attribute => direction)
      def not_revoked = Collection.new.not_revoked
      def revoked = Collection.new.revoked
      def expired = Collection.new.expired

      def find_each(&block) = Collection.new.find_each(&block)

      def count(conditions = nil)
        return where(conditions).count unless conditions.nil?

        read { |db| DoorkeeperQueries::AccessTokenQueries::CountAll.call(db) }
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

      def by_previous_refresh_token(previous_refresh_token)
        find_by(refresh_token: previous_refresh_token)
      end

      def by_resource_owner(resource_owner)
        where(resource_owner_id: resource_owner_id_for(resource_owner))
      end

      def active_for(resource_owner)
        by_resource_owner(resource_owner).where(revoked_at: nil)
      end

      def authorized_tokens_for(application_id, resource_owner)
        by_resource_owner(resource_owner).where(application_id: application_id, revoked_at: nil)
      end

      def last_authorized_token_for(application_id, resource_owner)
        authorized_tokens_for(application_id, resource_owner).order(created_at: :desc).first
      end

      def matching_token_for(application, resource_owner, scopes, custom_attributes: nil, include_expired: true)
        tokens = authorized_tokens_for(application&.id, resource_owner)
        tokens = tokens.not_expired unless include_expired
        matching = tokens.to_a.select do |token|
          scopes_match?(token.scopes, scopes, application&.scopes) &&
            custom_attributes_match?(token, custom_attributes)
        end
        matching.max_by(&:created_at)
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

      def find_or_create_by(attributes = {})
        attrs = attributes.transform_keys(&:to_sym)
        record = where(attrs).first
        return record if record

        record = new(attrs)
        yield record if block_given?
        record.save!
        record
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
      @preloaded = {}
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
      COLUMN_NAMES.index_with { |name| self[name].is_a?(IPAddr) ? self[name].to_s : self[name] }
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

    def changes_applied
      diff = changes
      @original_attributes = current_attributes
      @saved_changes = diff
    end

    COLUMN_NAMES.each do |column|
      define_method(:"will_save_change_to_#{column}?") { changes.key?(column) }
    end

    def association(name)
      raise ArgumentError, "unsupported AccessToken association #{name}" unless name.to_sym == :application

      @preloaded ||= {}
      @preloaded[:application] ||= PreloadedAssociation.new(:application)
    end

    def application
      assoc = association(:application)
      return assoc.target if assoc.loaded?

      record = application_id ? Doorkeeper::Application.find_by(id: application_id) : nil
      assoc.target = record
      record
    end

    def application=(record)
      self.application_id = record&.id
      association(:application).target = record
    end

    def web_push_subscriptions
      return [] unless persisted?

      Web::PushSubscription.where(access_token_id: id)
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

      @original_attributes.merge!(current_attributes.slice(*columns))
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

      fresh = self.class.instantiate(row.attributes)
      COLUMN_NAMES.each { |name| self[name] = fresh[name] }
      @original_attributes = current_attributes
      self
    end

    def reload
      return self if new_record?

      row = self.class.read { |db| DoorkeeperQueries::AccessTokenQueries::Find.call(db, id: id) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Doorkeeper::AccessToken with 'id'=#{id.inspect}" unless row

      init_from_row(row.attributes.to_h.transform_keys(&:to_s))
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
      raise ArgumentError, 'cannot change the ID of a persisted access token' if changes.key?('id')

      changed = changes.keys
      write_changed_columns(changed) if changed.any?
      @original_attributes = current_attributes
      @new_record = false
      push_to_streaming_api
      true
    end

    def write_changed_columns(columns, id: self.id)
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
