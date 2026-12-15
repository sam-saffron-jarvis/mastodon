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

  attr_writer :native_root_insert

  def native_root_insert? = @native_root_insert == true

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

  def preload_parent_account(record)
    @parent_account = record
    self
  end

  def statuses
    Status::Collection.new do
      next [] unless persisted?

      Status.read { |db| StatusGraphQueries::StatusesForConversation.call(db, conversation_id: id) }
        .map { |row| Status.instantiate(row.to_h).preload_conversation(self) }
    end
  end

  def set_root!(status)
    row = self.class.write do |db|
      StatusGraphQueries::SetConversationRoot.call(db, id: id, parent_status_id: status.id, parent_account_id: status.account_id)
    end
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

  def link_native_root!(status)
    @native_root_link = true
    update!(parent_status: status, parent_account: status.account)
  ensure
    @native_root_link = @native_root_insert = false
  end

  class << self
    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindConversation.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Conversation with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      case attrs.keys.sort
      when [:uri]
        row = read { |db| StatusGraphQueries::ConversationByUri.call(db, uri: attrs[:uri]) }
      when [:parent_status_id]
        row = read { |db| StatusGraphQueries::ConversationByParentStatus.call(db, parent_status_id: attrs[:parent_status_id]) }
      when %i(id parent_account_id)
        id = cast_id(attrs[:id])
        account_id = cast_id(attrs[:parent_account_id])
        return unless id && account_id

        row = read do |db|
          StatusGraphQueries::ConversationByParentAccountAndId.call(db, id: id, parent_account_id: account_id)
        end
      else
        return super
      end
      row && instantiate(row.to_h.stringify_keys)
    end

    def local
      Status::Collection.new { read { |db| StatusGraphQueries::LocalConversations.call(db) }.map { |row| instantiate(row.to_h) } }
    end

    def where(attributes)
      attrs = attributes.to_h.symbolize_keys
      case attrs.keys
      when [:id]
        ids = Array(attrs[:id]).filter_map { |id| cast_id(id) }
        query = StatusGraphQueries::ConversationsByIds
        binds = { ids: ids }
      when [:uri]
        return local if attrs[:uri].nil?

        query = StatusGraphQueries::ConversationsByUri
        binds = attrs
      else
        raise ArgumentError, "Unsupported Conversation condition: #{attributes.inspect}"
      end
      Status::Collection.new { read { |db| query.call(db, **binds) }.map { |row| instantiate(row.to_h) } }
    end

    def find_or_create_by_uri!(uri)
      find_by(uri: uri) || write do |db|
        row = StatusGraphQueries::InsertConversationForUri.call(db, uri: uri) || StatusGraphQueries::ConversationByUri.call(db, uri: uri)
        raise Mastodon::Persistence::RecordNotFound, 'Conversation disappeared during creation' unless row

        instantiate(row.to_h)
      end
    end

    def delete(id)
      find_one(id).destroy
    end

    def count
      read { |db| StatusGraphQueries::CountConversations.call(db) }
    end

    def create(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save!
      record
    end
  end

  def valid?(context = nil)
    super(context || (new_record? ? :create : :update))
  end

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    return false if validate && !valid?

    persist_belongs_to_records!([@parent_account, @parent_status])
    self.parent_account_id = @parent_account.id if @parent_account&.id
    self.parent_status_id = @parent_status.id if @parent_status&.id
    binds = { parent_account_id: parent_account&.id || parent_account_id,
              parent_status_id: parent_status&.id || parent_status_id,
              uri: uri, created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6) }
    row = if new_record?
            self.class.write { |db| StatusGraphQueries::InsertConversation.call(db, **binds) }
          else
            self.class.write { |db| StatusGraphQueries::UpdateConversation.call(db, id: id, **binds.except(:created_at)) }
          end
    return false unless row

    assign_attributes(row.to_h)
    mark_persisted
    true
  rescue PG::Error => e
    translated = StatusGraph::Record::PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
    raise translated, "#{e.class}: #{e.message}" if translated

    raise
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def update(attributes)
    assign_attributes(attributes)
    save
  end

  def update!(attributes)
    assign_attributes(attributes)
    save!
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeleteConversation.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  private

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
