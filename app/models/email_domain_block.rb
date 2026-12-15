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

  class Collection
    include Enumerable

    def initialize(parts: [], binds: {}, order_part: nil)
      @parts = parts.dup
      @binds = binds.dup
      @order_part = order_part
    end

    def where(conditions = {})
      attrs = conditions.to_h.symbolize_keys
      dup_collection.tap do |c|
        attrs.each do |key, value|
          case key
          when :domain
            if value.is_a?(Array)
              c.parts << :domains
              c.binds[:domains] = value.map(&:to_s)
            else
              c.parts << :domain
              c.binds[:domain] = value.to_s
            end
          when :domain_variants
            c.parts << :domains
            c.binds[:domains] = Array(value).map(&:to_s)
          when :allow_with_approval
            c.parts << :allow_with_approval
            c.binds[:allow_with_approval] = value ? true : false
          when :parent_id
            c.parts << :parent_id
            c.binds[:parent_id] = value.to_i
          when :parent
            c.parts << :parent_id
            c.binds[:parent_id] = value.id.to_i
          when :id
            if value.is_a?(Array)
              c.parts << :ids
              c.binds[:ids] = value.map(&:to_i)
            else
              c.parts << :id
              c.binds[:id] = value.to_i
            end
          else
            raise ArgumentError, "unsupported EmailDomainBlock condition #{key.inspect}"
          end
        end
      end
    end

    def merge!(other)
      raise ArgumentError, 'EmailDomainBlock merge requires a collection' unless other.is_a?(Collection)

      @parts.concat(other.parts)
      @binds.merge!(other.binds)
      @order_part = other.order_part if other.order_part
      self
    end

    def merge(other)
      dup_collection.tap { |c| c.merge!(other) }
    end

    def parents
      dup_collection.tap { |c| c.parts << :parents }
    end

    def matches_domain(value)
      dup_collection.tap do |c|
        c.parts << :match
        c.binds[:match] = value.to_s
      end
    end

    def by_domain_length
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, :order_length_desc) }
    end

    def order(ordering = {})
      key, dir = ordering.is_a?(Hash) ? ordering.first : [ordering, :asc]
      part = key.to_sym == :id && dir.to_s == 'desc' ? :order_id_desc : :order_id_asc
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, part) }
    end

    def includes(*) = self
    def preload(*) = self
    def references(*) = self

    def page(number = 1, per: Kaminari.config.default_per_page)
      Kaminari.paginate_array(to_a, total_count: to_a.size).page(number).per(per)
    end

    def to_a_paginated_by_id(limit, options = {})
      records = to_a
      if options[:min_id].present?
        records = records.select { |r| r.id > options[:min_id].to_i }
        records = records.select { |r| r.id < options[:max_id].to_i } if options[:max_id].present?
        records = records.sort_by(&:id).first(limit).reverse
      else
        records = records.sort_by(&:id).reverse
        records = records.select { |r| r.id < options[:max_id].to_i } if options[:max_id].present?
        records = records.select { |r| r.id > options[:since_id].to_i } if options[:since_id].present?
        records = records.first(limit)
      end
      records
    end

    def find(id)
      record = EmailDomainBlock.find(id)
      matches = @parts.empty? || to_a.any? { |r| r.id == record.id }
      matches ? record : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailDomainBlock with 'id'=#{id.inspect}")
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def exists? = !to_a.empty?

    def create!(attributes = {})
      record = EmailDomainBlock.new(attributes.to_h.merge(parent_id: @binds[:parent_id]))
      record.save!
      record
    end

    def create(attributes = {})
      record = EmailDomainBlock.new(attributes.to_h.merge(parent_id: @binds[:parent_id]))
      record.save
      record
    end

    def delete_all
      to_a.each(&:destroy)
    end

    def to_a
      parts = @parts.dup
      parts << @order_part if @order_part
      rows = if parts.empty?
               EmailDomainBlock.read { |db| EmailDomainBlockQueries::Collection.call(db) }
             else
               EmailDomainBlock.read { |db| EmailDomainBlockQueries::Collection.variant(*parts.uniq).call(db, **@binds) }
             end
      rows.map { |row| EmailDomainBlock.from_row(row) }
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    alias async_count count
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)

    protected

    attr_reader :parts, :binds, :order_part

    private

    def dup_collection
      Collection.new(parts: @parts, binds: @binds, order_part: @order_part)
    end
  end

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
      blocks = EmailDomainBlock.where(domain_variants: domains_with_variants, allow_with_approval:).by_domain_length.to_a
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

    def all
      Collection.new
    end
    alias unscoped all

    def parents
      Collection.new.parents
    end

    def where(conditions = {})
      Collection.new.where(conditions)
    end

    def order(ordering = {})
      Collection.new.order(ordering)
    end

    def matches_domain(value)
      Collection.new.matches_domain(value)
    end

    def by_domain_length
      Collection.new.by_domain_length
    end

    def domain_variants(domain)
      segments = domain.to_s.split('.')
      Array.new(segments.size) { |i| segments[i..].join('.') }
    end

    def find(id)
      row = read { |db| EmailDomainBlockQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailDomainBlock with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:domain]
        row = read { |db| EmailDomainBlockQueries::FindByDomain.call(db, domain: attrs[:domain].to_s) }
        return row ? from_row(row) : nil
      end
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find EmailDomainBlock")
    end

    def count
      read { |db| EmailDomainBlockQueries::Count.call(db) }
    end

    def exists?(conditions = {})
      attrs = conditions.to_h.symbolize_keys
      if attrs.keys == [:domain]
        return !read { |db| EmailDomainBlockQueries::ExistsByDomain.call(db, domain: attrs[:domain].to_s) }.nil?
      end

      where(conditions).exists?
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

    @parent ||= EmailDomainBlock.find_by(id: parent_id)
  end

  def parent=(value)
    @parent = value
    self.parent_id = value&.id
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
