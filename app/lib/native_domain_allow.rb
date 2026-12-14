# frozen_string_literal: true

# Replacement for the retired DomainAllow ActiveRecord model. It owns the same
# domain normalization, validation messages, unique index contract, ordered
# admin cursors and materialised-view/Redis effects, but every read and write
# is a named statement.
module NativeDomainAllow
  extend Redisable

  Queries = NativeDomainAllowQueries

  # The retired model's column types. The string type keeps the raw lookup
  # cast; the bigint type keeps cursor casting and range errors.
  DOMAIN_TYPE = ActiveModel::Type::String.new
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  INT8_MIN = -(2**63)
  INT8_MAX = (2**63) - 1
  # ActiveRecord::Batches#find_each default.
  BATCH_SIZE = 1000

  # The minimal ActiveRecord shape the admin action log's polymorphic target,
  # Pundit's policy lookup and the serializers still ask a retired model value
  # for. The persisted polymorphic type string stays "DomainAllow".
  module LogTarget
    extend ActiveSupport::Concern

    class_methods do
      def primary_key
        'id'
      end

      # rubocop:disable-next Naming/PredicatePrefix -- ActiveRecord's reflection API.
      def has_query_constraints?
        false
      end

      def composite_primary_key?
        false
      end

      def polymorphic_name
        'DomainAllow'
      end

      def model_name
        ActiveModel::Name.new(self, nil, 'DomainAllow')
      end
    end

    def _read_attribute(name)
      public_send(name)
    end

    def to_model
      self
    end

    def read_attribute_for_serialization(name)
      public_send(name)
    end

    def to_param
      id&.to_s
    end

    def to_log_human_identifier
      domain
    end
  end

  # The readers callers used on a loaded row.
  class Record
    include ActiveModel::Conversion
    extend ActiveModel::Naming
    include LogTarget

    attr_reader :id, :domain, :created_at, :moderation_subscription_id

    def initialize(id:, domain:, created_at:, moderation_subscription_id: nil, destroyed: false)
      @id = id
      @domain = domain
      @created_at = created_at
      @moderation_subscription_id = moderation_subscription_id
      @destroyed = destroyed
    end

    def persisted?
      true
    end

    def new_record?
      false
    end

    def destroyed?
      @destroyed
    end

    def mark_destroyed
      @destroyed = true
      self
    end
  end

  # One create candidate. Validation order mirrors the retired model:
  # before_validation normalization (adding :invalid and keeping the raw value
  # when Addressable rejects the host), presence, uniqueness, DomainValidator.
  class Candidate
    include ActiveModel::Model
    include LogTarget

    attr_accessor :domain, :moderation_subscription_id

    def initialize(attributes = {})
      attributes = attributes.to_h.symbolize_keys
      attributes.each_key do |key|
        next if %i(domain moderation_subscription_id).include?(key)

        raise ActiveModel::UnknownAttributeError.new(self, key)
      end

      @domain = attributes[:domain]
      @moderation_subscription_id = attributes[:moderation_subscription_id]
      @record = nil
      @destroyed = false
    end

    # Keep the ActiveRecord locale so RecordInvalid renders the stock text.
    def self.i18n_scope
      :activerecord
    end

    validate :normalize_domain
    validates :domain, presence: true
    validate :domain_uniqueness
    validates :domain, domain: true

    def save(validate: true)
      return false if validate && !valid?

      insert!
      true
    end

    def save!
      raise Mastodon::Persistence::RecordInvalid, self if invalid?

      insert!
      self
    end

    def id
      @record&.id
    end

    def created_at
      @record&.created_at
    end

    def persisted?
      !@record.nil?
    end

    def new_record?
      !persisted?
    end

    def destroyed?
      @destroyed
    end

    def mark_destroyed
      @destroyed = true
      self
    end

    private

    def normalize_domain
      @domain = DOMAIN_TYPE.cast(TagManager.instance.normalize_domain(DOMAIN_TYPE.cast(@domain)))
    rescue Addressable::URI::InvalidURIError
      errors.add(:domain, :invalid)
    end

    def domain_uniqueness
      errors.add(:domain, :taken) if NativeDomainAllow.exists?(@domain, exclude_id: persisted? ? id : nil)
    end

    # The retired model had a commit callback, so ActiveRecord wrapped the
    # INSERT in a transaction. Keep that boundary and register the same
    # after-commit view/Redis effects.
    def insert!
      @record = Qsql.source.transaction(connection_owner: ApplicationRecord) do |db|
        # Active Record's UTC timestamp bind truncates, rather than rounding
        # the last nanoseconds up into the next second.
        now = Time.now.utc.floor(6)
        row = Queries::Insert.call(db, domain: @domain, moderation_subscription_id: @moderation_subscription_id, now:)
        ActiveRecord.after_all_transactions_commit { NativeDomainAllow.materialize(row.domain) }
        NativeDomainAllow.record(row)
      end
    rescue PG::UniqueViolation => e
      raise Mastodon::Persistence::RecordNotUnique, e.message
    end
  end

  class << self
    # DomainControlHelper#domain_not_allowed?, the admin export skip and the
    # unallow service spec.
    def allowed?(domain)
      !rule_for(domain).nil?
    end

    # Stock: blank input is never allowed; otherwise the host is stripped of
    # every slash and normalized by Addressable. Invalid hosts raise, exactly
    # like the retired model (no rescue here).
    def rule_for(domain)
      return if domain.blank?

      uri = Addressable::URI.new.tap { |u| u.host = domain.strip.delete('/') }

      find_by(domain: uri.normalized_host)
    end

    def find_by(domain:)
      row = with_db { |db| Queries::Find.call(db, domain: DOMAIN_TYPE.cast(domain)) }
      record(row) if row
    end

    # ActiveRecord's find casts the id with the column type; an out-of-range
    # value can never match a row, so it is reported as not found like stock.
    def find(id)
      value = ID_TYPE.cast(id)
      value = nil unless value.is_a?(Integer) && value.between?(INT8_MIN, INT8_MAX)

      row = with_db { |db| Queries::FindById.call(db, id: value) }
      return record(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find DomainAllow with 'id'=#{id.inspect}"
    end

    def exists?(domain, exclude_id: nil)
      args = { domain: DOMAIN_TYPE.cast(domain) }
      parts = []
      unless exclude_id.nil?
        parts << :exclude
        args[:exclude_id] = exclude_id
      end
      with_db { |db| !Queries::Exists.variant(*parts).call(db, **args).nil? }
    end

    def count
      with_db { |db| Queries::Count.call(db) }
    end

    def allowed_domains
      with_db { |db| Queries::Domains.call(db) }
    end

    # Admin::ModerationSuggestionsController#set_current_state_by_target.
    def domains_matching(domains)
      values = Array(domains).compact.map { |domain| DOMAIN_TYPE.cast(domain) }.uniq
      return [] if values.empty?

      with_db { |db| Queries::MatchingDomains.call(db, domains: values) }
    end

    def create!(attributes)
      Candidate.new(attributes).tap(&:save!)
    end

    # Paginable.to_a_paginated_by_id. `options` is the same permitted slice the
    # controller used, so array/hash cursor values never reach a bind.
    def page(limit, options)
      if options[:min_id].present?
        parts = %i(after_min forward)
        args = { limit:, min_id: cursor(options[:min_id]) }
        if options[:max_id].present?
          parts << :before
          args[:max_id] = cursor(options[:max_id])
        end
        with_db { |db| Queries::Page.variant(*parts).call(db, **args) }.reverse.map { |row| record(row) }
      else
        parts = [:backward]
        args = { limit: }
        if options[:max_id].present?
          parts << :before
          args[:max_id] = cursor(options[:max_id])
        end
        if options[:since_id].present?
          parts << :since
          args[:since_id] = cursor(options[:since_id])
        end
        with_db { |db| Queries::Page.variant(*parts).call(db, **args) }.map { |row| record(row) }
      end
    end

    # ProcessModerationListsService#collect_retractions!: find_each semantics,
    # primary-key order, batches of 1000, excluding the kept accept targets.
    def each_managed(moderation_subscription_id, keep_domains)
      after = nil
      loop do
        parts = []
        args = { moderation_subscription_id:, limit: BATCH_SIZE }
        unless keep_domains.empty?
          parts << :keep
          args[:keep] = keep_domains
        end
        unless after.nil?
          parts << :after
          args[:after] = after
        end

        rows = with_db { |db| Queries::Managed.variant(*parts).call(db, **args) }
        rows.each { |row| yield record(row) }
        break if rows.size < BATCH_SIZE

        after = rows.last.id
      end
    end

    # Replaces `record.destroy`. No destroy callbacks existed on the retired
    # model, but its commit callbacks put destroy inside a transaction too.
    def destroy(record)
      destroy_id(record.id)
      record.mark_destroyed
    end

    def destroy_id(id)
      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db|
        Queries::Delete.call(db, id:)
      end
    end

    # Admin::InstancesController: one statement for the rendered page, the same
    # count as the retired belongs_to preload.
    def preload_for(instances)
      records = instances.to_a
      return if records.empty?

      domains = records.map(&:domain)
      by_domain = with_db { |db| Queries::ForDomains.call(db, domains:) }
        .to_h { |row| [row.domain, record(row)] }

      records.each { |instance| instance.domain_allow = by_domain[instance.domain] }
    end

    # DomainMaterializable#refresh_instances_view, called after commit.
    def materialize(domain)
      return if domain.nil? || Instance.exists?(domain: domain)

      Instance.refresh
      second_and_top_level_domain = PublicSuffix.domain(domain, ignore_private: true)
      with_redis do |redis|
        key = "unique_subdomains_for:#{second_and_top_level_domain}"
        redis.pfadd(key, domain)
        redis.expire(key, 1.minute.seconds)
      end
    end

    def record(row)
      Record.new(
        id: row.id,
        domain: row.domain,
        created_at: row.created_at,
        moderation_subscription_id: row.moderation_subscription_id
      )
    end

    private

    # Arel serialized cursor binds through the bigint type, so a present but
    # malformed value becomes NULL (no rows) and an out-of-range one raises
    # exactly the stock ActiveModel::RangeError.
    def cursor(value)
      ID_TYPE.serialize(value)
    end

    def with_db(&block)
      Qsql.source.with(connection_owner: ApplicationRecord, &block)
    end
  end
end
