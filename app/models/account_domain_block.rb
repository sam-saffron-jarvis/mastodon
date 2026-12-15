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
  DELETE_BY_ACCOUNT_LABEL = 'AccountDomainBlockQueries::DeleteByAccountId'.freeze
  IMPORT_BATCH_SIZE = 1_000

  attribute :id, :integer, limit: 8
  attribute :domain, :string
  attribute :account_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :account_id, presence: true, unless: -> { @account&.new_record? }
  validates :domain, presence: true, domain: true
  validate :validate_domain_uniqueness

  class Collection
    def initialize(account_id:, domain: nil)
      @account_id = account_id
      @domain = domain
    end

    def count
      AccountDomainBlock.read do |db|
        if @domain
          AccountDomainBlockQueries::CountExact.call(db, account_id: @account_id, domain: @domain)
        else
          AccountDomainBlockQueries::CountForAccount.call(db, account_id: @account_id)
        end
      end
    end

    def reload
      rows = AccountDomainBlock.read do |db|
        if @domain
          AccountDomainBlockQueries::ForAccount.variant(:domain).call(db, account_id: @account_id, domain: @domain)
        else
          AccountDomainBlockQueries::ForAccount.call(db, account_id: @account_id)
        end
      end
      rows.map { |row| AccountDomainBlock.from_row(row) }
    end

    def sole = reload.sole

    def pluck(attribute)
      raise ArgumentError, 'only domains can be selected' unless attribute == :domain

      return AccountDomainBlock.blocked_domains(@account_id, [@domain]) if @domain

      AccountDomainBlock.domains_for_account(@account_id)
    end

    def create!(domain:)
      raise ArgumentError, 'domain does not match the selection' if @domain && @domain != domain

      AccountDomainBlock.create!(account_id: @account_id, domain:)
    end

    def <<(record)
      raise ArgumentError, 'expected an AccountDomainBlock' unless record.is_a?(AccountDomainBlock)
      raise ArgumentError, 'domain does not match the selection' if @domain && @domain != record.domain

      previous_owner_id = record.account_id
      record.account = Account.find(@account_id)
      record.save!
      if previous_owner_id && previous_owner_id != @account_id
        AccountDomainBlock.invalidate_block_caches(previous_owner_id, record.domain)
      end
      self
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

    def find(id)
      row = read { |db| AccountDomainBlockQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountDomainBlock with 'id'=#{id.inspect}")
    end

    # Match the supplied domain exactly. Creation normalizes only after the
    # lookup, so an exact duplicate is a no-op and a normalized duplicate
    # still goes through normal validation.
    def block!(account_id, domain)
      find_exact(account_id, domain) || create!(account_id:, domain:)
    end

    def unblock!(account_id, raw_domain)
      domain = TagManager.instance.normalize_domain(raw_domain)
      find_exact(account_id, domain)&.destroy
    end

    def blocked_exact?(account_id, domain)
      return false if domain.nil?

      !read { |db| AccountDomainBlockQueries::ExistsByAccountAndDomain.call(db, account_id:, domain: domain.to_s) }.nil?
    end

    def blocked_domains(account_id, domains)
      domains = Array(domains).compact.map(&:to_s).uniq
      return [] if domains.empty?

      read { |db| AccountDomainBlockQueries::BlockedDomains.call(db, account_id:, domains:) }
    end

    def domains_for_account(account_id)
      read { |db| AccountDomainBlockQueries::DomainsForAccount.call(db, account_id:) }
    end

    def preview_counts(account_id, domain)
      read { |db| AccountDomainBlockQueries::PreviewCounts.call(db, account_id:, domain:) }
    end

    def page_for_account(account_id, limit:, max_id:, since_id:)
      binds = { account_id:, limit: }
      parts = []
      if max_id.present?
        parts << :before
        binds[:max_id] = max_id.to_i
      end
      if since_id.present?
        parts << :after
        binds[:since_id] = since_id.to_i
      end

      read { |db| AccountDomainBlockQueries::DomainBlockPage.variant(*parts).call(db, **binds) }
    end

    def each_for_account(account_id)
      after_id = nil
      loop do
        rows = read do |db|
          if after_id
            AccountDomainBlockQueries::AccountBlocksBatch.variant(:after).call(db, account_id:, limit: IMPORT_BATCH_SIZE, after_id:)
          else
            AccountDomainBlockQueries::AccountBlocksBatch.call(db, account_id:, limit: IMPORT_BATCH_SIZE)
          end
        end
        rows.each { |row| yield from_row(row) }
        break if rows.size < IMPORT_BATCH_SIZE

        after_id = rows.last.id
      end
    end

    def delete_for_account(account_id)
      write(DELETE_BY_ACCOUNT_LABEL) { |db| AccountDomainBlockQueries::DeleteByAccountId.call(db, account_id:) }
    end

    def create!(attributes = {})
      new(attributes).save!
    end

    def where(account: nil, account_id: account&.id, domain: nil)
      Collection.new(account_id:, domain:)
    end

    def invalidate_block_caches(account_id, domain)
      Mastodon::QsqlRuntime.current_transaction.after_commit do
        Rails.cache.delete("exclude_domains_for:#{account_id}")
        Rails.cache.delete(['exclude_domains', account_id, domain]) if domain
        Rails.cache.delete("follow_recommendations/#{account_id}")
      end
    end

    private

    def find_exact(account_id, domain)
      return if domain.nil?

      row = read { |db| AccountDomainBlockQueries::FindExact.call(db, account_id:, domain: domain.to_s) }
      from_row(row) if row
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
    self.class.invalidate_block_caches(account_id, domain)
    self
  end

  def destroy
    return if new_record? || @destroyed

    previous_domain = domain
    self.class.write(DELETE_LABEL) { |db| AccountDomainBlockQueries::Delete.call(db, id:) }
    @destroyed = true
    self.class.invalidate_block_caches(account_id, previous_domain)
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
end
