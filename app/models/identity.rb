# frozen_string_literal: true

class Identity
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  COLUMN_NAMES = %w(id provider uid created_at updated_at user_id).freeze

  attribute :id, :integer, limit: 8
  attribute :provider, :string, default: ''
  attribute :uid, :string, default: ''
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :user_id, :integer, limit: 8

  class << self
    def table_name = 'identities'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Identity')
    def column_names = COLUMN_NAMES
    def ignored_columns = []

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def count
      read { |db| IdentityQueries::Count.call(db) }
    end

    def find(id)
      cast = ActiveModel::Type::Integer.new(limit: 8).cast(id)
      row = cast && read { |db| IdentityQueries::Find.call(db, id: cast) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Identity with 'id'=#{id.inspect}"
    end

    def lookup(uid:, provider:)
      row = read { |db| IdentityQueries::FindByUidProvider.call(db, uid: uid.to_s, provider: provider.to_s) }
      instantiate(row&.attributes)
    end

    def count_for_login(uid:, provider:)
      read { |db| IdentityQueries::CountForLogin.call(db, uid:, provider:) }
    end

    def first_for_user(user_id)
      return unless user_id

      row = read { |db| IdentityQueries::FirstForUser.call(db, user_id:) }
      instantiate(row&.attributes)
    end

    def provider_linked?(user_id:, provider:)
      return false unless user_id

      !!read { |db| IdentityQueries::ProviderLinked.call(db, user_id:, provider:) }
    end

    def find_for_omniauth(auth)
      lookup(uid: auth.uid, provider: auth.provider) || create!(uid: auth.uid, provider: auth.provider)
    end

    def create!(attributes = nil)
      record = new(attributes)
      record.save!
      record
    end
  end

  validates :uid, presence: true
  validates :provider, presence: true
  validate :validate_uniqueness

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    attributes.each { |k, v| self[k] = v if COLUMN_NAMES.include?(k) }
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
  def current_attributes = COLUMN_NAMES.index_with { |n| self[n] }
  def attributes = current_attributes
  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) { |(k, v), out| out[k] = [baseline[k], v] unless baseline[k] == v }
  end
  def changed? = changes.any?
  def will_save_change_to_uid? = changes.key?('uid')
  def will_save_change_to_provider? = changes.key?('provider')
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def new_record? = @new_record

  def ==(other)
    return true if equal?(other)

    other.instance_of?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [self.class, id].hash
  end
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false
  def has_changes_to_save? = changed?

  def validate_uniqueness
    return if uid.blank? || provider.blank?

    exists = if persisted?
               self.class.read { |db| IdentityQueries::ExistsUidProviderExcept.call(db, uid:, provider:, id:) }
             else
               self.class.lookup(uid:, provider:)
             end
    errors.add(:uid, :taken) if exists
  end

  def save(**options)
    persist_assigned_association(:user, :user_id)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys
      row = self.class.write do |db|
        id.present? ? IdentityQueries::InsertWithId.call(db, **binds) : IdentityQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| IdentityQueries::UpdateAll.call(db, **attributes.symbolize_keys.except(:created_at)) }
      self.updated_at = row&.updated_at || updated_at
    end
    @original_attributes = current_attributes
    true
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update(attrs = {})
    assign_attributes(attrs)
    save
  end

  def update!(attrs = {})
    assign_attributes(attrs)
    save!
  end

  def link_user!(record)
    raise ArgumentError, 'identity and user must be persisted' unless persisted? && record.persisted?

    row = self.class.write { |db| IdentityQueries::LinkUnassigned.call(db, id: id, user_id: record.id, updated_at: Time.current.floor(6)) }
    unless row
      errors.add(:user, :taken)
      raise Mastodon::Persistence::RecordInvalid, self
    end

    self.user = record
    self.updated_at = row.updated_at
    @original_attributes = current_attributes
  end

  def user
    assigned_association(:user) || (User.find_by(id: user_id) if user_id)
  end

  def user=(record)
    remember_association(:user, record)
    self.user_id = record&.id
  end

  def destroy
    self.class.write { |db| IdentityQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
end
