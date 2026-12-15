# frozen_string_literal: true

# == Schema Information
#
# Table name: account_domain_blocks
#
#  id         :bigint(8)        not null, primary key
#  domain     :string           not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#

class AccountDomainBlock
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations
  extend ActiveModel::Naming

  INSERT_LABEL = 'AccountDomainBlockQueries::Insert'.freeze
  UPDATE_LABEL = 'AccountDomainBlockQueries::Update'.freeze
  DELETE_LABEL = 'AccountDomainBlockQueries::Delete'.freeze
  DELETE_BY_IDS_LABEL = 'AccountDomainBlockQueries::DeleteByIds'.freeze
  DELETE_BY_ACCOUNT_LABEL = 'AccountDomainBlockQueries::DeleteByAccountId'.freeze

  attribute :id, :integer, limit: 8
  attribute :domain, :string
  attribute :account_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :account_id, presence: true, unless: -> { @account&.new_record? }
  validates :domain, presence: true, domain: true
  validate :validate_domain_uniqueness

  class << self
    def domain_variants(domain)
      segments = domain.to_s.split('.')
      Array.new(segments.size) { |i| segments[i..].join('.') }
    end

    def by_domain_length
      Collection.new.by_domain_length
    end
  end

  class Collection
    include Enumerable

    def initialize(conditions = {}, order_part: nil, limit_value: nil, offset_value: nil)
      @conditions = conditions.dup
      @order_part = order_part
      @limit_value = limit_value
      @offset_value = offset_value
    end

    def where(conditions = nil, **kwargs)
      conds = (conditions || {}).to_h.symbolize_keys.merge(kwargs)
      dup_collection.tap { |c| c.send(:apply_conditions, conds) }
    end

    def by_domain_length
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, :order_domain_length_desc) }
    end

    def order(ordering = nil)
      return self if ordering.nil?

      key, dir = ordering.is_a?(Hash) ? ordering.first : [ordering, :asc]
      part = if key.to_sym == :id && dir.to_s.downcase == 'desc'
               :order_id_desc
             else
               :order_id_asc
             end
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, part) }
    end

    def limit(value)
      dup_collection.tap { |c| c.instance_variable_set(:@limit_value, value.to_i) }
    end

    def offset(value)
      dup_collection.tap { |c| c.instance_variable_set(:@offset_value, value.to_i) }
    end

    def includes(*) = self
    def preload(*) = self
    def references(*) = self

    def <<(record)
      owner_id = @conditions.fetch(:account_id)
      raise ArgumentError, 'expected an AccountDomainBlock' unless record.is_a?(AccountDomainBlock)

      previous_owner_id = record.account_id
      record.account = Account.find(owner_id)
      record.save!
      if previous_owner_id && previous_owner_id != owner_id
        Rails.cache.delete("exclude_domains_for:#{previous_owner_id}")
        Rails.cache.delete(['exclude_domains', previous_owner_id, record.domain])
        Rails.cache.delete("follow_recommendations/#{previous_owner_id}")
      end
      self
    end

    def build(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      attrs[:account_id] ||= @conditions[:account_id] if @conditions[:account_id]
      AccountDomainBlock.new(attrs)
    end

    def new(attributes = {})
      build(attributes)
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

    def find_or_initialize_by(attributes = {})
      find_by(attributes) || build(attributes)
    end

    def find_or_create_by!(attributes = {})
      find_by(attributes) || create!(attributes)
    end

    def find_by(attributes = {})
      where(attributes).first
    end

    def find_by!(attributes = {})
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDomainBlock")
    end

    def find(id)
      record = AccountDomainBlock.find(id)
      if @conditions.empty? || matches?(record)
        record
      else
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDomainBlock with 'id'=#{id.inspect}"
      end
    end

    def exists?(conditions = nil)
      if conditions.is_a?(Hash)
        where(conditions).exists?
      elsif conditions.nil?
        !to_a.empty?
      else
        AccountDomainBlock.exists?(id: conditions)
      end
    end

    def paginate_by_max_id(limit, max_id = nil, since_id = nil)
      scope = where(id_lt: max_id.to_i) if max_id.present?
      scope ||= dup_collection
      scope = scope.where(id_gt: since_id.to_i) if since_id.present?
      scope.order(id: :desc).limit(limit).to_a
    end

    def paginate_by_min_id(limit, min_id = nil, max_id = nil)
      scope = where(id_gt: min_id.to_i) if min_id.present?
      scope ||= dup_collection
      scope = scope.where(id_lt: max_id.to_i) if max_id.present?
      scope.order(id: :asc).limit(limit).to_a.reverse
    end

    def page(number = 1, per: Kaminari.config.default_per_page)
      records = to_a
      Kaminari.paginate_array(records, total_count: records.size).page(number).per(per)
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size.to_i) { |batch| yield batch }
    end

    def delete_all
      ids = to_a.map(&:id)
      return 0 if ids.empty?

      AccountDomainBlock.write(DELETE_BY_IDS_LABEL) do |db|
        AccountDomainBlockQueries::DeleteByIds.call(db, ids:)
      end
      ids.size
    end
    alias destroy_all delete_all

    def to_a
      parts, binds = filter_parts_and_binds
      parts << @order_part if @order_part
      if @limit_value
        parts << :limit
        binds[:limit] = @limit_value
      end
      if @offset_value
        parts << :offset
        binds[:offset] = @offset_value
      end
      rows = AccountDomainBlock.read { |db| AccountDomainBlockQueries::Collection.variant(*parts).call(db, **binds) }
      rows.map { |row| AccountDomainBlock.from_row(row) }
    end
    alias to_ary to_a
    alias reload to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def any?(*args, &block) = to_a.any?(*args, &block)
    def size = to_a.size
    alias length size
    def count(*args, &block)
      if args.empty? && !block && @order_part.nil? && @limit_value.nil? && @offset_value.nil?
        parts, binds = filter_parts_and_binds
        AccountDomainBlock.read { |db| AccountDomainBlockQueries::Count.variant(*parts).call(db, **binds) }
      else
        args.empty? && !block ? to_a.size : to_a.count(*args, &block)
      end
    end
    alias async_count count
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def pluck(*cols) = to_a.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def select(*cols) = cols.size == 1 ? pluck(cols.first) : to_a
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)

    private

    def dup_collection
      Collection.new(@conditions, order_part: @order_part, limit_value: @limit_value, offset_value: @offset_value)
    end

    def apply_conditions(conds)
      conds.each do |key, value|
        case key
        when :id then @conditions[:id] = value.to_i
        when :ids then @conditions[:ids] = Array(value).map(&:to_i)
        when :account_id then @conditions[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :account then @conditions[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :domain
          if value.is_a?(Array)
            @conditions.delete(:domain)
            @conditions[:domains] = value.map(&:to_s)
          else
            @conditions[:domain] = value.to_s
          end
        when :domains then @conditions[:domains] = Array(value).map(&:to_s)
        when :id_lt then @conditions[:id_lt] = value.to_i
        when :id_gt then @conditions[:id_gt] = value.to_i
        else raise ArgumentError, "unsupported AccountDomainBlock condition #{key.inspect}"
        end
      end
    end

    def filter_parts_and_binds
      parts = []
      binds = {}
      conds = @conditions
      if conds.key?(:id)
        parts << :id
        binds[:id] = conds[:id].to_i
      end
      if conds.key?(:ids)
        parts << :ids
        binds[:ids] = Array(conds[:ids]).map(&:to_i)
      end
      if conds.key?(:account_id)
        parts << :account_id
        binds[:account_id] = conds[:account_id].to_i
      end
      if conds.key?(:domain)
        parts << :domain
        binds[:domain] = conds[:domain].to_s
      end
      if conds.key?(:domains)
        parts << :domains
        binds[:domains] = Array(conds[:domains]).map(&:to_s)
      end
      if conds.key?(:id_lt)
        parts << :id_lt
        binds[:before_id] = conds[:id_lt].to_i
      end
      if conds.key?(:id_gt)
        parts << :id_gt
        binds[:after_id] = conds[:id_gt].to_i
      end
      [parts, binds]
    end

    def matches?(record)
      @conditions.all? do |key, value|
        case key
        when :id then record.id == value.to_i
        when :ids then Array(value).map(&:to_i).include?(record.id)
        when :account_id then record.account_id == value.to_i
        when :domain then record.domain == value.to_s
        when :domains then Array(value).map(&:to_s).include?(record.domain)
        else true
        end
      end
    end
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      attrs = attributes.to_h.transform_keys(&:to_s)
      record = new(attrs.slice(*attribute_names))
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

    def all = Collection.new
    alias unscoped all

    def where(conditions = nil, **kwargs)
      Collection.new.where(conditions || {}, **kwargs)
    end

    def order(ordering = nil)
      Collection.new.order(ordering)
    end

    def find(id)
      row = read { |db| AccountDomainBlockQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDomainBlock with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDomainBlock")
    end

    def find_or_initialize_by(attributes)
      find_by(attributes) || new(attributes)
    end

    def find_or_create_by!(attributes)
      find_by(attributes) || create!(attributes)
    end

    def exists?(attributes = {})
      where(attributes).exists?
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

    def count
      all.count
    end

    def delete_all
      all.delete_all
    end
    alias destroy_all delete_all
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(value)
    remember_association(:account, value)
    @account = value
    self.account_id = value&.id
  end

  def valid?(context = nil)
    normalize_domain
    super
  end

  def save(validate: true)
    save!(validate:)
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!(validate: true)
    raise Mastodon::Persistence::RecordInvalid.new(self) if validate && !valid?

    persist_assigned_association(:account, :account_id) if account_id.nil?
    now = Time.now.utc
    row = if new_record?
            self.class.write(INSERT_LABEL) do |db|
              AccountDomainBlockQueries::Insert.call(db, domain: domain.to_s, account_id:, created_at: now, updated_at: now)
            end
          else
            self.class.write(UPDATE_LABEL) do |db|
              AccountDomainBlockQueries::Update.call(db, id:, domain: domain.to_s, account_id:, updated_at: now)
            end
          end
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDomainBlock with 'id'=#{id.inspect}" unless row

    assign_row(row)
    invalidate_caches!
    self
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def destroy
    return if new_record? || @destroyed

    previous_domain = domain
    self.class.write(DELETE_LABEL) { |db| AccountDomainBlockQueries::Delete.call(db, id:) }
    @destroyed = true
    invalidate_caches!(previous_domain)
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'AccountDomainBlock was not destroyed')
  end

  def reload(*)
    row = self.class.read { |db| AccountDomainBlockQueries::Find.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDomainBlock with 'id'=#{id.inspect}" unless row

    assign_row(row)
    self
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

  def normalize_domain
    return if domain.blank?

    self.domain = TagManager.instance.normalize_domain(domain)
  rescue Addressable::URI::InvalidURIError
    errors.add(:domain, :invalid)
  end

  def validate_domain_uniqueness
    return if account_id.nil? || domain.blank?

    exists = if new_record?
               self.class.read { |db| AccountDomainBlockQueries::ExistsByAccountAndDomain.call(db, account_id:, domain: domain.to_s) }
             else
               self.class.read { |db| AccountDomainBlockQueries::ExistsByAccountAndDomainExcept.call(db, account_id:, domain: domain.to_s, except_id: id.to_i) }
             end
    errors.add(:domain, :taken) if exists
  end

  def mark_persisted!
    @new_record = false
  end

  def assign_row(row)
    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    @destroyed = false
  end

  def invalidate_caches!(domain_value = domain)
    Rails.cache.delete("exclude_domains_for:#{account_id}")
    Rails.cache.delete(['exclude_domains', account_id, domain_value]) if domain_value
    Rails.cache.delete("follow_recommendations/#{account_id}")
  end
end
