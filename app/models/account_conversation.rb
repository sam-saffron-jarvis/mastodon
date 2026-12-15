# frozen_string_literal: true

# == Schema Information
#
# Table name: account_conversations
#
#  id                      :bigint(8)        not null, primary key
#  lock_version            :integer          default(0), not null
#  participant_account_ids :bigint(8)        default([]), not null, is an Array
#  status_ids              :bigint(8)        default([]), not null, is an Array
#  unread                  :boolean          default(FALSE), not null
#  account_id              :bigint(8)        not null
#  conversation_id         :bigint(8)        not null
#  last_status_id          :bigint(8)
#
class AccountConversation
  include StatusGraph::Record
  include Redisable

  I = ActiveModel::Type::Integer.new(limit: 8)
  IA = StatusGraph::Record::IntegerArrayType.new
  B = ActiveModel::Type::Boolean.new

  attribute :id, I
  attribute :lock_version, ActiveModel::Type::Integer.new, default: 0
  attribute :participant_account_ids, IA, default: []
  attribute :status_ids, IA, default: []
  attribute :unread, B, default: false
  attribute :account_id, I
  attribute :conversation_id, I
  attribute :last_status_id, I

  before_validation :set_last_status
  validate :validate_uniqueness

  attr_writer :participant_accounts

  def participant_account_ids=(value)
    self[:participant_account_ids] = Array(value).map(&:to_i).sort
    @participant_accounts = nil
  end

  def participant_accounts
    @participant_accounts ||= begin
      participants = Account.read { |db| HomeStatusPage.load_authors(db, participant_account_ids) }
      participant_account_ids.filter_map { |id| participants[id] }
    end
    @participant_accounts.presence || [account].compact
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  def preload_account(record)
    @account = record
    self
  end

  def conversation
    return @conversation if defined?(@conversation)

    @conversation = conversation_id && Conversation.find_by(id: conversation_id)
  end

  def conversation=(record)
    @conversation = record
    self.conversation_id = record&.id
  end

  def preload_conversation(record)
    @conversation = record
    self
  end

  def last_status
    return @last_status if defined?(@last_status)

    @last_status = last_status_id && Status.find_by(id: last_status_id)
  end

  def last_status=(record)
    @last_status = record
    self.last_status_id = record&.id
  end

  def preload_last_status(record)
    @last_status = record
    self
  end

  class Collection
    include Enumerable

    def initialize(account_id)
      @account_id = account_id
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      @to_a ||= AccountConversation.read do |db|
        AccountConversations::Queries::AccountConversationsForAccount.call(db, account_id: @account_id)
          .map { |row| AccountConversation.instantiate(row.to_h) }
      end
    end
    alias to_ary to_a

    def empty? = to_a.empty?
    def size = to_a.size
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def [](index) = to_a[index]

    def find(id)
      AccountConversation.find_owned!(@account_id, id)
    end
  end

  class << self
    def count
      read { |db| AccountConversations::Queries::CountAccountConversations.call(db) }
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:id]
        ids = Array(attrs[:id]).map { |id| id.respond_to?(:id) ? id.id : id }
        return ids.filter_map do |id|
          cast = cast_id(id)
          row = cast && read { |db| AccountConversations::Queries::FindAccountConversation.call(db, id: cast) }
          row && instantiate(row.to_h.stringify_keys)
        end
      end
      account_id = attrs[:account]&.id || attrs[:account_id]
      raise ArgumentError, "Unsupported AccountConversation condition: #{attributes.inspect}" unless attrs.keys.all? { |key| %i(account account_id).include?(key) } && account_id

      Collection.new(account_id)
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| AccountConversations::Queries::FindAccountConversation.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountConversation with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.key?(:account) && attrs.key?(:conversation_id) && attrs.key?(:participant_account_ids)
        account_id = attrs[:account]&.id || attrs[:account_id]
        row = read do |db|
          AccountConversations::Queries::AccountConversationMatching.call(
            db, account_id: account_id, conversation_id: attrs[:conversation_id],
            participant_account_ids: Array(attrs[:participant_account_ids]).map(&:to_i).sort
          )
        end
        return row && instantiate(row.to_h.stringify_keys)
      end
      super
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

    def find_or_initialize_by(attributes = nil, **kwargs)
      attrs = (attributes || {}).to_h.merge(kwargs)
      find_by(attrs.slice(:account, :account_id, :conversation_id, :participant_account_ids)) || new(attrs)
    end

    def find_owned!(account_id, id)
      cast = cast_id(id)
      row = cast && read { |db| AccountConversations::Queries::FindAccountConversationForAccount.call(db, id: cast, account_id:) }
      return instantiate(row.to_h) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountConversation with 'id'=#{id.inspect}"
    end

    def owned_page(account, limit:, max_id: nil, min_id: nil, since_id: nil)
      max_id = max_id.presence&.to_i
      min_id = min_id.presence&.to_i
      since_id = since_id.presence&.to_i if min_id.nil?
      lower_id = min_id || since_id
      range = StatusGraph::Record::ID_RANGE
      return [] if limit.zero? || (max_id && max_id < range.begin) || (lower_id && lower_id > range.end)

      upper = max_id if max_id && range.cover?(max_id)
      lower = lower_id if lower_id && range.cover?(lower_id)
      rows = read do |db|
        if min_id
          AccountConversations::Queries::AccountConversationsByMinId.call(db, account_id: account.id, limit:, min_id: lower, max_id: upper)
        else
          AccountConversations::Queries::AccountConversationsByMaxId.call(db, account_id: account.id, limit:, max_id: upper, since_id: lower)
        end
      end
      rows.reverse! if min_id
      rows.map { |row| instantiate(row.to_h).preload_account(account) }
    end

    def remove_with_participant(account_id, participant_id)
      after_id = 0
      loop do
        rows = read { |db| AccountConversations::Queries::ParticipantBatch.call(db, account_id:, participant_id:, after_id:) }
        break if rows.empty?

        rows.each { |row| instantiate(row.to_h).destroy! }
        after_id = rows.last.id
      end
    end

    def add_status(recipient, status)
      conversation = find_or_initialize_by(account: recipient, conversation_id: status.conversation_id,
                                          participant_account_ids: participants_from_status(recipient, status))
      return conversation if conversation.status_ids.include?(status.id)

      conversation.status_ids = conversation.status_ids + [status.id]
      conversation.unread = status.account_id != recipient.id
      conversation.save
      conversation
    rescue Mastodon::Persistence::StaleObjectError
      retry
    end

    def remove_status(recipient, status)
      conversation = find_by(account: recipient, conversation_id: status.conversation_id,
                             participant_account_ids: participants_from_status(recipient, status))
      return if conversation.nil?

      conversation.status_ids = conversation.status_ids - [status.id]
      if conversation.status_ids.empty?
        conversation.destroy
      else
        conversation.save
      end
      conversation
    rescue Mastodon::Persistence::StaleObjectError
      retry
    end

    def participants_from_status(recipient, status)
      ((status.active_mentions.map(&:account_id) + [status.account_id]).uniq - [recipient.id]).sort
    end
  end

  def save(**options)
    validate = options.fetch(:validate, true)
    self.lock_version ||= 0
    self.status_ids ||= []
    self.participant_account_ids ||= []
    self.unread = false if self[:unread].nil?
    return false if validate && !valid?

    persist_belongs_to_records!([@account, @conversation, @last_status])
    self.account_id = @account.id if @account&.id
    self.conversation_id = @conversation.id if @conversation&.id
    self.last_status_id = @last_status.id if @last_status&.id && !validate
    verify_immutable_attributes! if persisted?

    self.class.write do |db, transaction|
      if new_record? || changed?
        row = persist_conversation(db)
        row.to_h.each { |key, value| public_send(:"#{key}=", value) }
        mark_persisted
      end
      transaction.after_commit { push_to_streaming_api }
    end
    true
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

  def destroy!
    destroy
  end

  def destroy
    if persisted?
      verify_immutable_attributes!
      self.class.write do |db|
        deleted = AccountConversations::Queries::DeleteAccountConversation.call(db, id:, account_id:, lock_version:)
        raise Mastodon::Persistence::StaleObjectError.new(self, 'destroy') unless deleted == 1
      end
    end
    mark_destroyed
    self
  end

  def unread?
    !!self[:unread]
  end

  private

  def persist_conversation(db)
    binds = { account_id:, last_status_id:, lock_version:, participant_account_ids:, status_ids:, unread: unread? }
    return AccountConversations::Queries::InsertAccountConversation.call(db, conversation_id:, **binds) if new_record?

    row = AccountConversations::Queries::UpdateAccountConversation.call(db, id:, **binds)
    row || raise(Mastodon::Persistence::StaleObjectError.new(self, 'update'))
  end

  def verify_immutable_attributes!
    return unless changes.keys.intersect?(%w(id account_id conversation_id lock_version))

    raise Mastodon::Persistence::StaleObjectError.new(self, 'update')
  end

  def set_last_status
    self.status_ids = Array(status_ids).sort
    self.last_status_id = status_ids.last
    remove_instance_variable(:@last_status) if defined?(@last_status) && @last_status&.id != last_status_id
  end

  def validate_uniqueness
    return unless account_id && conversation_id

    row = self.class.read do |db|
      AccountConversations::Queries::AccountConversationMatching.call(
        db, account_id: account_id, conversation_id: conversation_id,
        participant_account_ids: participant_account_ids
      )
    end
    errors.add(:account_id, :taken) if row && row.id != id
  end

  def push_to_streaming_api
    return if destroyed? || !subscribed_to_timeline?

    PushConversationWorker.perform_async(id)
  end

  def subscribed_to_timeline?
    redis.exists?("subscribed:#{streaming_channel}")
  end

  def streaming_channel
    "timeline:direct:#{account_id}"
  end
end
