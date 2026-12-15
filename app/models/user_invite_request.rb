# frozen_string_literal: true

class UserInviteRequest
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes

  TEXT_SIZE_LIMIT = 420
  COLUMN_NAMES = %w(id text created_at updated_at user_id).freeze

  attribute :id, :integer, limit: 8
  attribute :text, :string
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :user_id, :integer, limit: 8

  class << self
    def table_name = 'user_invite_requests'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'UserInviteRequest')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def for_user(user_id)
      return unless user_id

      row = read { |db| UserInviteRequestQueries::FindByUserId.call(db, user_id:) }
      instantiate(row&.attributes)
    end

    def delete_for_user(user_id)
      write { |db| UserInviteRequestQueries::DeleteByUser.call(db, user_id:) }
    end

    def create!(attributes = nil)
      record = new(attributes)
      record.save!
      record
    end

    def record_for_registration!(db, user_id:, text:)
      record = new(user_id:, text:)
      raise Mastodon::Persistence::RecordInvalid, record unless record.valid?

      record.send(:insert_record, db)
      record
    end
  end

  validates :text, presence: true, length: { maximum: TEXT_SIZE_LIMIT }

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @user = nil
    super()
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    attributes.each { |key, value| self[key] = value if COLUMN_NAMES.include?(key) }
    self
  end
  private :init_from_row

  def [](attribute) = @attributes.fetch_value(attribute.to_s)
  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end

  def current_attributes = COLUMN_NAMES.index_with { |name| self[name] }
  def attributes = current_attributes
  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def new_record? = @new_record
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false

  def user
    @user || (User.find_by(id: user_id) if user_id)
  end

  def user=(record)
    @user = record
    self.user_id = record&.id
  end

  def save(**options)
    raise ArgumentError, 'Registration reasons are written only on creation' unless new_record?
    return false unless options[:validate] == false || valid?(:create)

    self.class.write { |db| insert_record(db) }
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def reload
    return self if new_record?

    row = self.class.read { |db| UserInviteRequestQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find UserInviteRequest with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    self
  end

  def destroy
    return false if @destroyed

    self.class.write { |db| UserInviteRequestQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  alias destroy! destroy

  def ==(other) = other.instance_of?(self.class) && id.present? && other.id == id
  alias eql? ==
  def hash = id.nil? ? object_id.hash : [self.class, id].hash

  private

  def insert_record(db)
    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= Time.current.floor(6)
    binds = { text: text, created_at: created_at, updated_at: updated_at, user_id: user_id }
    row = if id.present?
            UserInviteRequestQueries::InsertWithId.call(db, **binds.merge(id: id))
          else
            UserInviteRequestQueries::Insert.call(db, **binds)
          end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @new_record = false
    @destroyed = false
    true
  end
end

class UserInviteRequest
  def self.reflect_on_association(name)
    return nil unless name.to_sym == :user

    User::AssociationReflection.new(
      name: :user,
      macro: :belongs_to,
      options: { class_name: 'User', inverse_of: :invite_request, active_record: self }
    )
  end
end
