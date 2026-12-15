# frozen_string_literal: true

# == Schema Information
#
# Table name: domain_blocks
#
#  id                         :bigint(8)        not null, primary key
#  domain                     :string           default(""), not null
#  obfuscate                  :boolean          default(FALSE), not null
#  private_comment            :text
#  public_comment             :text
#  reject_media               :boolean          default(FALSE), not null
#  reject_reports             :boolean          default(FALSE), not null
#  severity                   :integer          default("silence")
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  moderation_subscription_id :bigint(8)
#

# Replacement for the retired DomainBlock ActiveRecord model. Reads and writes
# are named statements in DomainBlockQueries.
class DomainBlock
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Validations::Callbacks

  class SeverityType < ActiveModel::Type::Value
    def initialize(map)
      @map = map
      super()
    end

    def type = :string

    def cast(value)
      return if value.nil?

      key = value.to_s
      return key if @map.key?(key)

      @map.key(value) || value.presence
    end

    def serialize(value)
      cast(value)
    end
  end

  SEVERITIES = { 'silence' => 0, 'suspend' => 1, 'noop' => 2 }.freeze
  SEVERITY_VALUES = SEVERITIES.invert.freeze

  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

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

  attribute :id, :integer, limit: 8
  attribute :domain, :string, default: ''
  attribute :obfuscate, :boolean, default: false
  attribute :private_comment, :string
  attribute :public_comment, :string
  attribute :reject_media, :boolean, default: false
  attribute :reject_reports, :boolean, default: false
  attribute :severity, SeverityType.new(SEVERITIES), default: 'silence'
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :moderation_subscription_id, :integer, limit: 8

  attr_writer :moderation_subscription

  before_validation :normalize_domain
  validates :domain, presence: true, domain: true
  validate :domain_uniqueness
  validates :severity, inclusion: { in: SEVERITIES.keys }

  def initialize(attributes = nil)
    super(attributes || {})
    @new_record = true
    @destroyed = false
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def primary_key
      'id'
    end

    def has_query_constraints?
      false
    end

    def composite_primary_key?
      false
    end

    def polymorphic_name
      'DomainBlock'
    end

    def domain_variants(domain)
      segments = domain.to_s.split('.')
      Array.new(segments.size) { |i| segments[i..].join('.') }
    end

    def severities
      SEVERITIES
    end

    def severity_value(value)
      return value if value.is_a?(Integer)

      SEVERITIES.fetch(value.to_s, 0)
    end

    def find_by(attributes = nil, **keywords)
      attributes = (attributes || {}).merge(keywords).symbolize_keys
      row = if attributes.key?(:id)
              id = cast_id(attributes[:id])
              return nil unless id && ID_RANGE.cover?(id)

              read { |db| DomainBlockQueries::Find.call(db, id: id) }
            elsif attributes.key?(:domain)
              read { |db| DomainBlockQueries::FindByDomain.call(db, domain: attributes[:domain]) }
            end
      from_row(row) if row
    end

    def find(id)
      raw = id.respond_to?(:id) ? id.id : id
      record = find_by(id: raw)
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find DomainBlock with 'id'=#{raw.inspect}"
    end

    def exists?(attributes = nil, **keywords)
      attributes = (attributes || {}).merge(keywords).symbolize_keys
      if attributes.key?(:id) && !attributes.key?(:domain)
        return !find_by(id: attributes[:id]).nil?
      end
      return false unless attributes.key?(:domain)

      parts = []
      args = { domain: attributes[:domain] }
      if attributes.key?(:severity)
        parts << :severity
        args[:severity] = severity_value(attributes[:severity])
      end
      read { |db| !DomainBlockQueries::Exists.variant(*parts).call(db, **args).nil? }
    end

    def where(attributes = {})
      Collection.new.tap { |c| c.apply_where(attributes) }
    end

    def all
      Collection.new
    end

    def none
      Collection.new(empty: true)
    end

    def order(attributes = {})
      Collection.new.tap { |c| c.apply_order(attributes) }
    end

    def with_user_facing_limitations
      Collection.new.tap { |c| c.apply_where(severity: %w(silence suspend)) }
    end

    def with_limitations
      Collection.new.tap do |c|
        c.add_mode(:with_limitations)
      end
    end

    def suspend
      Collection.new.tap { |c| c.apply_where(severity: %w(suspend)) }
    end

    def by_severity
      Collection.new.tap { |c| c.apply_order(by_severity: true) }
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

    def count
      all.count
    end

    def pluck(*columns)
      all.pluck(*columns)
    end

    def rule_for(domain)
      return if domain.blank?

      uri      = Addressable::URI.new.tap { |u| u.host = domain.strip.delete('/') }
      variants = domain_variants(uri.normalized_host)
      row = read { |db| DomainBlockQueries::RuleFor.call(db, domains: variants) }
      from_row(row) if row
    rescue Addressable::URI::InvalidURIError, IDN::Idna::IdnaError
      nil
    end

    def suspend?(domain)
      !!rule_for(domain)&.suspend?
    end

    def silence?(domain)
      !!rule_for(domain)&.silence?
    end

    def reject_media?(domain)
      !!rule_for(domain)&.reject_media?
    end

    def reject_reports?(domain)
      !!rule_for(domain)&.reject_reports?
    end

    alias blocked? suspend?

    def from_row(row)
      record = new(
        id: row.id,
        domain: row.domain,
        obfuscate: row.obfuscate,
        private_comment: row.private_comment,
        public_comment: row.public_comment,
        reject_media: row.reject_media,
        reject_reports: row.reject_reports,
        severity: row.severity,
        created_at: row.created_at,
        updated_at: row.updated_at,
        moderation_subscription_id: row.moderation_subscription_id
      )
      record.send(:mark_persisted)
      record
    end

    def cast_id(value)
      ID_TYPE.cast(value)
    rescue ActiveModel::RangeError
      nil
    end

    def read(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def transaction(&block)
      translate_errors { Qsql.source.transaction(connection_owner: ApplicationRecord, &block) }
    end

    def translate_errors
      yield
    rescue PG::Error => e
      target = PG_ERRORS.find { |pg_class, _| pg_class === e }&.last
      raise unless target

      raise target, "#{e.class}: #{e.message}"
    end
  end

  class Collection
    include Enumerable

    def initialize(empty: false)
      @filters = {}
      @not_domains = nil
      @order = nil
      @mode = nil
      @empty = empty
    end

    def apply_where(attributes)
      attributes.to_h.symbolize_keys.each do |key, value|
        case key
        when :domain
          @filters[:domains] = Array(value)
        when :severity
          @filters[:severities] = Array(value).map { |v| DomainBlock.severity_value(v) }
        when :moderation_subscription_id
          @filters[:moderation_subscription_id] = value
        when :reject_media
          @filters[:reject_media] = !!value
        when :id
          @filters[:ids] = Array(value).map(&:to_i)
        else
          raise ArgumentError, "Unsupported DomainBlock.where key: #{key.inspect}"
        end
      end
      self
    end

    def apply_order(attributes)
      attributes = attributes.to_h.symbolize_keys
      if attributes[:by_severity]
        @order = :by_severity
      elsif attributes.key?(:id)
        @order = attributes[:id].to_s == 'desc' ? :desc : :asc
      end
      self
    end

    def add_mode(mode)
      @mode = mode
      self
    end

    def where_domain_patterns(patterns)
      @filters[:domain_patterns] = Array(patterns).map(&:to_s)
      self
    end

    def where(attributes = {})
      apply_where(attributes) unless attributes.empty?
      self
    end

    def not(attributes = {})
      attributes = attributes.to_h.symbolize_keys
      @not_domains = Array(attributes[:domain]).map(&:to_s) if attributes.key?(:domain)
      self
    end

    def by_severity
      apply_order(by_severity: true)
    end

    def order(attributes = {})
      apply_order(attributes)
    end

    def limit(_)
      self
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      @loaded ||= load
    end
    alias to_ary to_a

    def pluck(*columns)
      columns = columns.map(&:to_sym)
      values = to_a.map { |record| columns.map { |column| record.public_send(column) } }
      columns.size == 1 ? values.map(&:first) : values
    end

    def to_a_paginated_by_id(limit, options = {})
      opts = options.to_h.symbolize_keys
      limit = limit.to_i
      if opts[:min_id].present?
        min_id = DomainBlock.cast_id(opts[:min_id])
        max_id = opts[:max_id].present? ? DomainBlock.cast_id(opts[:max_id]) : nil
        parts = [:after_min, :ascending]
        binds = { limit: limit, min_id: min_id || 0 }
        if max_id
          parts << :before
          binds[:max_id] = max_id
        end
        DomainBlock.read { |db| DomainBlockQueries::Page.variant(*parts).call(db, **binds) }
          .map { |row| DomainBlock.from_row(row) }.reverse
      else
        max_id = opts[:max_id].present? ? DomainBlock.cast_id(opts[:max_id]) : nil
        since_id = opts[:since_id].present? ? DomainBlock.cast_id(opts[:since_id]) : nil
        parts = [:descending]
        binds = { limit: limit }
        if max_id
          parts << :before
          binds[:max_id] = max_id
        end
        if since_id
          parts << :after_since
          binds[:since_id] = since_id
        end
        DomainBlock.read { |db| DomainBlockQueries::Page.variant(*parts).call(db, **binds) }
          .map { |row| DomainBlock.from_row(row) }
      end
    end

    def count
      load.size
    end

    def exists?
      !to_a.empty?
    end

    def destroy_all
      rows = to_a
      rows.each(&:destroy)
      rows
    end

    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def size = to_a.size
    alias length size
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def [](index) = to_a[index]

    def ==(other)
      to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    end
    alias eql? ==

    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def load
      return [] if @empty

      parts = []
      binds = {}
      parts << :limitations if @mode == :with_limitations

      if @filters.key?(:domain_patterns) && @filters.key?(:domains)
        parts << :domains_or_patterns
        binds[:domains] = @filters[:domains].map(&:to_s)
        binds[:domain_patterns] = @filters[:domain_patterns]
      elsif @filters.key?(:domains)
        parts << :domains
        binds[:domains] = @filters[:domains].map(&:to_s)
      elsif @filters.key?(:domain_patterns)
        parts << :domain_patterns
        binds[:domain_patterns] = @filters[:domain_patterns]
      end
      unless @not_domains.nil?
        parts << :not_domains
        binds[:not_domains] = @not_domains
      end
      if @filters.key?(:severities)
        parts << :severities
        binds[:severities] = @filters[:severities]
      end
      if @filters[:reject_media]
        parts << :reject_media
      end
      if @filters.key?(:moderation_subscription_id)
        parts << :moderation_subscription
        binds[:moderation_subscription_id] = @filters[:moderation_subscription_id]
      end
      if @filters.key?(:ids)
        parts << :ids
        binds[:ids] = @filters[:ids]
      end
      parts.concat(ordered_parts)
      rows = DomainBlock.read { |db| DomainBlockQueries::Rows.variant(*parts).call(db, **binds) }
      rows.map { |row| DomainBlock.from_row(row) }
    end

    def ordered_parts
      case @order
      when :asc then [:order_asc]
      when :desc then [:order_desc]
      when :by_severity then [:order_by_severity]
      else []
      end
    end
  end

  def moderation_subscription
    return @moderation_subscription if defined?(@moderation_subscription)
    return nil if moderation_subscription_id.nil?

    @moderation_subscription = ModerationSubscription.find_by(id: moderation_subscription_id)
  end

  def moderation_subscription=(value)
    @moderation_subscription = value
    self.moderation_subscription_id = value&.id
  end

  def severity?(*names)
    names.any? { |name| severity == name.to_s }
  end

  def silence? = severity == 'silence'
  def suspend? = severity == 'suspend'
  def noop? = severity == 'noop'
  def reject_media? = !!reject_media
  def reject_reports? = !!reject_reports
  def obfuscate? = !!obfuscate

  def policies
    if suspend?
      [:suspend]
    else
      [severity.to_sym, reject_media? ? :reject_media : nil, reject_reports? ? :reject_reports : nil]
        .reject { |policy| policy == :noop }
        .compact
    end
  end

  def stricter_than?(other_block)
    return true  if suspend?
    return false if other_block.suspend? && (silence? || noop?)
    return false if other_block.silence? && noop?

    (reject_media || !other_block.reject_media) && (reject_reports || !other_block.reject_reports)
  end

  def public_domain
    return domain unless obfuscate?

    length        = domain.size
    visible_ratio = length / 4

    domain.chars.map.with_index do |chr, i|
      if i > visible_ratio && i < length - visible_ratio && chr != '.'
        '*'
      else
        chr
      end
    end.join
  end

  def domain_digest
    Digest::SHA256.hexdigest(domain)
  end

  def to_log_human_identifier
    domain
  end

  def to_param
    id&.to_s
  end

  def to_model
    self
  end

  def _read_attribute(name)
    public_send(name)
  end

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def has_attribute?(name) # rubocop:disable Naming/PredicatePrefix
    self.class.attribute_types.key?(name.to_s)
  end

  def type_for_attribute(name)
    self.class.type_for_attribute(name.to_s)
  end

  def persisted?
    !(@new_record || @destroyed)
  end

  def new_record?
    @new_record
  end

  def destroyed?
    @destroyed
  end

  def severity_changed?
    return false unless persisted?

    @original_attributes && @original_attributes['severity'] != severity
  end

  def severity_previously_changed?
    !!@severity_previously_changed
  end

  def save(validate: true)
    return false if validate && !valid?

    persisted? ? update_record : insert_record
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    assign_attributes(attributes)
    save!
    true
  end

  def destroy
    if persisted?
      self.class.transaction { |db| DomainBlockQueries::Delete.call(db, id: id) }
    end
    @destroyed = true
    @new_record = false
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| DomainBlockQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find DomainBlock with 'id'=#{id.inspect}" unless row

    assign_row(row)
    @new_record = false
    @destroyed = false
    @severity_previously_changed = false
    self
  end

  def ==(other)
    return true if equal?(other)

    other.is_a?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def normalize_domain
    self.domain = TagManager.instance.normalize_domain(domain)
  rescue Addressable::URI::InvalidURIError
    errors.add(:domain, :invalid)
  end

  def domain_uniqueness
    return if errors.any? || domain.blank?

    row = self.class.read { |db| DomainBlockQueries::FindByDomain.call(db, domain: domain) }
    errors.add(:domain, :taken) if row && row.id != id
  end

  def assign_row(row)
    self.id = row.id
    self.domain = row.domain
    self.obfuscate = row.obfuscate
    self.private_comment = row.private_comment
    self.public_comment = row.public_comment
    self.reject_media = row.reject_media
    self.reject_reports = row.reject_reports
    self.severity = row.severity
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.moderation_subscription_id = row.moderation_subscription_id
  end

  def mark_persisted
    @new_record = false
    @destroyed = false
    @original_attributes = current_attributes
  end

  def current_attributes
    %w(id domain obfuscate private_comment public_comment reject_media reject_reports severity created_at updated_at moderation_subscription_id)
      .index_with { |name| public_send(name) }
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now
    row = self.class.transaction do |db|
      DomainBlockQueries::Insert.call(
        db,
        domain: domain,
        obfuscate: !!obfuscate,
        private_comment: private_comment,
        public_comment: public_comment,
        reject_media: !!reject_media,
        reject_reports: !!reject_reports,
        severity: SEVERITIES.fetch(severity, 0),
        moderation_subscription_id: moderation_subscription_id,
        created_at: created_at&.floor(6),
        updated_at: updated_at&.floor(6)
      )
    end
    assign_row(row)
    @new_record = false
    @destroyed = false
    @original_attributes = current_attributes
    @severity_previously_changed = false
    ActiveRecord.after_all_transactions_commit { NativeDomainAllow.materialize(domain) }
    true
  end

  def update_record
    previous_severity = @original_attributes && @original_attributes['severity']
    self.updated_at = Time.current.floor(6)
    row = self.class.transaction do |db|
      DomainBlockQueries::Update.call(
        db,
        id: id,
        domain: domain,
        obfuscate: !!obfuscate,
        private_comment: private_comment,
        public_comment: public_comment,
        reject_media: !!reject_media,
        reject_reports: !!reject_reports,
        severity: SEVERITIES.fetch(severity, 0),
        moderation_subscription_id: moderation_subscription_id,
        updated_at: updated_at&.floor(6)
      )
    end
    assign_row(row)
    @original_attributes = current_attributes
    @severity_previously_changed = previous_severity != severity
    true
  end
end
