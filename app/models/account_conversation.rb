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
    @participant_accounts ||= participant_account_ids.filter_map { |id| Account.find_by(id: id) }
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

    def initialize(account_id, participant_account_id: nil, rows: nil)
      @account_id = account_id
      @participant_account_id = participant_account_id
      @rows = rows
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      @to_a ||= if @rows
                  @rows
                else
                  rows = AccountConversation.read do |db|
                    StatusGraphQueries::AccountConversationsForAccount.call(db, account_id: @account_id)
                  end
                  rows.map { |row| AccountConversation.instantiate(row.to_h.stringify_keys) }
                end
      @participant_account_id ? @to_a.select { |row| row.participant_account_ids.include?(@participant_account_id) } : @to_a
    end
    alias to_ary to_a

    def empty? = to_a.empty?
    def size = to_a.size
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def [](index) = to_a[index]

    def find(id)
      cast = AccountConversation.cast_id(id)
      row = cast && AccountConversation.read do |db|
        StatusGraphQueries::FindAccountConversationForAccount.call(db, id: cast, account_id: @account_id)
      end
      return AccountConversation.instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountConversation with 'id'=#{id.inspect}"
    end

    def where(condition = nil, *args)
      if condition.nil?
        self
      elsif condition.is_a?(String) && condition.strip == '? = ANY(participant_account_ids)' && args.size == 1
        Collection.new(@account_id, participant_account_id: args.first.to_i)
      else
        raise ArgumentError, "Unsupported AccountConversation condition: #{condition.inspect}"
      end
    end

    def to_a_paginated_by_id(limit, options = {})
      opts = (options || {}).to_h.symbolize_keys
      rows = if opts[:min_id].present?
               AccountConversation.read do |db|
                 StatusGraphQueries::AccountConversationsByMinId.call(
                   db, account_id: @account_id, limit: limit,
                   min_id: opts[:min_id].to_i, max_id: opts[:max_id].presence&.to_i
                 )
               end.map { |row| AccountConversation.instantiate(row.to_h.stringify_keys) }.reverse
             else
               AccountConversation.read do |db|
                 StatusGraphQueries::AccountConversationsByMaxId.call(
                   db, account_id: @account_id, limit: limit,
                   max_id: opts[:max_id].presence&.to_i, since_id: opts[:since_id].presence&.to_i
                 )
               end.map { |row| AccountConversation.instantiate(row.to_h.stringify_keys) }
             end
      rows = rows.select { |row| row.participant_account_ids.include?(@participant_account_id) } if @participant_account_id
      AccountConversation.preload_participants(rows)
    end

    def in_batches(of: 1000, &block)
      return BatchEnumerator.new(self, of) unless block

      to_a.each_slice(of) { |batch| yield Collection.new(@account_id, rows: batch) }
    end

    class BatchEnumerator
      def initialize(collection, size)
        @collection = collection
        @size = size
      end

      def each
        return enum_for(:each) unless block_given?

        @collection.to_a.each_slice(@size) { |batch| yield AccountConversation::Collection.new(@collection.instance_variable_get(:@account_id), rows: batch) }
      end

      def destroy_all
        @collection.to_a.each(&:destroy)
        []
      end
      alias delete_all destroy_all
    end
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountAccountConversations.call(db) }
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:id]
        ids = Array(attrs[:id]).map { |id| id.respond_to?(:id) ? id.id : id }
        return ids.filter_map do |id|
          cast = cast_id(id)
          row = cast && read { |db| StatusGraphQueries::FindAccountConversation.call(db, id: cast) }
          row && instantiate(row.to_h.stringify_keys)
        end
      end
      account_id = attrs[:account]&.id || attrs[:account_id]
      raise ArgumentError, "Unsupported AccountConversation condition: #{attributes.inspect}" unless attrs.keys.all? { |key| %i(account account_id).include?(key) } && account_id

      Collection.new(account_id)
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindAccountConversation.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountConversation with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.key?(:account) && attrs.key?(:conversation_id) && attrs.key?(:participant_account_ids)
        account_id = attrs[:account]&.id || attrs[:account_id]
        row = read do |db|
          StatusGraphQueries::AccountConversationMatching.call(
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

    def to_a_paginated_by_id(limit, options = {})
      array = if options[:min_id]
                paginate_by_min_id(limit, options[:min_id], options[:max_id]).reverse
              else
                paginate_by_max_id(limit, options[:max_id], options[:since_id])
              end
      preload_participants(array)
    end

    def paginate_by_max_id(limit, max_id = nil, since_id = nil)
      rows = read do |db|
        StatusGraphQueries::AccountConversationsByMaxId.call(
          db, account_id: CurrentAccountContext.id, limit: limit,
          max_id: max_id.presence&.to_i, since_id: since_id.presence&.to_i
        )
      end
      rows.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def paginate_by_min_id(limit, min_id = nil, max_id = nil)
      rows = read do |db|
        StatusGraphQueries::AccountConversationsByMinId.call(
          db, account_id: CurrentAccountContext.id, limit: limit,
          min_id: min_id.presence&.to_i, max_id: max_id.presence&.to_i
        )
      end
      rows.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def preload_participants(array)
      ids = array.flat_map(&:participant_account_ids).uniq
      accounts_by_id = ids.to_h { |id| [id, Account.find_by(id: id)] }.compact
      array.each do |conversation|
        conversation.participant_accounts = conversation.participant_account_ids.filter_map { |id| accounts_by_id[id] }
      end
      array
    end

    def add_status(recipient, status)
      conversation = find_or_initialize_by(account: recipient, conversation_id: status.conversation_id,
                                          participant_account_ids: participants_from_status(recipient, status))
      return conversation if conversation.status_ids.include?(status.id)

      conversation.status_ids = conversation.status_ids + [status.id]
      conversation.unread = status.account_id != recipient.id
      conversation.save
      conversation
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
    self.last_status_id = @last_status.id if @last_status&.id
    binds = {
      account_id: account_id, conversation_id: conversation_id, last_status_id: last_status_id,
      lock_version: lock_version || 0, participant_account_ids: participant_account_ids,
      status_ids: status_ids, unread: unread? || false,
    }
    row = if new_record?
            self.class.write { |db| StatusGraphQueries::InsertAccountConversation.call(db, **binds) }
          else
            self.class.write { |db| StatusGraphQueries::UpdateAccountConversation.call(db, id: id, **binds.except(:account_id, :conversation_id)) }
          end
    row&.to_h&.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    mark_persisted
    push_to_streaming_api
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
    self.class.write { |db| StatusGraphQueries::DeleteAccountConversation.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  private

  def set_last_status
    self.status_ids = Array(status_ids).sort
    self.last_status_id = status_ids.last
  end

  def validate_uniqueness
    return unless account_id && conversation_id

    row = self.class.read do |db|
      StatusGraphQueries::AccountConversationMatching.call(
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

  module CurrentAccountContext
    def self.id = Thread.current[:account_conversation_account_id]
  end

  def unread?
    !!self[:unread]
  end

end
