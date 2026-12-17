# frozen_string_literal: true

class UserInviteRequest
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
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'UserInviteRequest')
    def ignored_columns = []

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      new(attrs.stringify_keys.slice(*COLUMN_NAMES))
    end

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def for_user(user_id)
      return unless user_id

      row = read { |db| UserInviteRequestQueries::FindByUserId.call(db, user_id:) }
      instantiate(row&.attributes)
    end

    # The only write: user registration stores its request alongside the user
    # in the caller's transaction.
    def record_for_registration!(db, user_id:, text:)
      record = new(user_id:, text:)
      raise Mastodon::Persistence::RecordInvalid, record unless record.valid?

      now = Time.current.floor(6)
      row = UserInviteRequestQueries::Insert.call(db, text: record.text, created_at: now, updated_at: now, user_id:)
      record.id = row.id
      record.created_at = row.created_at
      record.updated_at = row.updated_at
      record
    end
  end

  validates :text, presence: true, length: { maximum: TEXT_SIZE_LIMIT }

  def user
    @user || (User.find_by(id: user_id) if user_id)
  end

  def user=(record)
    @user = record
    self.user_id = record&.id
  end

  def new_record? = id.nil?
  def persisted? = id.present?
end
