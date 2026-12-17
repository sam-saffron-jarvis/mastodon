# frozen_string_literal: true

# == Schema Information
#
# Table name: email_domain_blocks
#
#  id                  :bigint(8)        not null, primary key
#  allow_with_approval :boolean          default(FALSE), not null
#  domain              :string           default(""), not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  parent_id           :bigint(8)
#
# Plain ActiveModel replacement for the retired EmailDomainBlock AR model.
class EmailDomainBlock
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Serialization
  extend ActiveModel::Naming

  READ_BATCH_SIZE = 1_000
  ID_RANGE = (-(2**63)..((2**63) - 1))

  INSERT_LABEL = 'EmailDomainBlockQueries::Insert'.freeze
  UPDATE_LABEL = 'EmailDomainBlockQueries::Update'.freeze
  DELETE_LABEL = 'EmailDomainBlockQueries::Delete'.freeze

  attribute :id, :integer, limit: 8
  attribute :allow_with_approval, :boolean, default: false
  attribute :domain, :string, default: ''
  attribute :parent_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  attr_accessor :other_domains

  validates :domain, presence: true
  validates :domain, domain: true
  validate :normalize_domain
  validate :validate_domain_uniqueness

  class Matcher
    def initialize(domain_or_domains, attempt_ip: nil)
      @uris = extract_uris(domain_or_domains)
      @attempt_ip = attempt_ip
    end

    def match?(...)
      blocking?(...) || invalid_uri?
    end

    private

    def invalid_uri?
      @uris.any?(&:nil?)
    end

    def blocking?(allow_with_approval: false)
      blocks = EmailDomainBlock.matching_signup_domains(domains_with_variants, allow_with_approval:)
      blocks.each { |block| block.history.add(@attempt_ip.to_s) } if @attempt_ip.present?
      blocks.any?
    end

    def domains_with_variants
      @uris.flat_map do |uri|
        next if uri.nil?

        EmailDomainBlock.domain_variants(uri.normalized_host)
      end.uniq
    end

    def extract_uris(domain_or_domains)
      Array(domain_or_domains).map do |str|
        domain = if str.include?('@')
                   str.split('@', 2).last
                 else
                   str
                 end

        Addressable::URI.new.tap { |u| u.host = domain.strip } if domain.present?
      rescue Addressable::URI::InvalidURIError, IDN::Idna::IdnaError
        nil
      end
    end
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      record = new(attributes)
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      instantiate(row.to_h)
    end

    def read
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
    end

    def write(label)
      if Mastodon::QsqlRuntime.ar_free?
        Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: [label]) { |db| yield db }
      else
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
      end
    end

    def transaction(&block)
      Qsql.source.transaction(connection_owner: ApplicationRecord, &block)
    end

    def matching_signup_domains(domains, allow_with_approval:)
      return [] if domains.empty?

      read { |db| EmailDomainBlockQueries::ByDomainVariants.call(db, domains:, allow_with_approval:) }.map { |row| from_row(row) }
    end

    def selected(ids)
      ids = Array(ids).map(&:to_i)
      return [] if ids.empty?

      read { |db| EmailDomainBlockQueries::ByIds.call(db, ids:) }.map { |row| from_row(row) }
    end

    def api_page(limit:, max_id: nil, since_id: nil, min_id: nil)
      forward = min_id.present?
      before = max_id.present? ? max_id.to_i : nil
      lower_cursor = forward ? min_id : since_id
      after = lower_cursor.present? ? lower_cursor.to_i : nil
      return [] if limit.zero? || (before && before <= ID_RANGE.begin) || (after && after >= ID_RANGE.end)

      before = nil if before && before > ID_RANGE.end
      after = nil if after && after < ID_RANGE.begin
      query = EmailDomainBlockQueries::ApiPage.variant(forward ? :forward : :backward)
      rows = read { |db| query.call(db, limit:, before:, after:) }
      rows.reverse! if forward
      rows.map { |row| from_row(row) }
    end

    def each_parent_with_children(allow_with_approval: nil)
      return enum_for(__method__, allow_with_approval:) unless block_given?

      after_id = nil
      loop do
        parents, children = read do |db|
          parents = EmailDomainBlockQueries::ParentBatch.call(db, allow_with_approval:, after_id:, limit: READ_BATCH_SIZE)
          children = EmailDomainBlocks::Queries::Children.call(db, ids: parents.map(&:id))
          [parents, children]
        end
        grouped = children.group_by(&:parent_id)
        parents.each do |row|
          parent = from_row(row)
          yield parent.preload_children(grouped.fetch(parent.id, []).map { |child| from_row(child) })
        end
        break if parents.size < READ_BATCH_SIZE

        after_id = parents.last.id
      end
    end

    def direct_child_count(parent_id)
      read { |db| EmailDomainBlockQueries::CountChildren.call(db, parent_id:) }
    end

    def domain_variants(domain)
      segments = domain.to_s.split('.')
      Array.new(segments.size) { |i| segments[i..].join('.') }
    end

    def find(id)
      lookup(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailDomainBlock with 'id'=#{id.inspect}")
    end

    def lookup(id)
      return if id.nil?

      row = read { |db| EmailDomainBlockQueries::Find.call(db, id:) }
      from_row(row) if row
    end

    def lookup_domain(domain)
      row = read { |db| EmailDomainBlockQueries::FindByDomain.call(db, domain: domain.to_s) }
      from_row(row) if row
    end

    def count
      read { |db| EmailDomainBlockQueries::Count.call(db) }
    end

    def domain_blocked?(domain)
      !!read { |db| EmailDomainBlockQueries::ExistsByDomain.call(db, domain: domain.to_s) }
    end

    def block?(domain_or_domains, attempt_ip: nil)
      Matcher.new(domain_or_domains, attempt_ip:).match?
    end

    def requires_approval?(domain_or_domains, attempt_ip: nil)
      Matcher.new(domain_or_domains, attempt_ip:).match?(allow_with_approval: true)
    end

    def create(attributes = {})
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = {})
      record = new(attributes)
      record.save!
      record
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
    @destroyed = false
    @parent = nil
    @children = nil
    @history = nil
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def allow_with_approval? = allow_with_approval == true

  def parent
    return nil if parent_id.nil?

    @parent ||= EmailDomainBlock.lookup(parent_id)
  end

  def parent=(value)
    @parent = value
    self.parent_id = value&.id
  end

  def preload_children(records)
    @children = records
    self
  end

  def children
    return [] if id.nil?

    @children ||= EmailDomainBlock.read { |db| EmailDomainBlockQueries::ByParentId.call(db, parent_id: id) }
                                 .map { |row| EmailDomainBlock.from_row(row) }
  end

  def history
    @history ||= Trends::History.new('email_domain_blocks', id)
  end

  def to_log_human_identifier
    domain
  end

  def save(validate: true)
    save!(validate:)
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!(validate: true)
    raise Mastodon::Persistence::RecordInvalid.new(self) if validate && !valid?

    now = Time.now.utc
    if new_record?
      row = self.class.write(INSERT_LABEL) do |db|
        EmailDomainBlockQueries::Insert.call(
          db, allow_with_approval: allow_with_approval? ? true : false, domain: domain.to_s,
              parent_id:, created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        EmailDomainBlockQueries::Update.call(
          db, id:, allow_with_approval: allow_with_approval? ? true : false, domain: domain.to_s,
              parent_id:, updated_at: now
        )
      end
    end
    self.updated_at = row.updated_at
    @new_record = false
    self
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(ActiveModel::ValidationError, self)
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| EmailDomainBlockQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'EmailDomainBlock was not destroyed')
  end

  def to_param
    id&.to_s
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def normalize_domain
    return if domain.blank?

    self.domain = TagManager.instance.normalize_domain(domain)
  rescue Addressable::URI::InvalidURIError
    errors.add(:domain, :invalid)
  end

  def validate_domain_uniqueness
    return if domain.blank?

    exists = if new_record?
               self.class.read { |db| EmailDomainBlockQueries::ExistsByDomain.call(db, domain: domain.to_s) }
             else
               self.class.read { |db| EmailDomainBlockQueries::ExistsByDomainExcept.call(db, domain: domain.to_s, except_id: id.to_i) }
             end
    errors.add(:domain, :taken) if exists
  end
end
