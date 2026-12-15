# frozen_string_literal: true

# == Schema Information
#
# Table name: accounts
#
# Explicit qsql value object replacing the Account ActiveRecord model.
# All SQL lives in AccountQueries; public Ruby method names are preserved.
class Account
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveSupport::Callbacks
  include Paperclip::Callbacks
  include Paperclip::Validators
  include Attachmentable
  include Redisable

  BACKGROUND_REFRESH_INTERVAL = 1.week.freeze
  REFRESH_DEADLINE = 6.hours
  STALE_THRESHOLD = 1.day
  DEFAULT_FIELDS_SIZE = 4
  ATTRIBUTION_DOMAINS_LIMIT = AttributionDomains::ATTRIBUTION_DOMAINS_LIMIT
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  INSTANCE_ACTOR_ID = -99
  INSTANCE_ACTOR_USERNAME = 'mastodon.internal'

  USERNAME_RE = /[a-z0-9_]+([.-]+[a-z0-9_]+)*/i
  HOST_LABEL_CHAR = '[[:word:]ßς۽۾་〇]'
  MENTION_RE = %r{(?<![=/[:word:]])@((#{USERNAME_RE})(?:@#{HOST_LABEL_CHAR}+([.-]+#{HOST_LABEL_CHAR}+)*)?)}
  URL_PREFIX_RE = %r{\Ahttp(s?)://[^/]+}
  USERNAME_ONLY_RE = /\A#{USERNAME_RE}\z/i
  USERNAME_LENGTH_LIMIT = 30
  DISPLAY_NAME_LENGTH_LIMIT = 40
  NOTE_LENGTH_LIMIT = 500
  USERNAME_LENGTH_HARD_LIMIT = 2048
  DISPLAY_NAME_LENGTH_HARD_LIMIT = 2048
  NOTE_LENGTH_HARD_LIMIT = 20.kilobytes
  ATTRIBUTION_DOMAINS_HARD_LIMIT = 256
  ALSO_KNOWN_AS_HARD_LIMIT = 256

  AUTOMATED_ACTOR_TYPES = %w(Application Service).freeze

  PROTOCOLS = { 'ostatus' => 0, 'activitypub' => 1 }.freeze
  SUSPENSION_ORIGINS = { 'local' => 0, 'remote' => 1 }.freeze
  ID_SCHEMES = { 'username_ap_id' => 0, 'numeric_ap_id' => 1 }.freeze

  COLUMN_NAMES = %w(
    id actor_type also_known_as attribution_domains avatar_content_type avatar_description
    avatar_file_name avatar_file_size avatar_remote_url avatar_storage_schema_version
    avatar_updated_at collections_url created_at discoverable display_name domain
    feature_approval_policy featured_collection_url fields followers_url following_url
    header_content_type header_description header_file_name header_file_size
    header_remote_url header_storage_schema_version header_updated_at hide_collections
    id_scheme inbox_url indexable last_webfingered_at locked memorial moved_to_account_id
    note outbox_url protocol public_key requested_deletion_at requested_review_at
    reviewed_at sensitized_at shared_inbox_url show_featured show_media show_media_replies
    silenced_at suspended_at suspension_origin trendable updated_at uri url username
  ).freeze

  ATTRIBUTE_NAMES = COLUMN_NAMES

  class ArrayType < ActiveModel::Type::Value
    def cast(value)
      return nil if value.nil?
      return value if value.is_a?(Array)

      str = value.to_s
      if str.start_with?('{') && str.end_with?('}')
        PG::TextDecoder::Array.new.decode(str)
      else
        str.split(',').map(&:strip).reject(&:empty?)
      end
    rescue StandardError
      []
    end
  end

  class JsonType < ActiveModel::Type::Value
    def cast(value)
      value = JSON.parse(value) if value.is_a?(String)
      return value unless value.is_a?(Array)

      value.map { |field| field.is_a?(Hash) ? field.stringify_keys : field }
    rescue JSON::ParserError
      value
    end

    def serialize(value)
      value.nil? ? nil : JSON.generate(value)
    end
  end

  attribute :id, :integer, limit: 8
  attribute :actor_type, :string
  attribute :also_known_as, ArrayType.new
  attribute :attribution_domains, ArrayType.new, default: []
  attribute :avatar_content_type, :string
  attribute :avatar_description, :string, default: ''
  attribute :avatar_file_name, :string
  attribute :avatar_file_size, :integer
  attribute :avatar_remote_url, :string
  attribute :avatar_storage_schema_version, :integer
  attribute :avatar_updated_at, :datetime
  attribute :collections_url, :string
  attribute :created_at, :datetime
  attribute :discoverable, :boolean
  attribute :display_name, :string, default: ''
  attribute :domain, :string
  attribute :feature_approval_policy, :integer, default: 0
  attribute :featured_collection_url, :string
  attribute :fields, JsonType.new
  attribute :followers_url, :string, default: ''
  attribute :following_url, :string, default: ''
  attribute :header_content_type, :string
  attribute :header_description, :string, default: ''
  attribute :header_file_name, :string
  attribute :header_file_size, :integer
  attribute :header_remote_url, :string, default: ''
  attribute :header_storage_schema_version, :integer
  attribute :header_updated_at, :datetime
  attribute :hide_collections, :boolean
  attribute :id_scheme, :integer, default: 1
  attribute :inbox_url, :string, default: ''
  attribute :indexable, :boolean, default: false
  attribute :last_webfingered_at, :datetime
  attribute :locked, :boolean, default: false
  attribute :memorial, :boolean, default: false
  attribute :moved_to_account_id, :integer, limit: 8
  attribute :note, :string, default: ''
  attribute :outbox_url, :string, default: ''
  attribute :protocol, :integer, default: 0
  attribute :public_key, :string, default: ''
  attribute :requested_deletion_at, :datetime
  attribute :requested_review_at, :datetime
  attribute :reviewed_at, :datetime
  attribute :sensitized_at, :datetime
  attribute :shared_inbox_url, :string, default: ''
  attribute :show_featured, :boolean, default: true
  attribute :show_media, :boolean, default: true
  attribute :show_media_replies, :boolean, default: true
  attribute :silenced_at, :datetime
  attribute :suspended_at, :datetime
  attribute :suspension_origin, :integer
  attribute :trendable, :boolean
  attribute :updated_at, :datetime
  attribute :uri, :string
  attribute :url, :string
  attribute :username, :string, default: ''
  attribute :rank, :decimal

  # Explicit preload slot used by typed readers instead of ActiveRecord
  # associations. It only carries the already-fetched target; no lazy load.
  class PreloadedAssociation
    attr_reader :name

    def initialize(name)
      @name = name
      @loaded = false
      @target = nil
    end

    def target
      @target
    end

    def target=(value)
      @loaded = true
      @target = value
    end

    def loaded?
      @loaded
    end

    def loaded!
      @loaded = true
    end

    def set_inverse_instance(record)
      record
    end

    def set_strict_loading(record)
      record
    end

    def klass
      nil
    end

    def reflection
      nil
    end

    def mark_unloaded
      @loaded = false
      @target = nil
    end
  end

  PG_ERRORS = {
    PG::UniqueViolation => Mastodon::Persistence::RecordNotUnique,
    PG::NotNullViolation => Mastodon::Persistence::NotNullViolation,
    PG::ForeignKeyViolation => Mastodon::Persistence::InvalidForeignKey,
    PG::CheckViolation => Mastodon::Persistence::CheckViolation,
    PG::ExclusionViolation => Mastodon::Persistence::ExclusionViolation,
    PG::NumericValueOutOfRange => Mastodon::Persistence::RangeError,
    PG::StringDataRightTruncation => Mastodon::Persistence::ValueTooLong,
    PG::TRSerializationFailure => Mastodon::Persistence::SerializationFailure,
    PG::TRDeadlockDetected => Mastodon::Persistence::Deadlocked,
    PG::QueryCanceled => Mastodon::Persistence::QueryCanceled,
  }.freeze

  # Explicit, query-backed collection for Account reads. Only the named
  # fragments in AccountQueries::Collection are exposed.
  class Collection
    include Enumerable

    SCOPES = {
      local: :local,
      remote: :remote,
      activitypub: :activitypub,
      without_internal: :without_internal,
      without_instance_actor: :without_instance_actor,
      without_suspended: :without_suspended,
      without_requested_deletion: :without_requested_deletion,
      suspended: :suspended,
      silenced: :silenced,
      without_silenced: :without_silenced,
      sensitized: :sensitized,
      without_memorial: :without_memorial,
      non_automated: :non_automated,
      discoverable: :discoverable,
      without_unapproved: :unapproved,
      moved_null: :moved_null,
      feature_policy_nonzero: :feature_policy_nonzero,
      prunable: :prunable,
      with_account_stat: :with_account_stat,
    }.freeze

    ORDERINGS = {
      active: :by_activity,
      partitioned: :partitioned,
      id_asc: :by_id_asc,
      id_desc: :recent,
      recent_status: :by_recent_status,
    }.freeze

    def initialize(kind: :base, parts: [], binds: {})
      @kind = kind
      @parts = parts.dup
      @binds = binds.dup
      @loaded = nil
    end

    def where(conditions = nil)
      return self if conditions.nil?

      dup_collection.tap { |c| c.send(:apply_conditions, conditions) }
    end

    def not(conditions = nil)
      dup_collection.tap { |c| c.send(:apply_negated_conditions, conditions) }
    end

    def order(ordering)
      key = if ordering.is_a?(Hash)
              column, direction = ordering.first
              :"#{column}_#{direction.to_s.downcase}"
            else
              ordering
            end
      part = ORDERINGS[key]
      return self unless part

      dup_collection.tap do |c|
        c.parts.reject! { |existing| ORDERINGS.value?(existing) }
        c.parts << part
      end
    end

    def recent = order(:id_desc)
    def partitioned = order(:partitioned)

    def dormant
      dup_collection.tap do |scope|
        scope.parts << :dormant
        scope.binds[:dormant_cutoff] = 1.month.ago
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

    def includes(*)
      self
    end

    def references(*)
      self
    end

    def preload(*)
      self
    end

    SCOPES.each do |name, fragment|
      define_method(name) do
        dup_collection.tap { |c| c.parts << fragment }
      end
    end

    def searchable
      without_unapproved.without_suspended.moved_null
    end

    def matches_uri_prefix(value)
      dup_collection.tap do |scope|
        scope.parts << :uri_prefix
        scope.binds[:uri_prefix] = value
      end
    end

    def or(other)
      rows = to_a
      other_rows = other.respond_to?(:to_a) ? other.to_a : Array(other)
      self.class.new(kind: :static).tap { |c| c.load_rows((rows + other_rows).uniq(&:id)) }
    end

    def merge(other)
      return self unless other.respond_to?(:to_a)

      if defined?(Follow::Collection) && other.is_a?(Follow::Collection)
        follows = other.to_a
        wanted = if other.parts.include?(:target_account_id) || other.conditions.key?(:target_account)
                   follows.map(&:account_id)
                 else
                   follows.map(&:target_account_id)
                 end
        rows = where(id: wanted.uniq).to_a.index_by(&:id)
        return self.class.new(kind: :static).load_rows(wanted.uniq.filter_map { |id| rows[id] })
      end

      ids = to_a.map(&:id)
      other_ids = other.to_a.map(&:id)
      self.class.new(kind: :base, parts: [:ids], binds: { ids: ids & other_ids })
    end

    def <<(account)
      expected = { followers: [:without_requested_deletion], following: [:without_requested_deletion], endorsed: [] }
      unless expected.key?(kind) && parts == expected.fetch(kind) && binds.keys == [:account_id]
        raise ArgumentError, 'cannot append to a filtered account collection'
      end
      unless account.is_a?(Account) && account.persisted? && !account.unavailable?
        raise ArgumentError, 'a persisted available account is required'
      end

      owner = Account.find(binds.fetch(:account_id))
      case kind
      when :followers then account.follow!(owner)
      when :following then owner.follow!(account)
      when :endorsed then owner.account_pins.find_or_create_by!(target_account: account)
      end
      @loaded = nil
      self
    end

    def select(*_columns, &block)
      return to_a.select(&block) if block

      dup_collection
    end

    def merge!(other)
      if other.is_a?(self.class)
        parts.concat(other.parts)
        binds.merge!(other.binds)
        @loaded = nil
        self
      else
        merged = merge(other)
        @kind = merged.kind
        @parts = merged.parts.dup
        @binds = merged.binds.dup
        @loaded = nil
        self
      end
    end

    def find(id)
      cast = Account.cast_id(id)
      # Preserve membership of materialized collections and SQL pages.
      record = if cast && (@loaded || kind == :static || parts.intersect?(%i(limit offset)))
                 to_a.find { |account| account.id == cast }
               elsif cast && (!parts.include?(:id) || binds[:id] == cast)
                 where(id: cast).first
               end
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Account with 'id'=#{id.inspect}"
    end

    def find_by(conditions = nil)
      return first if conditions.nil?

      where(conditions).first
    end

    def find_by!(conditions = nil)
      find_by(conditions) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Account")
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      load_rows unless @loaded
      @loaded
    end
    alias to_ary to_a
    alias all to_a
    alias load to_a

    def empty? = to_a.empty?
    def any?(*args, &block) = to_a.any?(*args, &block)
    def size = to_a.size
    alias length size
    def count(*args, &block)
      return to_a.size if args.empty? && !block && @kind == :static
      return to_a.count(*args, &block) if args.any? || block

      @loaded = nil unless @kind == :static
      to_a.size
    end
    def reload
      @loaded = nil unless @kind == :static
      to_a
      self
    end
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def take(n = 1) = to_a.take(n)
    def [](index) = to_a[index]
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect
    def index_by(&block) = to_a.index_by(&block)
    def to_h(&block) = to_a.to_h(&block)
    def include?(record) = to_a.include?(record)
    def pluck(*columns) = to_a.map { |record| columns.size == 1 ? record.public_send(columns.first) : columns.map { |c| record.public_send(c) } }
    def pick(*columns) = pluck(*columns).first
    def exists?(conditions = nil)
      return false if conditions == false
      conditions = { id: conditions } if conditions && !conditions.is_a?(Hash)
      if kind == :static
        return to_a.any? unless conditions

        return to_a.any? do |account|
          conditions.all? { |key, value| value.is_a?(Array) ? value.include?(account.public_send(key)) : account.public_send(key) == value }
        end
      end

      scope = conditions ? where(conditions) : self
      return false if scope.parts.include?(:limit) && scope.binds[:limit].zero?

      scope.limit(1).any?
    end
    def with_domain(domain) = where(domain: domain)
    def inboxes
      urls = to_a.select(&:activitypub?).map(&:preferred_inbox_url).compact.uniq
      DeliveryFailureTracker.without_unavailable(urls)
    end
    def ids = pluck(:id)
    def destroy_all
      records = to_a
      records.each(&:destroy)
      records.size
    end
    def delete_all
      records = to_a
      return 0 if records.empty?

      Account.write { |db| records.each { |record| AccountQueries::Delete.call(db, id: record.id) } }
      records.size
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
    def find_each(&block) = to_a.each(&block)
    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size.to_i) { |batch| yield batch }
    end
    def in_batches(of: 1000, &block)
      return enum_for(:in_batches, of:) unless block

      find_in_batches(batch_size: of, &block)
    end
    def distinct = self
    def reorder(ordering = nil) = ordering.nil? ? self : order(ordering)
    def where_not(conditions) = not(conditions)
    def not_excluded_by_account(account)
      excluded = account.excluded_from_timeline_account_ids
      excluded.empty? ? self : send(:not, id: excluded)
    end
    def not_domain_blocked_by_account(account)
      domains = account.excluded_from_timeline_domains
      domains.empty? ? self : send(:not, domain: domains)
    end
    def page(number)
      return Kaminari.paginate_array(to_a).page(number) if kind == :static

      per_page = Account.default_per_page
      page = PagedCollection.new(kind: kind, parts: parts, binds: binds)
      page = page.order(:id_asc) if kind == :base && !parts.intersect?(ORDERINGS.values)
      page.limit(per_page).offset(([number.to_i, 1].max - 1) * per_page)
    end

    def paginate_by_max_id(limit, max_id = nil, since_id = nil)
      cursor_page(limit, max_id: max_id, after_id: since_id, order: :id_desc)
    end

    def to_a_paginated_by_id(limit, options = {})
      if options[:min_id].present?
        cursor_page(limit, max_id: options[:max_id], after_id: options[:min_id], order: :id_asc).to_a.reverse
      else
        paginate_by_max_id(limit, options[:max_id], options[:since_id]).to_a
      end
    end
    def current_scope = nil
    def unscoped = self
    def readonly = self
    def none? = empty?
    def dup_collection
      self.class.new(kind: @kind, parts: @parts, binds: @binds)
    end

    def load_rows(rows = nil)
      if rows
        @kind = :static
        @loaded = rows
      else
        @loaded = load_from_db
      end
      self
    end

    protected

    attr_reader :kind, :parts, :binds

    private

    def cursor_page(limit, max_id:, after_id:, order:)
      if kind == :static
        records = to_a.select do |account|
          (max_id.blank? || account.id < max_id.to_i) && (after_id.blank? || account.id > after_id.to_i)
        end.sort_by(&:id)
        records.reverse! if order == :id_desc
        return self.class.new(kind: :static).load_rows(records.first(limit))
      end

      order(order).limit(limit).tap do |scope|
        if max_id.present?
          scope.parts << :id_lt
          scope.binds[:max_id] = max_id.to_i
        end
        if after_id.present?
          scope.parts << :id_gt
          scope.binds[:since_id] = after_id.to_i
        end
      end
    end

    def apply_conditions(conditions)
      return unless conditions.is_a?(Hash)

      conditions.each do |key, value|
        case key.to_sym
        when :id
          if value.is_a?(Array)
            raise ArgumentError if value.any? { |v| v.respond_to?(:to_sql) }
            ids = value.filter_map { |v| Account.cast_id(v) }
            if ids.empty?
              parts << :id_null
            else
              parts << :ids
              binds[:ids] = ids
            end
          elsif value.respond_to?(:to_sql)
            raise NotImplementedError, 'subquery values require an explicit named query'
          elsif value.nil?
            parts << :id_null
          else
            cast = Account.cast_id(value)
            if cast.nil?
              parts << :id_null
            else
              parts << :id
              binds[:id] = cast
            end
          end
        when :domain
          if value.nil?
            parts << :domain_null
          elsif value.is_a?(Array)
            parts << :domains
            binds[:domains] = value
          elsif value.respond_to?(:to_sql)
            raise NotImplementedError, 'subquery values require an explicit named query'
          else
            parts << :domain
            binds[:domain] = value
          end
        when :uri
          if value.nil?
            parts << :uri_null
          elsif value.respond_to?(:to_sql)
            raise NotImplementedError, 'subquery values require an explicit named query'
          else
            parts << :uri
            binds[:uri] = value
          end
        when :username
          if value.is_a?(Array)
            parts << :username_lower
            binds[:usernames] = value.map { |v| v.to_s.downcase }
          else
            parts << :username
            binds[:username] = value
          end
        when :suspended_at
          parts << (value.nil? ? :suspended_null : :suspended)
        when :requested_deletion_at
          parts << (value.nil? ? :without_requested_deletion : :requested_deletion)
        when :moved_to_account_id
          if value.nil?
            parts << :moved_null
          else
            raise NotImplementedError, 'moved_to_account_id filter is not supported'
          end
        when :discoverable
          parts << (value ? :discoverable : :not_discoverable)
        when :locked
          parts << (value ? :locked : :not_locked)
        when :memorial
          parts << (value ? :memorial : :without_memorial)
        when :indexable
          parts << (value ? :indexable : :not_indexable)
        when :show_media
          parts << (value ? :show_media : :not_show_media)
        when :show_featured
          parts << (value ? :show_featured : :not_show_featured)
        when :hide_collections
          parts << (value ? :hide_collections : :not_hide_collections)
        when :silenced_at
          parts << (value.nil? ? :without_silenced : :silenced)
        when :sensitized_at
          parts << :sensitized unless value.nil?
        when :actor_type
          parts << :actor_type
          binds[:actor_type] = value
        else
          raise NotImplementedError, "unsupported Account filter #{key}"
        end
      end
    end

    def apply_negated_conditions(conditions)
      return unless conditions.is_a?(Hash)

      conditions.each do |key, value|
        case key.to_sym
        when :id
          if value.is_a?(Array)
            parts << :except_ids
            binds[:except_ids] = value.map(&:to_i)
          else
            parts << :except_id
            binds[:except_id] = value.to_i
          end
        when :domain
          if value.nil?
            parts << :remote
          elsif value.is_a?(Array)
            parts << :uris_not
            binds[:except_domains] = value.map { |v| v.to_s.downcase }
          else
            parts << :not_domain
            binds[:except_domain] = value
          end
        when :uri
          parts << :uri
          # negated uri is not needed by the current callers
          raise NotImplementedError, 'negated uri filter is not supported'
        when :suspended_at
          parts << :without_suspended if value.nil?
        when :moved_to_account_id
          raise NotImplementedError, 'unsupported negated Account moved_to_account_id value' unless value.nil?

          parts << :moved_present
        else
          raise NotImplementedError, "unsupported negated Account filter #{key}"
        end
      end
    end

    def load_from_db
      if kind == :static
        []
      else
        parts = self.parts.uniq
        if kind != :base
          parts << (parts.intersect?(ORDERINGS.values) ? :"#{kind}_unordered" : kind)
        end
        rows = Account.read { |db| AccountQueries::Collection.variant(*parts).call(db, **binds) }
        rows.map { |row| Account.instantiate(row.account_attributes) }
      end
    end
  end

  class PagedCollection < Collection
    include Kaminari::PageScopeMethods

    def default_per_page = Account.default_per_page
    def max_per_page = Kaminari.config.max_per_page
    def max_pages = Kaminari.config.max_pages
    def limit_value = binds[:limit]
    def offset_value = binds[:offset]

    def total_count
      filters = parts.uniq - ORDERINGS.values - %i(limit offset)
      filters << :"#{kind}_unordered" unless kind == :base
      Account.read { |db| AccountQueries::CountCollection.variant(*filters).call(db, **binds.except(:limit, :offset)) }
    end
  end

  class << self
    def i18n_scope = :activerecord

    def table_name = 'accounts'

    def primary_key = 'id'

    def column_names = COLUMN_NAMES

    def protocols = PROTOCOLS

    def normalize_value_for(name, value)
      case name.to_sym
      when :username
        value&.to_s&.squish
      when :attribution_domains
        Array(value).filter_map { |domain| domain.to_s.strip.delete_prefix('http://').delete_prefix('https://').delete_prefix('*.').presence }.uniq
      else
        value
      end
    end

    def ignored_columns = %w(private_key)

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, 'Account')
    end

    def reflect_on_association(_name) = nil
    def schema_cache = nil

    def arel_table
      @arel_table ||= Arel::Table.new(:accounts)
    end

    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false

    def readonly_attributes
      attribute_names - %w(statuses_count following_count followers_count)
    end

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      attrs = attrs.transform_keys(&:to_s).except('private_key')
      record = allocate
      record.send(:init_from_row, attrs)
      record
    end

    def cast_id(value)
      ID_TYPE.serialize(ID_TYPE.cast(value))
    rescue ActiveModel::RangeError
      nil
    end

    def find(*ids)
      expects_array = ids.first.is_a?(Array)
      ids = ids.first if expects_array
      return [] if expects_array && ids.empty?

      ids = ids.compact.uniq
      case ids.size
      when 0
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} without an ID"
      when 1
        result = find_one(ids.first)
        expects_array ? [result] : result
      else
        find_some(ids)
      end
    end

    def find_by(attributes)
      case attributes
      when Hash
        attrs = attributes.transform_keys(&:to_sym)
        if attrs.size == 1
          key, value = attrs.first
          case key
          when :id
            return nil if value.nil?

            return find_by_id(value)
          when :uri
            return nil if value.nil?

            row = Account.read { |db| AccountQueries::FindByUri.call(db, uri: value) }
            return row && instantiate(row.account_attributes)
          when :username
            return find_local(value)
          when :domain
            return nil if value.nil?

            row = Account.read { |db| AccountQueries::FindByDomain.call(db, domain: value) }
            return row && instantiate(row.account_attributes)
          end
        elsif attrs.keys.sort == %i(domain username)
          return find_remote(attrs[:username], attrs[:domain])
        end
        where(attrs).first
      when String, Integer
        find_by_id(attributes)
      else
        nil
      end
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find #{name}")
    end

    def find_by_owner_email(email)
      row = read { |db| AccountQueries::ByOwnerEmail.call(db, email:) }
      row && instantiate(row.account_attributes)
    end

    def prunable = Collection.new.prunable

    def find_local(username)
      find_remote(username, nil)
    end

    def find_local!(username)
      find_local(username) || raise(Mastodon::Persistence::RecordNotFound)
    end

    def find_remote(username, domain)
      return if domain == 'handle.invalid'

      query = domain.nil? ? AccountQueries::ByUsernameAndDomain.variant(:local) : AccountQueries::ByUsernameAndDomain.variant(:remote)
      binds = { username: username }
      binds[:domain] = domain unless domain.nil?
      row = Account.read { |db| query.call(db, **binds) }
      row && instantiate(row.account_attributes)
    end

    def find_remote!(username, domain)
      find_remote(username, domain) || raise(Mastodon::Persistence::RecordNotFound)
    end

    def representative
      find(INSTANCE_ACTOR_ID).tap do |actor|
        actor.ensure_keys!
        actor.update!(username: INSTANCE_ACTOR_USERNAME) if actor.username.include?(':')
      end
    rescue Mastodon::Persistence::RecordNotFound
      create!(id: INSTANCE_ACTOR_ID, actor_type: 'Application', locked: true, username: INSTANCE_ACTOR_USERNAME)
    end

    def find_or_initialize_by(attributes)
      where(attributes).first || new(attributes)
    end

    def where(conditions = nil)
      collection = Collection.new
      conditions.nil? ? collection : collection.where(conditions)
    end

    def none
      Collection.new(kind: :static).load_rows([])
    end

    def exists?(conditions = nil)
      where.exists?(conditions)
    end

    def all
      Collection.new
    end

    def order(ordering)
      all.order(ordering)
    end

    def last
      order(id: :desc).limit(1).first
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

    def includes(*_associations)
      where
    end

    def eager_load(*_associations)
      where
    end

    def preload(*_associations)
      where
    end

    def select(*columns, &block)
      where.select(*columns, &block)
    end

    def local
      where.local
    end

    def remote
      where.remote
    end

    def activitypub
      where.activitypub
    end

    def without_internal
      where.without_internal
    end

    def without_instance_actor
      where.without_instance_actor
    end

    def without_suspended
      where.without_suspended
    end

    def without_requested_deletion
      where.without_requested_deletion
    end

    def suspended
      where.suspended
    end

    def silenced
      where.silenced
    end

    def without_silenced
      where.without_silenced
    end

    def sensitized
      where.sensitized
    end

    def recent
      where.recent
    end

    def non_automated
      where.non_automated
    end

    def searchable = where.searchable

    def discoverable
      searchable.without_silenced.with_account_stat.where(discoverable: true)
    end

    def without_memorial
      where.without_memorial
    end

    def with_username(value)
      if value.is_a?(Array)
        where(username: value)
      else
        where(username: value)
      end
    end

    def with_domain(value)
      return where(domain: nil) if value.nil?

      where(domain: value.to_s.downcase)
    end

    def by_domain_and_subdomains(domain)
      where(domain: Instance.by_domain_and_subdomains(domain).pluck(:domain))
    rescue NotImplementedError
      where(domain: domain)
    end

    def by_recent_status
      order(:recent_status)
    end

    def by_recent_activity
      where.order(:active)
    end

    def dormant
      all.dormant
    end

    def auditable
      where(id: Admin::ActionLog.select(:account_id)) rescue where
    end

    def not_excluded_by_account(account)
      excluded = account.excluded_from_timeline_account_ids
      excluded.empty? ? where : where.not(id: excluded)
    end

    def not_domain_blocked_by_account(account)
      domains = account.excluded_from_timeline_domains
      domains.empty? ? where : where.not(domain: domains)
    end

    def matches_username(value)
      Collection.new(parts: [:username_prefix], binds: { username_prefix: "#{value}%" })
    end

    def matches_display_name(value)
      Collection.new(parts: [:display_name_prefix], binds: { display_name_prefix: "#{value}%" })
    end

    def matches_uri_prefix(value) = where.matches_uri_prefix(value)

    def duplicate_uris
      where
    end

    def paginate_by_max_id(limit, max_id = nil, since_id = nil)
      all.paginate_by_max_id(limit, max_id, since_id)
    end

    def search_for(terms, limit: Search::DEFAULT_LIMIT, offset: 0)
      read_ranked_accounts(AccountQueries::Search, tsquery: search_query(terms), limit:, offset:)
    end

    def advanced_search_for(terms, account, limit: Search::DEFAULT_LIMIT, following: false, offset: 0)
      query = following ? AccountQueries::AdvancedSearchFollowing : AccountQueries::AdvancedSearch
      read_ranked_accounts(query, id: account.id, tsquery: search_query(terms), limit:, offset:)
    end

    def search_query(terms)
      "' #{terms.gsub(Search::DISALLOWED_TSQUERY_CHARACTERS, ' ')} ':*"
    end
    private :search_query

    def inboxes
      urls = Account.read { |db| AccountQueries::Inboxes.call(db) }
      DeliveryFailureTracker.without_unavailable(urls.compact)
    end

    def from_text(text)
      return [] if text.blank?

      text.scan(MENTION_RE).map { |match| match.first.split('@', 2) }.uniq.filter_map do |(username, domain)|
        domain = if TagManager.instance.local_domain?(domain)
                   nil
                 else
                   TagManager.instance.normalize_domain(domain)
                 end
        EntityCache.instance.mention(username, domain)
      end
    end

    def following_map(target_account_ids, account_id)
      Follow.where(target_account_id: target_account_ids, account_id: account_id).to_h do |follow|
        [follow.target_account_id, { reblogs: follow.show_reblogs?, notify: follow.notify?, languages: follow.languages }]
      end
    end

    def followed_by_map(target_account_ids, account_id)
      Follow.where(account_id: target_account_ids, target_account_id: account_id).pluck(:account_id).index_with(true)
    end

    def blocking_map(target_account_ids, account_id)
      Block.where(target_account_id: target_account_ids, account_id: account_id).pluck(:target_account_id).index_with(true)
    end

    def blocked_by_map(target_account_ids, account_id)
      Block.where(account_id: target_account_ids, target_account_id: account_id).pluck(:account_id).index_with(true)
    end

    def muting_map(target_account_ids, account_id)
      NativeMute.muting_map(account_id, target_account_ids)
    end

    def requested_map(target_account_ids, account_id)
      FollowRequests.outgoing(account_id, target_account_ids).to_h do |fr|
        [fr.target_account_id, { reblogs: fr.show_reblogs, notify: fr.notify, languages: fr.languages }]
      end
    end

    def requested_by_map(target_account_ids, account_id)
      FollowRequests.incoming(account_id, account_ids: target_account_ids).map(&:account_id).index_with(true)
    end

    def endorsed_map(target_account_ids, account_id)
      AccountPin.where(account_id: account_id, target_account_id: target_account_ids).pluck(:target_account_id).index_with(true)
    end

    def account_note_map(target_account_ids, account_id)
      ids = Array(target_account_ids).map(&:to_i)
      return {} if ids.empty?

      AccountNote.where(account_id: account_id).to_a.filter_map do |note|
        [note.target_account_id, { comment: note.comment }] if ids.include?(note.target_account_id)
      end.to_h
    end

    def domain_blocking_map_by_domain(target_domains, account_id)
      AccountDomainBlock.where(account_id: account_id, domain: target_domains).pluck(:domain).index_with(true)
    end

    def domain_char_length
      Arel.sql('CHAR_LENGTH(domain)')
    end

    def domain_variants(domain)
      segments = domain.to_s.split('.')
      Array.new(segments.size) { |i| segments[i..].join('.') }
    end

    def by_domain_length
      where
    end

    def reviewed
      where_not_null(:reviewed_at)
    end

    def unreviewed
      where_null(:reviewed_at)
    end

    def where_null(column)
      raise NotImplementedError unless %w(reviewed_at requested_review_at).include?(column.to_s)

      Collection.new(parts: [:"#{column}_null"], binds: {})
    end

    def where_not_null(column)
      raise NotImplementedError unless %w(reviewed_at requested_review_at).include?(column.to_s)

      Collection.new(parts: [:"#{column}_not_null"], binds: {})
    end

    def read_ranked_accounts(query, **binds)
      rows = read { |db| query.call(db, **binds) }
      accounts = rows.map { |row| instantiate(row.account_attributes).tap { |account| account.rank = row.rank } }
      Collection.new(kind: :static).load_rows(accounts)
    end
    private :read_ranked_accounts

    def read(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def translate_errors
      yield
    rescue PG::Error => e
      target = PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
      raise unless target

      raise target, "#{e.class}: #{e.message}"
    end

    def transaction(**options, &block)
      Qsql.source.transaction(connection_owner: ApplicationRecord, **options, &block)
    end

    def count
      read { |db| AccountQueries::Count.call(db) }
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

    private

    def find_one(id)
      cast_id = cast_id(id)
      row = if cast_id
              read { |db| AccountQueries::Find.call(db, id: cast_id) }
            end
      return instantiate(row.account_attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{id.inspect}"
    end

    def find_by_id(id)
      find_one(id)
    rescue Mastodon::Persistence::RecordNotFound
      nil
    end

    def find_some(ids)
      cast_ids = ids.filter_map { |id| cast_id(id) }
      rows = cast_ids.empty? ? [] : read { |db| AccountQueries::FindMany.call(db, ids: cast_ids) }
      return rows.map { |row| instantiate(row.account_attributes) } if rows.size == ids.size

      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find all #{name.pluralize} with 'id': (#{ids.map(&:inspect).join(', ')}) (found #{rows.size} results, but was looking for #{ids.size})."
    end
  end

  # ---------------------------------------------------------------------------
  # Construction / persistence / dirty tracking
  # ---------------------------------------------------------------------------

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @preloaded = {}
    @avatar_attachment = @header_attachment = nil
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    @preloaded = {}
    attributes.each do |key, value|
      next unless COLUMN_NAMES.include?(key)

      self[key] = value
    end
    @original_attributes = current_attributes
    @saved_changes = {}
    self
  end
  private :init_from_row

  def initialize_copy(other)
    super
    @preloaded = other.instance_variable_get(:@preloaded).dup
    @avatar_attachment = @header_attachment = nil
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end

  def has_attribute?(name)
    COLUMN_NAMES.include?(name.to_s)
  end

  def attributes
    COLUMN_NAMES.index_with { |name| raw_attribute(name) }
  end

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def protocol
    PROTOCOLS.key(raw_attribute('protocol')) || raw_attribute('protocol')
  end

  def protocol=(value)
    mapped = value.is_a?(String) || value.is_a?(Symbol) ? PROTOCOLS[value.to_s] : value
    self[:protocol] = mapped.nil? ? value : mapped
  end

  def protocols
    PROTOCOLS
  end

  def ostatus? = raw_attribute('protocol') == 0
  def activitypub? = raw_attribute('protocol') == 1

  def suspension_origin
    SUSPENSION_ORIGINS.key(raw_attribute('suspension_origin')) || raw_attribute('suspension_origin')
  end

  def suspension_origin=(value)
    mapped = value.is_a?(String) || value.is_a?(Symbol) ? SUSPENSION_ORIGINS[value.to_s] : value
    self[:suspension_origin] = mapped.nil? ? value : mapped
  end

  def suspension_origin_local? = raw_attribute('suspension_origin') == 0
  def suspension_origin_remote? = raw_attribute('suspension_origin') == 1

  def id_scheme
    ID_SCHEMES.key(raw_attribute('id_scheme')) || raw_attribute('id_scheme')
  end

  def id_scheme=(value)
    mapped = value.is_a?(String) || value.is_a?(Symbol) ? ID_SCHEMES[value.to_s] : value
    self[:id_scheme] = mapped.nil? ? value : mapped
  end

  def username_ap_id? = raw_attribute('id_scheme') == 0
  def numeric_ap_id? = raw_attribute('id_scheme') == 1

  def username=(value)
    self[:username] = self.class.normalize_value_for(:username, value)
  end

  def also_known_as
    self[:also_known_as] || []
  end

  def attribution_domains=(value)
    self[:attribution_domains] = self.class.normalize_value_for(:attribution_domains, value)
  end

  def raw_attribute(name)
    self[name]
  end
  private :raw_attribute

  def attributes_for_database
    attrs = {}
    COLUMN_NAMES.each do |column|
      value = raw_attribute(column)
      value = JSON.generate(value) if column == 'fields'
      attrs[column.to_sym] = value
    end
    attrs
  end

  def current_attributes
    COLUMN_NAMES.index_with do |name|
      value = raw_attribute(name)
      name == 'fields' ? value.deep_dup : value
    end
  end

  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) do |(name, value), out|
      next if baseline[name] == value

      out[name] = [baseline[name], value]
    end
  end

  def changed?
    changes.any?
  end
  alias has_changes_to_save? changed?
  alias dirty? changed?

  def changed_attribute_names_to_save
    changes.keys.map(&:to_sym)
  end

  def changes_applied
    diff = changes
    @original_attributes = current_attributes
    @saved_changes = diff
  end

  def saved_changes
    @saved_changes || {}
  end

  def previous_changes
    saved_changes
  end

  def saved_change_to_attribute?(name)
    saved_changes.key?(name.to_s)
  end

  def saved_change_to_attribute(name)
    saved_changes[name.to_s]
  end

  def attribute_before_last_save(name)
    saved_changes.dig(name.to_s, 0)
  end

  def clear_changes_information
    @original_attributes = current_attributes
    @saved_changes = {}
  end

  def restore_attributes
    (@original_attributes || {}).each do |name, value|
      next if raw_attribute(name) == value

      self[name] = value
    end
  end

  COLUMN_NAMES.each do |column|
    next if method_defined?(:"#{column}?")

    define_method(:"#{column}?") do
      value = raw_attribute(column)
      value.respond_to?(:zero?) ? !value.zero? : value.present?
    end
  end

  COLUMN_NAMES.each do |column|
    define_method(:"will_save_change_to_#{column}?") do
      changes.key?(column)
    end
    define_method(:"saved_change_to_#{column}?") do
      saved_changes.key?(column)
    end
    define_method(:"#{column}_before_last_save") do
      saved_changes.dig(column, 0)
    end
    define_method(:"#{column}_was") do
      (@original_attributes || {})[column]
    end
  end

  def new_record? = @new_record
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false
  def association_cached?(name) = @preloaded[name.to_sym]&.loaded? || false

  def persisted_new_record?
    @previously_new_record || false
  end
  alias previously_new_record? persisted_new_record?

  def association(name)
    @preloaded[name.to_sym] ||= PreloadedAssociation.new(name)
  end

  def preload_association(name, target)
    association(name).target = target
  end

  def preload_user(value)
    association(:user).target = value
  end

  def preload_account_stat(value)
    association(:account_stat).target = value
  end

  def preload_deletion_request(value)
    association(:deletion_request).target = value
  end

  def preload_moved_to_account(value)
    association(:moved_to_account).target = value
  end

  def preload_reach_filter(value)
    association(:reach_filter).target = value
  end

  def preload_notification_policy(value)
    association(:notification_policy).target = value
  end

  def preload_statuses_cleanup_policy(value)
    association(:statuses_cleanup_policy).target = value
  end

  def preload_follow_recommendation_suppression(value)
    association(:follow_recommendation_suppression).target = value
  end

  def read_attribute(name)
    self[name.to_s]
  end

  def write_attribute(name, value)
    self[name.to_s] = value
  end

  def reload
    row = self.class.read { |db| AccountQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{self.class.name} with 'id'=#{id.inspect}" unless row

    init_from_row(row.account_attributes.to_h.transform_keys(&:to_s))
    errors.clear
    self
  end

  def save(**options)
    return false unless options[:validate] == false || valid_for_save?

    @new_record ? insert_record : update_record
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def save_with_optional_media!
    save!
  rescue Mastodon::Persistence::RecordInvalid => e
    e.record.errors.each do |err|
      if %i(avatar avatar_content_type avatar_file_size).include?(err.attribute)
        self.avatar = nil
      elsif %i(header header_content_type header_file_size).include?(err.attribute)
        self.header = nil
      end
    end
    save!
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
    raise ArgumentError, 'unsupported account column' unless (columns - (COLUMN_NAMES - %w(id created_at))).empty?
    return true if columns.empty?

    attributes.each { |key, value| self[key] = value }
    row = write_changed_columns(columns)
    return false unless row

    self.updated_at = row.updated_at if columns.include?('updated_at')
    @saved_changes = changes.slice(*columns)
    @original_attributes.merge!(current_attributes.slice(*columns))
    true
  end

  def touch(*names, time: Time.current)
    stamp = time.floor(6)
    update_columns(names.index_with(stamp).merge(updated_at: stamp))
  end

  def delete
    self.class.write { |db| AccountQueries::Delete.call(db, id: id) } if persisted?
    @destroyed = true
    @new_record = false
    self
  end

  def destroy
    return false unless run_before_destroy
    return true if @destroyed

    delete
    run_after_destroy_commit
    self
  end

  def destroy!
    destroy
  end

  def increment!(name, by = 1)
    update!(name => (public_send(name).to_i + by))
  end

  def decrement!(name, by = 1)
    update!(name => (public_send(name).to_i - by))
  end

  def valid?(context = nil)
    normalize_before_validation unless @normalizing_for_validation
    super
  end

  def valid_for_save?
    normalize_before_validation
    run_before_validation
    valid?(new_record? ? :create : :update)
  end

  def transaction(...)
    self.class.transaction(...)
  end

  # ---------------------------------------------------------------------------
  # Validations (preserved from the ActiveRecord model)
  # ---------------------------------------------------------------------------

  validates :username, presence: true
  validate :validate_unique_username, if: :will_save_change_to_username?
  validates :username, format: { with: USERNAME_ONLY_RE }, length: { maximum: USERNAME_LENGTH_HARD_LIMIT }, if: -> { (remote? || actor_type_application?) && will_save_change_to_username? }
  validates :username, format: { with: /\A[a-z0-9_]+\z/i }, length: { maximum: USERNAME_LENGTH_LIMIT }, if: -> { local? && will_save_change_to_username? && !actor_type_application? }
  validate :validate_unreserved_username, if: -> { local? && will_save_change_to_username? && !actor_type_application? && !user&.bypass_registration_checks }
  validates :display_name, length: { maximum: DISPLAY_NAME_LENGTH_LIMIT }, if: -> { local? && will_save_change_to_display_name? }
  validates :note, note_length: { maximum: NOTE_LENGTH_LIMIT }, if: -> { local? && will_save_change_to_note? }
  validate :validate_fields_length, if: -> { local? && will_save_change_to_fields? }
  validate :validate_empty_profile_field_names, if: -> { local? && will_save_change_to_fields? }
  validate :validate_local_create_absence, on: :create, if: :local?
  validate :validate_remote_uri, unless: :local?, on: :create
  validate :validate_remote_inbox_url, if: -> { !local? && (new_record? || will_save_change_to_inbox_url?) }
  validates :domain, exclusion: { in: [''] }
  validate :validate_attribution_domains, if: -> { local? && will_save_change_to_attribution_domains? }
  validate :validate_domain_format
  define_paperclip_callbacks :post_process, :avatar_post_process, :header_post_process, :avatar_validate, :header_validate
  prepare_attachment_before_validation :avatar
  prepare_attachment_before_validation :header
  validates_attachment_content_type :avatar, content_type: Avatar::AVATAR_IMAGE_MIME_TYPES
  validates_attachment_content_type :header, content_type: Header::HEADER_IMAGE_MIME_TYPES
  validates_attachment_size :avatar, less_than: Avatar::AVATAR_LIMIT
  validates_attachment_size :header, less_than: Header::HEADER_LIMIT
  validates_media_type_spoof_detection :avatar, if: -> { @avatar_attachment&.dirty? }
  validates_media_type_spoof_detection :header, if: -> { @header_attachment&.dirty? }
  validate :validate_attachment_limits

  def validate_unique_username
    return if username.blank?

    query = domain.nil? ? AccountQueries::ExistsByUsernameAndDomain.variant(:local) : AccountQueries::ExistsByUsernameAndDomain.variant(:remote)
    binds = { username: username }
    binds[:domain] = domain unless domain.nil?
    if persisted?
      query = AccountQueries::ExistsByUsernameAndDomain.variant(*(domain.nil? ? %i(local except_id) : %i(remote except_id)))
      binds[:id] = id
    end
    exists = self.class.read { |db| query.call(db, **binds) }
    errors.add(:username, :taken) if exists
  end

  def validate_unreserved_username
    @unreserved_username = username
    return if username.blank?

    reserved = false
    if Devise.pam_authentication && Devise.pam_controlled_service
      reserved ||= Rpam2.account(Devise.pam_controlled_service, username)
    end
    reserved ||= UsernameBlock.matches?(username, allow_with_approval: false)
    errors.add(:username, :reserved) if reserved
  end

  def validate_fields_length
    return unless fields.is_a?(Array)

    errors.add(:fields, :too_long, count: DEFAULT_FIELDS_SIZE) if fields.size > DEFAULT_FIELDS_SIZE
  end

  def validate_empty_profile_field_names
    if fields.any? { |field| field.name.blank? && field.value.present? }
      errors.add(:fields, :fields_with_values_missing_labels)
    end
  end

  def validate_local_create_absence
    %w(followers_url following_url inbox_url shared_inbox_url).each do |attr|
      errors.add(attr.to_sym, :present) if raw_attribute(attr).present?
    end
    errors.add(:uri, :present) if raw_attribute('uri').present?
  end

  def validate_remote_uri
    if uri.blank?
      errors.add(:uri, :blank)
      return
    end

    errors.add(:uri, :taken) if self.class.read { |db| AccountQueries::ExistsByUriExcept.call(db, uri: uri, id: id || 0) }
  end

  def validate_remote_inbox_url
    errors.add(:inbox_url, :blank) if inbox_url.blank?
  end

  def validate_attribution_domains
    DomainValidator.new(attributes: [:attribution_domains]).validate_each(self, :attribution_domains, attribution_domains)
    errors.add(:attribution_domains, :too_long, count: ATTRIBUTION_DOMAINS_LIMIT) if attribution_domains.size > ATTRIBUTION_DOMAINS_LIMIT
  end

  def validate_attachment_limits
    @avatar_attachment&.send(:flush_errors)
    @header_attachment&.send(:flush_errors)
    if local? && will_save_change_to_avatar_description?
      errors.add(:avatar_description, :too_long, count: Avatar::MAX_DESCRIPTION_LENGTH) if avatar_description.to_s.size > Avatar::MAX_DESCRIPTION_LENGTH
    end
    if local? && will_save_change_to_header_description?
      errors.add(:header_description, :too_long, count: Header::MAX_DESCRIPTION_LENGTH) if header_description.to_s.size > Header::MAX_DESCRIPTION_LENGTH
    end
  end

  # ---------------------------------------------------------------------------
  # Callback-equivalent lifecycle
  # ---------------------------------------------------------------------------

  def normalize_before_validation
    @domain_invalid = false
    if !local? && domain.present?
      begin
        self.domain = TagManager.instance.normalize_domain(domain)
      rescue Addressable::URI::InvalidURIError
        @domain_invalid = true
      end
    end
    return unless local?

    self.display_name = display_name&.strip
    self.note = note&.strip
  end

  def validate_domain_format
    if @domain_invalid
      errors.add(:domain, :invalid)
      return
    end
    return if domain.blank?

    validator = DomainValidator.new(attributes: [:domain])
    validator.validate_each(self, :domain, domain)
  end

  def run_before_validation; end

  def insert_record
    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= Time.current.floor(6)
    binds = attributes_for_database
    row = self.class.write do |db|
      if id.present?
        AccountQueries::InsertWithId.call(db, **binds)
      else
        AccountQueries::Insert.call(db, **binds.except(:id))
      end
    end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @new_record = false
    @destroyed = false
    @previously_new_record = true
    persist_assigned_keypairs
    persist_assigned_user
    create_dependent_after_insert
    changes_applied
    run_after_save
    run_after_commit(:create)
    true
  end

  def persist_assigned_user
    loaded, user = preloaded_value(:user)
    return unless loaded && user
    return if user.respond_to?(:saving_record?) && user.saving_record?

    user.association(:account).target = self if user.respond_to?(:association)
    unless user.persisted?
      user.account_id = id if user.respond_to?(:account_id=)
      user.save
    end
  end

  def persist_assigned_keypairs
    loaded, list = preloaded_value(:keypairs)
    return unless loaded

    @preloaded.delete(:keypairs)
    Array(list).each do |keypair|
      next if keypair.persisted?

      keypair.account_id = id
      keypair.save!
    end
  end

  def create_dependent_after_insert
    generate_keys
    if local? && respond_to?(:actors_require_signature?) && actors_require_signature? && !instance_actor? && !association_cached?(:reach_filter)
      begin
        AccountReachFilter.create!(account_id: id)
      rescue Mastodon::Persistence::RecordNotUnique, Mastodon::Persistence::RecordInvalid
        nil
      end
    end
  rescue StandardError => e
    Rails.logger.warn("account create dependencies failed: #{e.class}: #{e.message}")
  end

  def update_record
    if !changed?
      run_after_save
      return true
    end

    self.updated_at = Time.current.floor(6) unless will_save_change_to_updated_at?
    row = write_changed_columns(changes.keys - %w(id created_at))
    return false unless row

    self.updated_at = row.updated_at
    @previously_new_record = false
    changes_applied
    run_after_save
    run_after_update
    run_after_commit(:update)
    true
  end

  def write_changed_columns(columns)
    raise ArgumentError, 'cannot change the ID of a persisted account' if will_save_change_to_id?

    binds = attributes_for_database.except(:created_at)
    binds[:updated_at] = updated_at&.floor(6)
    self.class.write { |db| AccountQueries::UpdateAll.call(db, **binds, changed: columns) }
  end

  def generate_keys
    return unless local? && public_key.blank? && keypairs.empty?

    keypair = OpenSSL::PKey::RSA.new(2048)
    Keypair.create!(
      account_id: id,
      local_fragment: "#rsa-#{SecureRandom.hex(8)}",
      type: :rsa,
      public_key: keypair.public_key.to_pem,
      private_key: keypair.to_pem
    )
  end

  def run_after_save
    @avatar_attachment.save if @avatar_attachment&.dirty?
    @header_attachment.save if @header_attachment&.dirty?
    if association(:account_stat).loaded? && account_stat&.changed?
      account_stat.save
    end

    loaded, filter = preloaded_value(:reach_filter)
    if loaded && filter&.new_record?
      filter.account_id = id
      filter.save!
    end
  end

  def run_after_update
    trigger_update_webhooks if local?
    enqueue_update_public_statuses_index if saved_change_to_indexable?
  end

  def run_after_commit(action)
    announce_fasp(action)
    if action == :create
      refresh_instances_view
    end
  end

  def run_before_destroy
    return false if @destroyed

    clean_feed_manager
    clean_owned_list_feeds
    FollowRequests.destroy_outgoing!(id)
    TagFollows.destroy_dependents(account_id: id)
    NativeMute.destroy_for_account(self)
    AnnouncementMutes.delete_for_account(id)
    AccountAliases.destroy_for_account(self)
    BookmarkRepository.destroy_for_account(self)
    FavouriteRepository.destroy_for_account(self)
    InstanceModerationNote.delete_for_account(id)
    collections.find_each(&:destroy!)
    collection_items.find_each(&:destroy!)
    destroy_dependent_rows
    true
  end

  def destroy_dependent_rows
    [
      [AccountModerationNote, :account_id], [AccountModerationNote, :target_account_id],
      [AccountNote, :account_id], [AccountNote, :target_account_id],
      [AccountPin, :account_id], [AccountPin, :target_account_id],
      [AccountWarning, :account_id], [AccountWarning, :target_account_id],
      [Admin::ActionLog, :account_id], [AccountConversation, :account_id],
      [MediaAttachment, :account_id], [Mention, :account_id],
      [AccountMigration, :account_id], [NotificationPermission, :account_id],
      [NotificationRequest, :account_id], [Notification, :account_id],
      [Notification, :from_account_id], [Poll, :account_id],
      [ReportNote, :account_id], [Report, :account_id], [Report, :target_account_id],
      [StatusPin, :account_id], [Status, :account_id], [Keypair, :account_id],
      [EmailSubscription, :account_id], [GeneratedAnnualReport, :account_id],
      [AccountDeletionRequest, :account_id], [FollowRecommendationSuppression, :account_id],
      [NotificationPolicy, :account_id], [AccountStatusesCleanupPolicy, :account_id],
      [User, :account_id], [Follow, :account_id], [Follow, :target_account_id],
      [Block, :account_id], [Block, :target_account_id],
      [SeveredRelationship, :local_account_id], [SeveredRelationship, :remote_account_id],
      [AccountDomainBlock, :account_id], [AccountReachFilter, :account_id],
      [BulkImport, :account_id], [AccountReachFilter, :account_id],
    ].each do |klass, column|
      klass.where(column => id).destroy_all if klass.respond_to?(:where)
    rescue StandardError => e
      Rails.logger.warn("account dependent cleanup #{klass} failed: #{e.class}: #{e.message}")
    end
  end

  def run_after_destroy_commit
    enqueue_remove_from_public_statuses_index if indexable?
    announce_fasp(:destroy)
  end

  # ---------------------------------------------------------------------------
  # Associations (explicit qsql / named readers; preloaded slots honoured)
  # ---------------------------------------------------------------------------

  def preloaded_value(name)
    assoc = @preloaded[name.to_sym]
    return [true, assoc.target] if assoc&.loaded?

    [false, nil]
  end

  def user
    loaded, value = preloaded_value(:user)
    return value if loaded

    live = User.find_by(account_id: id) if id
    association(:user).target = live if id
    live
  end

  def build_user(attributes = {})
    user = User.new(attributes.merge(account_id: id))
    user.association(:account).target = self if user.respond_to?(:association)
    association(:user).target = user
    user
  end

  def create_user(attributes = {})
    user = build_user(attributes)
    user.save!
    user
  end

  def user=(value)
    association(:user).target = value
    value.association(:account).target = self if value.respond_to?(:association)
    self.user_id = value&.id if respond_to?(:user_id=)
  end

  def account_stat
    if @account_stat_reader
      return @account_stat_reader.call(self)
    end

    loaded, value = preloaded_value(:account_stat)
    return value if loaded && !value.nil?
    return build_account_stat if loaded && value.nil?

    live = id ? AccountStat.find_by(account_id: id) : nil
    if live
      association(:account_stat).target = live
      live
    else
      build_account_stat
    end
  end

  def build_account_stat(attributes = {})
    stat = AccountStat.new({ account_id: id }.merge(attributes))
    association(:account_stat).target = stat
    stat
  end

  def create_account_stat!(attributes = {})
    build_account_stat(attributes).tap(&:save!)
  end

  def with_account_stat_reader(reader)
    previous = @account_stat_reader
    @account_stat_reader = reader
    yield
  ensure
    @account_stat_reader = previous
  end

  def statuses_count = account_stat&.statuses_count
  def statuses_count=(value)
    account_stat.statuses_count = value
  end

  def following_count = account_stat&.following_count
  def following_count=(value)
    account_stat.following_count = value
  end

  def followers_count = account_stat&.followers_count
  def followers_count=(value)
    account_stat.followers_count = value
  end

  def last_status_at = account_stat&.last_status_at

  def increment_count!(key, status_created_at: nil)
    update_count!(key, 1, status_created_at:)
  end

  def increment_status_count_with_qsql!(status_created_at:)
    return increment_count!(:statuses_count, status_created_at:) if association(:account_stat).loaded? || AccountStat.current_scope

    status_created_at = normalized_status_created_at(status_created_at).getutc.floor(6)
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NativeStatusCreationQueries::IncrementAccountStatusCount.call(db, account_id: id, status_created_at:)
    end
    nil
  end

  def decrement_count!(key)
    update_count!(key, -1)
  end

  def update_count!(key, value, status_created_at: nil)
    raise ArgumentError, "Invalid key #{key}" unless ALLOWED_COUNTER_KEYS.include?(key)
    raise ArgumentError, 'Do not call update_count! on dirty objects' if association(:account_stat).loaded? && account_stat&.changed? && account_stat.changed_attribute_names_to_save == %w(id)

    stat = updated_account_stat(key, value.to_i, status_created_at:)
    if association(:account_stat).loaded?
      account_stat.id = stat.id if account_stat.new_record?
      account_stat.reload
    end
    stat
  end

  ALLOWED_COUNTER_KEYS = %i(statuses_count following_count followers_count).freeze

  def normalized_status_created_at(status_created_at)
    return Time.now.utc if status_created_at.nil? || status_created_at > Time.now.utc

    status_created_at
  end

  def updated_account_stat(key, value, status_created_at: nil)
    status_created_at = normalized_status_created_at(status_created_at)
    AccountStat.apply_delta(account_id: id, key: key, delta: value, status_created_at: status_created_at)
  end

  def deletion_request
    loaded, value = preloaded_value(:deletion_request)
    return value if loaded && !value&.destroyed?

    live = id ? AccountDeletionRequest.find_by(account_id: id) : nil
    association(:deletion_request).target = live
    live
  end

  def create_deletion_request!
    deletion_request || AccountDeletionRequest.create!(account: self).tap do
      # Creating the request invalidates the cached miss. Read it through qsql
      # on the next access rather than retaining a row that could roll back.
      @preloaded.delete(:deletion_request)
    end
  end

  def statuses_cleanup_policy
    loaded, value = preloaded_value(:statuses_cleanup_policy)
    return value if loaded

    AccountStatusesCleanupPolicy.find_by(account_id: id)
  end

  def build_statuses_cleanup_policy(attributes = {})
    policy = AccountStatusesCleanupPolicy.new({ account_id: id }.merge(attributes))
    association(:statuses_cleanup_policy).target = policy
    policy
  end

  def create_statuses_cleanup_policy(attributes = {})
    policy = build_statuses_cleanup_policy(attributes)
    policy.save!
    policy
  end

  def notification_policy
    loaded, value = preloaded_value(:notification_policy)
    return value if loaded

    NotificationPolicy.find_by(account_id: id) || NotificationPolicy.new(account_id: id)
  end

  def create_notification_policy!(attributes = {})
    policy = NotificationPolicy.new(attributes)
    policy.account = self
    policy.save!
    association(:notification_policy).target = policy
  end

  def follow_recommendation_suppression
    FollowRecommendationSuppression.find_by(account_id: id)
  end

  def follow_recommendation
    FollowRecommendation.find_by(account_id: id)
  end

  def reach_filter
    loaded, value = preloaded_value(:reach_filter)
    return value if loaded

    AccountReachFilter.find_by(account_id: id)
  end

  def build_reach_filter(attributes = {})
    filter = AccountReachFilter.new(attributes)
    filter.account = self
    association(:reach_filter).target = filter
  end

  def moved_to_account
    loaded, value = preloaded_value(:moved_to_account)
    return value if loaded && value&.id == moved_to_account_id

    live = moved_to_account_id ? Account.find_by(id: moved_to_account_id) : nil
    association(:moved_to_account).target = live
    live
  end

  def moved_to_account=(value)
    self.moved_to_account_id = value&.id
    association(:moved_to_account).target = value
  end

  def statuses = Status.where(account_id: id)
  def media_attachments = MediaAttachment.where(account_id: id)
  def mentions = Mention.where(account_id: id)
  def notifications = Notification.where(account_id: id)
  def reports = Report.where(account_id: id)
  def targeted_reports = Report.where(target_account_id: id)
  def polls = Poll.where(account_id: id)
  def status_pins = StatusPin.where(account_id: id)
  def account_warnings = AccountWarning.where(account_id: id)
  def strikes = AccountWarning.where(target_account_id: id)
  def account_moderation_notes = AccountModerationNote.where(account_id: id)
  def targeted_moderation_notes = AccountModerationNote.where(target_account_id: id)
  def account_notes = AccountNote.where(account_id: id)
  def targeted_account_notes = AccountNote.where(target_account_id: id)
  def account_pins = AccountPin.where(account_id: id)
  def endorsed_accounts
    Collection.new(kind: :endorsed, binds: { account_id: id })
  end
  def collections = ::Collection.where(account_id: id)

  def collection_items
    CollectionItem::Relation.new(loader: lambda do
      rows = self.class.read { |db| AccountQueries::CollectionItemsFeaturingAccount.call(db, account_id: id) }
      rows.map { |row| CollectionItem.instantiate(row.to_h.stringify_keys).preload_account(self) }
    end)
  end

  def curated_collection_items(featured_account: nil)
    CollectionItem::Relation.new(loader: lambda do
      rows = self.class.read do |db|
        if featured_account
          AccountQueries::CuratedCollectionItems.variant(:featured_account).call(db, account_id: id, featured_account_id: featured_account.id)
        else
          AccountQueries::CuratedCollectionItems.call(db, account_id: id)
        end
      end
      rows.map { |row| CollectionItem.instantiate(row.to_h.stringify_keys) }
    end)
  end

  def featured_in_collections
    ::Collection::Relation.new(loader: lambda do
      rows = self.class.read { |db| AccountQueries::FeaturingCollections.call(db, account_id: id) }
      rows.map { |row| ::Collection.instantiate(row.to_h.stringify_keys) }
    end)
  end
  def conversations = AccountConversation.where(account_id: id)
  def keypairs
    loaded, value = preloaded_value(:keypairs)
    return value if loaded

    Keypair.where(account_id: id)
  end

  def keypairs=(records)
    list = Array(records).map { |record| record.is_a?(Keypair) ? record : Keypair.new(record) }

    if persisted?
      existing = Keypair.where(account_id: id).to_a
      keep_ids = list.filter_map(&:id)
      existing.each { |keypair| keypair.destroy unless keep_ids.include?(keypair.id) }
      list.each do |keypair|
        keypair.account_id = id
        keypair.save! unless keypair.persisted? && !keypair.changed?
      end
      @preloaded.delete(:keypairs)
    else
      association(:keypairs).target = list
    end
  end
  def migration = AccountMigration.find_by(account_id: id)
  def migrations = AccountMigration.where(account_id: id)
  def notification_permissions = NotificationPermission.where(account_id: id)
  def notification_requests = NotificationRequest.where(account_id: id)
  def report_notes = ReportNote.where(account_id: id)
  def email_subscriptions = EmailSubscription.where(account_id: id)
  def generated_annual_reports = GeneratedAnnualReport.where(account_id: id)
  def bulk_imports = BulkImport.where(account_id: id)
  def statuses_cleanup_policy_rows = AccountStatusesCleanupPolicy.where(account_id: id)
  def domain_blocks = AccountDomainBlock.where(account_id: id)
  def active_relationships = Follow.where(account_id: id)
  def passive_relationships = Follow.where(target_account_id: id)
  def block_relationships = Block.where(account_id: id)
  def blocked_by_relationships = Block.where(target_account_id: id)
  def severed_relationships = SeveredRelationship.where(local_account_id: id)
  def remote_severed_relationships = SeveredRelationship.where(remote_account_id: id)
  def account_aliases = AccountAlias.where(account_id: id) rescue []

  def tags
    ids = self.class.read { |db| AccountQueries::Tags.call(db, account_id: id) }.map(&:id)
    Tag.where(id: ids)
  end

  def followers
    Collection.new(kind: :followers, binds: { account_id: id }).without_requested_deletion
  end

  def following
    Collection.new(kind: :following, binds: { account_id: id }).without_requested_deletion
  end

  def mutual_followers
    Collection.new(kind: :followers, parts: [:following_of], binds: { account_id: id }).without_requested_deletion
  end

  def blocking
    Collection.new(kind: :blocking, binds: { account_id: id })
  end

  def blocked_by
    Collection.new(kind: :blocked_by, binds: { account_id: id })
  end

  def muting
    Collection.new(kind: :muting, binds: { account_id: id })
  end

  def pinned_statuses
    Status.where(id: StatusPin.where(account_id: id).select(:status_id))
  end

  def featured_tags
    FeaturedTags.for_account(self)
  end

  def association_target_preloaded(name)
    @preloaded[name.to_sym]&.target
  end

  # ---------------------------------------------------------------------------
  # User delegation
  # ---------------------------------------------------------------------------

  DELEGATED_USER_METHODS = %i(
    email email_domain unconfirmed_email current_sign_in_at sign_up_ip
    confirmed? approved? pending? disabled? unconfirmed? unconfirmed_or_pending?
    role locale shows_application? email_subscriptions_enabled? prefers_noindex?
    time_zone can? chosen_languages settings created_at confirmed_at
  ).freeze

  DELEGATED_USER_METHODS.each do |method_name|
    define_method(:"user_#{method_name}") do |*args, **kwargs, &block|
      user&.public_send(method_name, *args, **kwargs, &block)
    end
  end

  def chosen_languages
    user&.chosen_languages
  end

  # ---------------------------------------------------------------------------
  # Domain / identity / counters / policies
  # ---------------------------------------------------------------------------

  def local? = domain.nil?
  def remote? = !domain.nil?
  def moved? = moved_to_account_id.present?
  def bot? = AUTOMATED_ACTOR_TYPES.include?(actor_type)
  alias bot bot?
  def locked? = !!self[:locked]
  def discoverable? = !!self[:discoverable]
  def indexable? = !!self[:indexable]
  def memorial? = !!self[:memorial]
  def hide_collections? = !!self[:hide_collections]
  def show_media? = !!self[:show_media]
  def show_media_replies? = !!self[:show_media_replies]
  def show_featured? = !!self[:show_featured]
  def bot=(val)
    self.actor_type = ActiveModel::Type::Boolean.new.cast(val) ? 'Service' : 'Person'
  end
  def instance_actor? = id == INSTANCE_ACTOR_ID
  def actor_type_application? = actor_type == 'Application'
  def group? = actor_type == 'Group'
  alias group group?

  def acct
    local? ? username : "#{username}@#{domain}"
  end

  def pretty_username
    return id.to_s if invalidated_username?

    username
  end

  def pretty_acct
    return "#{id}@handle.invalid" if invalidated_username?

    local? ? username : "#{username}@#{Addressable::IDNA.to_unicode(domain)}"
  end

  def local_username_and_domain
    "#{username}@#{Rails.configuration.x.local_domain}"
  end

  def local_followers_count
    Follow.where(target_account_id: id).count
  end

  def to_webfinger_s
    "acct:#{local_username_and_domain}"
  end

  def invalidate_username!
    raise ArgumentError if local?
    return if invalidated_username?

    update_attribute(:username, "! #{id}")
  end

  def invalidated_username?
    username.start_with?('! ')
  end

  def possibly_stale?
    last_webfingered_at.nil? || last_webfingered_at <= STALE_THRESHOLD.ago || invalidated_username?
  end

  def needs_background_refresh?
    return false if local?
    return true if last_webfingered_at.blank? || last_webfingered_at <= BACKGROUND_REFRESH_INTERVAL.ago || invalidated_username?
    return false unless feature_approval_policy.zero?

    Rails.cache.fetch("feature_approval_policy_availability:#{domain}", expires_in: 30.minutes) do
      self.class.where(domain: domain).not(id: id).feature_policy_nonzero.exists?
    end
  end

  def schedule_refresh_if_stale!
    return unless needs_background_refresh?

    AccountRefreshWorker.perform_in(rand(REFRESH_DEADLINE), id)
  end

  def refresh!
    ResolveAccountService.new.call(acct) unless local?
  end

  def deleted?
    requested_deletion_at.present? && !instance_actor?
  end

  def permanently_deleted?
    deleted? && deletion_request.nil?
  end

  def mark_deleted!(date: Time.now.utc)
    transaction do
      create_deletion_request!
      update!(requested_deletion_at: date)
    end
    redis.publish("timeline:system:#{id}", { event: :kill }.to_json) if local?
  end

  def memorialize!
    update!(memorial: true)
  end

  def trendable?
    boolean_with_default('trendable', Setting.trendable_by_default)
  end

  def boolean_with_default(key, default_value)
    value = raw_attribute(key)
    value.nil? ? default_value : value
  end

  def sign? = true

  def previous_strikes_count
    strikes.where(overruled_at: nil).count
  end

  def keypair(type: nil)
    scope = keypairs.usable.order(id: :asc)
    scope = scope.where(type: type) if type.present?
    case type
    when :rsa, nil
      scope.first || Keypair.from_legacy_account(self)
    else
      scope.first
    end
  end

  def tags_as_strings=(tag_names)
    hashtags_map = Tag.find_or_create_by_names(tag_names).index_by(&:name)
    tags.each do |tag|
      if hashtags_map.key?(tag.name)
        hashtags_map.delete(tag.name)
      else
        tags.delete(tag)
      end
    end
    hashtags_map.each_value { |tag| tags << tag }
  end

  def fields
    raw_profile_fields.filter_map do |field|
      next unless field.is_a?(Hash) && field['name'].is_a?(String) && field['value'].is_a?(String)

      Account::Field.new(self, field)
    rescue ArgumentError
      nil
    end
  end

  def fields_attributes=(attributes)
    old_fields = raw_profile_fields
    attributes = attributes.to_h.values if !attributes.is_a?(Array) && attributes.respond_to?(:to_h)
    self[:fields] = Array(attributes).filter_map do |attributes_for_field|
      attribute_hash = attributes_for_field.to_h.stringify_keys
      name, value = attribute_hash.values_at('name', 'value').map(&:to_s)
      next if name.blank? && value.blank?

      previous = old_fields.find { |field| field.is_a?(Hash) && field['value'] == value }
      { 'name' => name, 'value' => value, 'verified_at' => previous&.fetch('verified_at', nil) }
    end
  end

  def build_fields
    return if fields.size >= DEFAULT_FIELDS_SIZE

    existing = raw_profile_fields.dup
    (DEFAULT_FIELDS_SIZE - existing.size).times { existing << { 'name' => '', 'value' => '' } }
    self.fields = existing
  end

  def raw_profile_fields
    value = self[:fields]
    value.is_a?(Array) ? value : []
  end
  private :raw_profile_fields

  def hides_followers? = hide_collections?
  def hides_following? = hide_collections?
  def object_type = :person
  def to_param = username
  def to_log_human_identifier = acct

  def ==(other)
    return true if equal?(other)

    other.instance_of?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [self.class, id].hash
  end

  def excluded_from_timeline_account_ids
    Rails.cache.fetch("exclude_account_ids_for:#{id}") do
      block_relationships.pluck(:target_account_id) + blocked_by_relationships.pluck(:account_id) + NativeMute.excluded_ids(id)
    end
  end

  def excluded_from_timeline_domains
    Rails.cache.fetch("exclude_domains_for:#{id}") { domain_blocks.pluck(:domain) }
  end

  def preferred_inbox_url
    shared_inbox_url.presence || inbox_url
  end

  def synchronization_uri_prefix
    return 'local' if local?

    @synchronization_uri_prefix ||= "#{uri[URL_PREFIX_RE]}/"
  end

  def show_collections=(value)
    self.hide_collections = !ActiveModel::Type::Boolean.new.cast(value)
  end

  def show_collections
    !hide_collections
  end

  def unlocked=(value)
    self.locked = !ActiveModel::Type::Boolean.new.cast(value)
  end

  def unlocked
    !locked
  end

  def emojis(source: nil)
    @emojis ||= CustomEmoji.from_text(emojifiable_text, domain, source:)
  end

  def emojifiable_text
    [note, display_name, fields.map(&:name), fields.map(&:value)].join(' ')
  end

  def clean_feed_manager
    FeedManager.instance.clean_feeds!(:home, [id])
  end

  # The retired owned_lists association used to clean each list feed through
  # the retired List before_destroy hook. Rows cascade from the account delete.
  def clean_owned_list_feeds
    FeedManager.instance.clean_feeds!(:list, Lists::List.owned_ids(id))
  end

  def ensure_keys!
    return unless local? && public_key.blank? && keypairs.empty?

    generate_keys
    save!
  end

  def feature_interaction_policy
    InteractionPolicy.new(feature_approval_policy.to_i)
  end

  def feature_policy_as_keys(kind)
    raise ArgumentError unless kind.in?(%i(automatic manual))
    return local_feature_policy(kind) if local?

    feature_interaction_policy.send(kind).as_keys
  end

  def feature_policy_for_account(other_account, follow_source: nil)
    return :denied if other_account.nil? || (local? && !discoverable?)
    return locked? && !followed_by?(other_account, source: follow_source) && self != other_account ? :denied : :automatic if local?
    return :automatic if self == other_account
    return :missing if feature_approval_policy.zero?

    automatic_policy = feature_interaction_policy.automatic
    following_self = nil
    followed_by_self = nil
    return :automatic if automatic_policy.public?

    if automatic_policy.followers?
      following_self = followed_by?(other_account, source: follow_source)
      return :automatic if following_self
    end
    if automatic_policy.following?
      followed_by_self = following?(other_account, source: follow_source)
      return :automatic if followed_by_self
    end
    manual_policy = feature_interaction_policy.manual
    return :manual if manual_policy.public?

    if manual_policy.followers?
      following_self = followed_by?(other_account, source: follow_source) if following_self.nil?
      return :manual if following_self
    end
    if manual_policy.following?
      followed_by_self = following?(other_account, source: follow_source) if followed_by_self.nil?
      return :manual if followed_by_self
    end
    return :unknown if [automatic_policy, manual_policy].any?(&:unsupported_policy?)

    :denied
  end

  def local_feature_policy(kind)
    return [] if kind == :manual || !discoverable?

    [locked? ? :followers : :public]
  end
  private :local_feature_policy

  def featureable_by?(other_account)
    return discoverable? && (!locked? || followed_by?(other_account) || other_account.id == id) if local?

    feature_policy_for_account(other_account).in?(%i(automatic manual))
  end

  def can_be_attributed_from?(domain)
    variants = self.class.domain_variants(domain).to_set
    self[:attribution_domains].to_set.intersect?(variants)
  end

  def suspended? = suspended_at.present? && !instance_actor?
  def suspended_locally? = suspended? && suspension_origin_local?
  def suspended_permanently? = suspended? && deletion_request.nil?
  def suspended_temporarily? = suspended? && deletion_request.present?
  def unavailable? = deleted? || suspended?
  def permanently_unavailable? = unavailable? && deletion_request.nil?

  def suspend!(date: Time.now.utc, origin: :local, block_email: true)
    transaction do
      create_deletion_request!
      update!(suspended_at: date, suspension_origin: origin)
      create_canonical_email_block! if block_email
    end
    redis.publish("timeline:system:#{id}", { event: :kill }.to_json) if local?
  end

  def unsuspend!
    transaction do
      deletion_request&.destroy!
      update!(suspended_at: nil, suspension_origin: nil)
      destroy_canonical_email_block!
    end
  end

  def silenced? = silenced_at.present?
  def silence!(date = Time.now.utc) = update!(silenced_at: date)
  def unsilence! = update!(silenced_at: nil)
  def sensitized? = sensitized_at.present?
  def sensitize!(date = Time.now.utc) = update!(sensitized_at: date)
  def unsensitize! = update!(sensitized_at: nil)

  def requires_review? = reviewed_at.nil?
  def reviewed? = reviewed_at.present?
  def requested_review? = requested_review_at.present?
  def requires_review_notification? = requires_review? && !requested_review?

  def refresh_instances_view
    return if domain.nil? || Instance.exists?(domain: domain)

    Instance.refresh
    canonical_email_domain = PublicSuffix.domain(domain, ignore_private: true)
    with_redis do |redis|
      redis.pfadd("unique_subdomains_for:#{canonical_email_domain}", domain)
      redis.expire("unique_subdomains_for:#{canonical_email_domain}", 1.minute.seconds)
    end
  end

  def trigger_update_webhooks
    TriggerWebhookWorker.perform_async('account.updated', 'Account', id) if local?
  end

  def enqueue_update_public_statuses_index
    if indexable?
      enqueue_add_to_public_statuses_index
    else
      enqueue_remove_from_public_statuses_index
    end
  end

  def enqueue_add_to_public_statuses_index
    return unless Chewy.enabled?

    AddToPublicStatusesIndexWorker.perform_async(id)
  end

  def enqueue_remove_from_public_statuses_index
    return unless Chewy.enabled?

    RemoveFromPublicStatusesIndexWorker.perform_async(id)
  end

  def add_to_public_statuses_index!
    return unless Chewy.enabled?

    statuses.without_reblogs.public_visibility.reorder(nil).find_in_batches do |batch|
      PublicStatusesIndex.import(batch)
    end
  end

  def remove_from_public_statuses_index!
    return unless Chewy.enabled?

    PublicStatusesIndex.filter(term: { account_id: id }).delete_all
  end

  def announce_fasp(action)
    return unless Mastodon::Feature.fasp_enabled?
    return unless discoverable? || (action == :update && saved_change_to_discoverable?)

    uri = ActivityPub::TagManager.instance.uri_for(self)
    Fasp::AnnounceAccountLifecycleEventWorker.perform_async(uri, action.to_s == 'destroy' ? 'delete' : (action == :create ? 'new' : 'update'))
  end

  def create_canonical_email_block!
    return unless local? && user_email.present?

    begin
      CanonicalEmailBlock.create(reference_account: self, email: user_email)
    rescue Mastodon::Persistence::RecordNotUnique
      # already blocked
    end
  end

  def destroy_canonical_email_block!
    return unless local?

    CanonicalEmailBlock.where(reference_account: self).delete_all
  end

  def searchable_text
    PlainTextFormatter.new(note, local?).to_s if discoverable?
  end

  def searchable_properties
    [].tap do |properties|
      properties << 'bot' if bot?
      properties << 'verified' if fields.any?(&:verified?)
      properties << 'discoverable' if discoverable?
    end
  end

  # ---------------------------------------------------------------------------
  # Relationships / interactions
  # ---------------------------------------------------------------------------

  def preload_relations!(account_ids, domains = nil, **options)
    @preloaded_relations = relations_map(account_ids, domains, **options)
  end

  def use_preloaded_relations!(relations)
    @preloaded_relations = relations
  end

  def relations_map(account_ids, domains = nil, **options)
    relations = {
      blocked_by: Account.blocked_by_map(account_ids, id),
      following: Account.following_map(account_ids, id),
    }
    return relations if options[:skip_blocking_and_muting]

    relations.merge(
      blocking: Account.blocking_map(account_ids, id),
      muting: Account.muting_map(account_ids, id),
      domain_blocking_by_domain: Account.domain_blocking_map_by_domain(domains, id)
    )
  end

  def follow!(other_account, reblogs: nil, notify: nil, languages: nil, uri: nil, rate_limit: false, bypass_limit: false, on_native_insert: nil, persist_follow: nil, persist_direct_follow: nil)
    mark_insert = ->(follow) { follow.on_native_insert = on_native_insert } if on_native_insert
    create_options = { show_reblogs: reblogs.nil? || reblogs, notify: notify.nil? ? false : notify, languages: languages, uri: uri, rate_limit: rate_limit, bypass_follow_limit: bypass_limit }
    stock_scope = -> { active_relationships.create_with(create_options) } if persist_direct_follow || persist_follow
    rel = persist_direct_follow&.call(create_options, stock_scope)
    unless rel
      scope = active_relationships.create_with(create_options)
      pair = { target_account: other_account }
      rel = persist_follow&.call(scope, pair) || scope.find_or_create_by!(pair, &mark_insert)
    end

    rel.show_reblogs = reblogs unless reblogs.nil?
    rel.notify = notify unless notify.nil?
    rel.languages = languages unless languages.nil?

    if rel.changed?
      written = yield rel if block_given? && !rel.previously_new_record?
      rel.save! unless written
    end
    rel
  end

  def request_follow!(other_account, **) = FollowRequests.request!(self, other_account, **)
  def block!(other_account, uri: nil) = block_relationships.create_with(uri: uri).find_or_create_by!(target_account: other_account)
  def mute!(other_account, notifications: nil, duration: 0) = NativeMute.mute!(self, other_account, notifications: notifications, duration: duration)
  def mute_conversation!(conversation) = NativeConversationMute.mute(id, conversation)
  def block_domain!(other_domain) = domain_blocks.find_or_create_by!(domain: other_domain)

  def unfollow!(other_account)
    follow = active_relationships.find_by(target_account: other_account)
    follow&.destroy
  end

  def unblock!(other_account)
    block = block_relationships.find_by(target_account: other_account)
    block&.destroy
  end

  def unmute!(other_account) = NativeMute.unmute!(self, other_account)
  def unmute_conversation!(conversation) = NativeConversationMute.unmute(id, conversation)

  def unblock_domain!(other_domain)
    block = domain_blocks.find_by(domain: normalized_domain(other_domain))
    block&.destroy
  end

  def following?(other_account, source: nil, **read_options)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account
    preloaded_relation(:following, other_id) do
      if source
        source.following?(self, other_account, **read_options) { active_relationships.exists?(target_account_id: other_id) }
      else
        active_relationships.exists?(target_account_id: other_id)
      end
    end
  end

  def following_anyone?(source: nil)
    return source.following_anyone?(self) { active_relationships.exists? } if source

    active_relationships.exists?
  end

  def not_following_anyone?(**options) = !following_anyone?(**options)
  def followed_by?(other_account, source: nil) = other_account.following?(self, source:)

  def blocking?(other_account, source: nil)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account
    preloaded_relation(:blocking, other_id) do
      if source
        source.blocking?(self, other_account) { block_relationships.exists?(target_account_id: other_id) }
      else
        block_relationships.exists?(target_account_id: other_id)
      end
    end
  end

  def blocked_by?(other_account, source: nil)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account
    preloaded_relation(:blocked_by, other_id) do
      if source && other_account.is_a?(Account)
        source.blocking?(other_account, self) { other_account.block_relationships.exists?(target_account_id: id) }
      else
        blocked_by_relationships.exists?(account_id: other_id)
      end
    end
  end

  def domain_blocking?(other_domain, source: nil)
    preloaded_relation(:domain_blocking_by_domain, other_domain) do
      source ? source.domain_blocking?(self, other_domain) { domain_blocks.exists?(domain: other_domain) } : domain_blocks.exists?(domain: other_domain)
    end
  end

  def blocking_or_domain_blocking?(other_account)
    return true if blocking?(other_account)
    return false if other_account.domain.blank?

    domain_blocking?(other_account.domain)
  end

  def muting?(other_account)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account
    preloaded_relation(:muting, other_id) { NativeMute.muting?(id, other_account) }
  end

  def muting_conversation?(conversation) = NativeConversationMute.muting?(id, conversation)
  def muting_notifications?(other_account) = NativeMute.muting_notifications?(id, other_account)
  def muting_reblogs?(other_account) = active_relationships.exists?(target_account: other_account, show_reblogs: false)

  def requested?(other_account, source: nil)
    return source.requested?(self, other_account) { requested?(other_account) } if source

    FollowRequests.requested?(id, other_account.is_a?(Account) ? other_account.id : other_account)
  end

  def favourited?(status) = FavouriteRepository.exists?(account_id: id, status_id: status.proper.id)
  def bookmarked?(status) = BookmarkRepository.exists?(account_id: id, status_id: status.proper.id)
  def reblogged?(status)
    proper = status&.proper
    return false unless proper&.id

    Status.find_by(account_id: id, reblog_of_id: proper.id).present?
  end
  def pinned?(status) = status_pins.exists?(status: status)

  def status_matches_filters(status)
    active_filters = FilterCache.for_account(id)
    FilterCache.apply(active_filters, status)
  end

  def followers_for_local_distribution
    followers.local
  end

  def lists_for_local_distribution
    Lists::List.local_distribution(id)
  end

  def remote_followers_hash(url)
    url_prefix = url[Account::URL_PREFIX_RE]
    return if url_prefix.blank?

    Rails.cache.fetch("followers_hash:#{id}:#{url_prefix}/") do
      digest = "\x00" * 32
      Follow.where(target_account_id: id).includes(:account).find_each do |follow|
        account = follow.account
        next unless account&.remote?

        uri = account.uri.to_s
        next unless uri == url_prefix || uri.start_with?("#{url_prefix}/")

        Xorcist.xor!(digest, Digest::SHA256.digest(uri))
      end
      digest.unpack1('H*')
    end
  end

  def local_followers_hash
    Rails.cache.fetch("followers_hash:#{id}:local") do
      digest = "\x00" * 32
      Follow.where(target_account_id: id).includes(:account).find_each do |follow|
        account = follow.account
        next unless account&.local?

        uri = account.id_scheme == 'numeric_ap_id' ? ActivityPub::TagManager.instance.uri_for_account_id(account.id) : ActivityPub::TagManager.instance.uri_for_username(account.username)
        Xorcist.xor!(digest, Digest::SHA256.digest(uri))
      end
      digest.unpack1('H*')
    end
  end

  def normalized_domain(domain)
    TagManager.instance.normalize_domain(domain)
  end

  def merge_with!(other_account)
    Account::Merging::ACCOUNT_MERGING_CLASSES.each do |attribute, classes|
      classes.each do |klass|
        if klass == :follow_requests
          FollowRequests.reassign!(other_account.id, id, attribute == :account_id ? :outgoing : :incoming)
        elsif klass == :list_accounts
          merge_list_accounts!(other_account)
        elsif klass == FavouriteRepository
          FavouriteRepository.reattribute(other_account.id, id)
        elsif klass == NativeMute
          NativeMute.reattribute(attribute, other_account.id, id)
        elsif klass == :poll_votes
          PollVoteRepository.reassign_account(other_account.id, id)
        elsif klass == :tag_follows
          TagFollows.merge_to!(from: other_account, into: self)
        else
          merge_owned_records!(klass.where(attribute => other_account.id), attribute, other_account.id)
        end
      end
    end
    Rails.cache.delete_matched("followers_hash:#{id}:*")
    Rails.cache.delete_matched("relationships:#{id}:*")
    Rails.cache.delete_matched("relationships:*:#{id}")
  end

  def merge_owned_records!(scope, foreign_key, previous_id)
    scope = scope.reorder(nil) if scope.respond_to?(:reorder)
    iterator = scope.respond_to?(:find_each) ? :find_each : :each
    scope.public_send(iterator) do |record|
      next unless record.public_send(foreign_key) == previous_id

      Account.transaction(requires_new: true) do
        if record.respond_to?(:update_attribute)
          record.update_attribute(foreign_key, id)
        else
          record.update!(foreign_key => id)
        end
      end
    rescue Mastodon::Persistence::RecordNotUnique
      next
    end
  end
  private :merge_owned_records!

  def merge_list_accounts!(other_account)
    rows = ListQueries.db { |db| ListQueries::MembershipRowsForAccount.call(db, account_id: other_account.id) }
    rows.each do |row|
      ListQueries.db { |db| ListQueries::ReassignMembershipAccount.call(db, id: row.id, account_id: id) }
    rescue Mastodon::Persistence::RecordNotUnique
      next
    end
  end

  def preloaded_relation(type, key)
    @preloaded_relations && @preloaded_relations[type] ? @preloaded_relations[type][key].present? : yield
  end

  # ---------------------------------------------------------------------------
  # Use the account itself for interpolation. An anonymous adapter has neither
  # a model name nor an id and cannot generate stock storage paths or URLs.
  # ---------------------------------------------------------------------------

  extend Avatar::ClassMethods
  extend Header::ClassMethods

  def self.attachment_definitions
    @attachment_definitions ||= %i(avatar header).index_with do |name|
      {
        styles: ->(file) { send(:"#{name}_styles", file) },
        convert_options: { all: '+profile "!icc,*" +set date:modify +set date:create +set date:timestamp' },
        processors: [:lazy_thumbnail],
      }
    end
  end

  def avatar
    @avatar_attachment ||= Paperclip::Attachment.new(:avatar, self, self.class.attachment_definitions.fetch(:avatar))
  end

  def header
    @header_attachment ||= Paperclip::Attachment.new(:header, self, self.class.attachment_definitions.fetch(:header))
  end

  def avatar=(io)
    avatar.assign(io)
  end

  def header=(io)
    header.assign(io)
  end

  def avatar?
    avatar_file_name.present? || avatar_remote_url.present?
  end

  def header?
    header_file_name.present? || header_remote_url.present?
  end

  def avatar_original_url
    avatar.url(:original)
  end

  def avatar_static_url
    avatar_content_type == 'image/gif' ? avatar.url(:static) : avatar_original_url
  end

  def header_original_url
    header.url(:original)
  end

  def header_static_url
    header_content_type == 'image/gif' ? header.url(:static) : header_original_url
  end

  def download_avatar!(url = nil)
    download_attachment!(:avatar, url)
  end

  def download_header!(url = nil)
    download_attachment!(:header, url)
  end

  alias reset_avatar! download_avatar!
  alias reset_header! download_header!

  def avatar_remote_url=(url)
    return if self[:avatar_remote_url] == url && avatar_file_name.present?

    self[:avatar_remote_url] = url
    download_avatar!(url) unless url.nil?
  end

  def header_remote_url=(url)
    url = '' if url.nil?
    return if self[:header_remote_url] == url && header_file_name.present?

    self[:header_remote_url] = url
    download_header!(url) if url.present?
  end

  def download_attachment!(name, url = nil)
    url ||= self[:"#{name}_remote_url"]
    return if url.blank?

    begin
      parsed_url = Addressable::URI.parse(url).normalize
    rescue Addressable::URI::InvalidURIError
      return
    end
    return if !%w(http https).include?(parsed_url.scheme) || parsed_url.host.blank?

    begin
      Request.new(:get, url).perform do |response|
        raise Mastodon::UnexpectedResponseError, response unless (200...300).cover?(response.code)

        limit = name == :avatar ? Avatar::AVATAR_LIMIT : Header::HEADER_LIMIT
        public_send(:"#{name}=", ResponseWithLimit.new(response, limit))
      end
    rescue Mastodon::UnexpectedResponseError, *Mastodon::HTTP_CONNECTION_ERRORS => e
      Rails.logger.debug { "Error fetching remote #{name}: #{e}" }
      public_send(:"#{name}_file_name=", nil) if public_send(:"#{name}_file_name").present?
      raise e unless false
    rescue Paperclip::Errors::NotIdentifiedByImageMagickError, Addressable::URI::InvalidURIError, Mastodon::HostValidationError, Mastodon::LengthValidationError, Paperclip::Error, Mastodon::DimensionsValidationError, Mastodon::StreamValidationError => e
      Rails.logger.debug { "Error fetching remote #{name}: #{e}" }
      public_send(:"#{name}_file_name=", nil) if public_send(:"#{name}_file_name").present?
    end
  end
end
