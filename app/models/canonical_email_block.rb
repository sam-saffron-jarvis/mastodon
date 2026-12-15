# frozen_string_literal: true

# == Schema Information
#
# Table name: canonical_email_blocks
#
#  id                   :bigint(8)        not null, primary key
#  canonical_email_hash :string           default(""), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  reference_account_id :bigint(8)
#
# Plain ActiveModel replacement for the retired CanonicalEmailBlock
# ActiveRecord model. All SQL is in CanonicalEmailBlocks::Queries.
class CanonicalEmailBlock
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Serialization
  extend ActiveModel::Naming

  INSERT_LABEL = 'CanonicalEmailBlocks::Queries::Insert'.freeze
  DELETE_LABEL = 'CanonicalEmailBlocks::Queries::Delete'.freeze
  DELETE_BY_REFERENCE_LABEL = 'CanonicalEmailBlocks::Queries::DeleteByReferenceAccountId'.freeze
  DELETE_BY_HASH_LABEL = 'CanonicalEmailBlocks::Queries::DeleteByHash'.freeze

  attribute :id, :integer, limit: 8
  attribute :canonical_email_hash, :string
  attribute :reference_account_id, :integer, limit: 8
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :canonical_email_hash, presence: true
  validate :validate_hash_uniqueness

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

    def normalize_value_for(name, value)
      raise ArgumentError, "unsupported canonical field: #{name}" unless name.to_sym == :email

      canonicalize_email(value) unless value.nil?
    end

    def canonicalize_email(email)
      email
        .downcase
        .split('@', 2)
        .then { |local, domain| [canonical_username(local), domain] }
        .join('@')
    end

    def canonical_username(username)
      username
        .to_s
        .delete('.')
        .split('+', 2)
        .first
    end

    def digest(value)
      Digest::SHA256.hexdigest(value)
    end

    def matching_email(email)
      rows = read { |db| CanonicalEmailBlocks::Queries::ByHash.call(db, canonical_email_hash: digest(canonicalize_email(email))) }
      rows.map { |row| from_row(row) }
    end

    def unblock_email(email)
      write(DELETE_BY_HASH_LABEL) { |db| CanonicalEmailBlocks::Queries::DeleteByHash.call(db, canonical_email_hash: digest(canonicalize_email(email))) }
    end

    def unblock_account(account_id)
      write(DELETE_BY_REFERENCE_LABEL) { |db| CanonicalEmailBlocks::Queries::DeleteByReferenceAccountId.call(db, reference_account_id: account_id) }
    end

    def count_for_account(account_id)
      read { |db| CanonicalEmailBlocks::Queries::CountForAccount.call(db, reference_account_id: account_id) }
    end

    def block?(email)
      read { |db| !CanonicalEmailBlocks::Queries::ExistsByHash.call(db, canonical_email_hash: digest(canonicalize_email(email))).nil? }
    end

    def find(id)
      find_by(id:) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find CanonicalEmailBlock with 'id'=#{id.inspect}")
    end

    def find_by(id:)
      row = read { |db| CanonicalEmailBlocks::Queries::Find.call(db, id:) }
      from_row(row) if row
    end

    def count
      read { |db| CanonicalEmailBlocks::Queries::Count.call(db) }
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
    @reference_account = nil
    self
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  attr_reader :email

  def email=(value)
    @email = self.class.normalize_value_for(:email, value)
    self.canonical_email_hash = self.class.digest(@email) if @email
  end

  def reference_account
    return nil if reference_account_id.nil?

    @reference_account ||= Account.find_by(id: reference_account_id)
  end

  def reference_account=(account)
    self.reference_account_id = account&.id
  end

  def save
    return false unless valid?

    save!
    true
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.now.utc
    row = self.class.write(INSERT_LABEL) do |db|
      CanonicalEmailBlocks::Queries::Insert.call(
        db, canonical_email_hash:, reference_account_id:, created_at: now, updated_at: now
      )
    end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @new_record = false
    self
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| CanonicalEmailBlocks::Queries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'CanonicalEmailBlock was not destroyed')
  end

  def to_log_human_identifier
    canonical_email_hash
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def validate_hash_uniqueness
    return if canonical_email_hash.blank?

    exists = if new_record?
               self.class.read { |db| CanonicalEmailBlocks::Queries::ExistsByHash.call(db, canonical_email_hash:) }
             else
               self.class.read { |db| CanonicalEmailBlocks::Queries::ExistsByHashExcept.call(db, canonical_email_hash:, id:) }
             end
    errors.add(:canonical_email_hash, :taken) if exists
  end
end
