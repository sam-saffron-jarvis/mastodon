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

    def lookup(id)
      cast = cast_id(id)
      return unless cast && ID_RANGE.cover?(cast)

      row = read { |db| DomainBlockQueries::Find.call(db, id: cast) }
      from_row(row) if row
    end

    def exact_rule(domain)
      row = read { |db| DomainBlockQueries::FindByDomain.call(db, domain:) }
      from_row(row) if row
    end

    def find(id)
      raw = id.respond_to?(:id) ? id.id : id
      lookup(raw) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find DomainBlock with 'id'=#{raw.inspect}")
    end

    def exists_for_domain?(domain, severity: nil)
      read do |db|
        result = if severity
                   DomainBlockQueries::Exists.variant(:severity).call(db, domain:, severity: severity_value(severity))
                 else
                   DomainBlockQueries::Exists.call(db, domain:)
                 end
        !result.nil?
      end
    end

    def exact_rules(domains)
      read { |db| DomainBlockQueries::ExactRules.call(db, domains:) }.map { |row| from_row(row) }
    end

    def public_rules
      read { |db| DomainBlockQueries::PublicRules.call(db) }.map { |row| from_row(row) }
    end

    def suspended_domains
      read { |db| DomainBlockQueries::SuspendedDomains.call(db) }
    end

    def each_export_rule(&block)
      each_rule_batch(DomainBlockQueries::ExportRules, &block)
    end

    def each_obsolete_rule(subscription_id, retained_domains, &block)
      each_rule_batch(DomainBlockQueries::ObsoleteRules, subscription_id:, retained_domains:, &block)
    end

    def purge_matching(domains, subdomain_patterns, dry_run:)
      if dry_run
        return read { |db| DomainBlockQueries::PurgeCount.call(db, domains:, subdomain_patterns:) }
      end

      count = 0
      each_rule_batch(DomainBlockQueries::PurgeBatch, domains:, subdomain_patterns:) do |rule|
        rule.destroy
        count += 1
      end
      count
    end

    def admin_page(limit, cursors)
      ascending = cursors[:min_id].present?
      max_id = cast_id(cursors[:max_id]) if cursors[:max_id].present?
      parts = [ascending ? :ascending : :descending]
      binds = { limit: }
      if ascending
        parts << :after_min
        binds[:min_id] = cast_id(cursors[:min_id]) || 0
      elsif cursors[:since_id].present? && (since_id = cast_id(cursors[:since_id]))
        parts << :after_since
        binds[:since_id] = since_id
      end
      if max_id
        parts << :before
        binds[:max_id] = max_id
      end
      rows = read { |db| DomainBlockQueries::Page.variant(*parts).call(db, **binds) }
      rows.reverse! if ascending
      rows.map { |row| from_row(row) }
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
      read { |db| DomainBlockQueries::Count.call(db) }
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

    private

    def each_rule_batch(query, **scope)
      after_id = nil
      limit = 1_000
      loop do
        rows = read do |db|
          if after_id
            query.variant(:after).call(db, **scope, limit:, after_id:)
          else
            query.call(db, **scope, limit:)
          end
        end
        rows.each { |row| yield from_row(row) }
        break if rows.size < limit

        after_id = rows.last.id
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
