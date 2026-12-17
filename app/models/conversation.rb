# frozen_string_literal: true

# == Schema Information
#
# Table name: conversations
#
#  id                :bigint(8)        not null, primary key
#  uri               :string
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  parent_account_id :bigint(8)
#  parent_status_id  :bigint(8)
#
class Conversation
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :uri, ActiveModel::Type::String.new
  attribute :parent_account_id, I
  attribute :parent_status_id, I
  attribute :created_at, T
  attribute :updated_at, T

  validate :validate_uri_uniqueness
  before_validation :set_parent_account, on: :create

  def parent_status
    return @parent_status if defined?(@parent_status) && matches_foreign_key?(@parent_status, :parent_status_id)

    @parent_status = parent_status_id && Status.find_by(id: parent_status_id)
  end

  def parent_status=(record)
    @parent_status = record
    self.parent_status_id = record&.id
  end

  def preload_parent_status(record)
    @parent_status = record
    self
  end

  def parent_account
    return @parent_account if defined?(@parent_account) && matches_foreign_key?(@parent_account, :parent_account_id)

    @parent_account = parent_account_id && Account.find_by(id: parent_account_id)
  end

  def parent_account=(record)
    @parent_account = record
    self.parent_account_id = record&.id
  end

  # Part of the post insert, not a separate transaction or savepoint.
  def set_root!(db, status)
    return if parent_status_id

    row = StatusGraphQueries::SetConversationRoot.call(db, id:, parent_status_id: status.id, parent_account_id: status.account_id)
    return unless row

    assign_attributes(row.to_h)
    preload_parent_status(status)
    mark_persisted
  end

  def to_param
    "#{parent_account_id}-#{parent_status_id}" unless parent_account_id.nil? || parent_status_id.nil?
  end

  def local?
    uri.nil?
  end

  def uri?
    self[:uri].present?
  end

  def object_type
    :conversation
  end

  class << self
    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindConversation.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Conversation with 'id'=#{id.inspect}"
    end

    def for_parent(account_id, id)
      id = cast_id(id)
      account_id = cast_id(account_id)
      return unless id && account_id

      row = read { |db| StatusGraphQueries::ConversationByParentAccountAndId.call(db, id:, parent_account_id: account_id) }
      instantiate(row.to_h) if row
    end

    def find_or_create_by_uri!(uri)
      existing = read { |db| StatusGraphQueries::ConversationByUri.call(db, uri:) }
      return instantiate(existing.to_h) if existing

      write do |db|
        row = StatusGraphQueries::InsertConversationForUri.call(db, uri: uri) || StatusGraphQueries::ConversationByUri.call(db, uri: uri)
        raise Mastodon::Persistence::RecordNotFound, 'Conversation disappeared during creation' unless row

        instantiate(row.to_h)
      end
    end

    def count
      read { |db| StatusGraphQueries::CountConversations.call(db) }
    end
  end

  def valid?(context = nil)
    super(context || (new_record? ? :create : :update))
  end

  def save!(db: nil)
    raise ArgumentError, 'expected a new conversation' unless new_record?
    raise Mastodon::Persistence::RecordInvalid, self unless valid?

    persist_belongs_to_records!([@parent_account, @parent_status])
    now = Time.now.utc.floor(6)
    row = if db
            insert_row(db, now)
          else
            self.class.write { |connection| insert_row(connection, now) }
          end
    assign_attributes(row.to_h)
    mark_persisted
    true
  end

  private

  def insert_row(db, now)
    StatusGraphQueries::InsertConversation.call(db, parent_account_id: @parent_account&.id || parent_account_id,
                                               parent_status_id: @parent_status&.id || parent_status_id,
                                               uri:, created_at: created_at&.floor(6) || now, updated_at: now)
  end

  def reset_association_caches_for_reload
    remove_instance_variable(:@parent_status) if defined?(@parent_status)
    remove_instance_variable(:@parent_account) if defined?(@parent_account)
  end

  def set_parent_account
    self.parent_account = parent_status.account if parent_status.present? && parent_account_id.nil?
  end

  def validate_uri_uniqueness
    return if uri.blank?

    row = self.class.read { |db| StatusGraphQueries::ConversationByUri.call(db, uri: uri) }
    errors.add(:uri, :taken) if row && row.id != id
  end
end
