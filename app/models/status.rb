# frozen_string_literal: true

# == Schema Information
#
# Table name: statuses
#
#  id                           :bigint(8)        not null, primary key
#  deleted_at                   :datetime
#  edited_at                    :datetime
#  fetched_replies_at           :datetime
#  language                     :string
#  local                        :boolean
#  ordered_media_attachment_ids :bigint(8)        is an Array
#  quote_approval_policy        :integer          default(0), not null
#  reply                        :boolean          default(FALSE), not null
#  sensitive                    :boolean          default(FALSE), not null
#  spoiler_text                 :text             default(""), not null
#  text                         :text             default(""), not null
#  trendable                    :boolean
#  uri                          :string
#  url                          :string
#  visibility                   :integer          default("public"), not null
#  created_at                   :datetime         not null
#  updated_at                   :datetime         not null
#  account_id                   :bigint(8)        not null
#  application_id               :bigint(8)
#  conversation_id              :bigint(8)
#  in_reply_to_account_id       :bigint(8)
#  in_reply_to_id               :bigint(8)
#  poll_id                      :bigint(8)
#  reblog_of_id                 :bigint(8)
#

# The real Status value class. Every row is read and written through the named
# statements in StatusGraphQueries; graph members are plain values hydrated
# with #preload_* setters or resolved with explicit queries.
class Status
  include StatusGraph::Record
  include Redisable
  include Status::FaspConcern
  include Status::FetchRepliesConcern
  include Status::SearchConcern
  include Status::SnapshotConcern
  include Status::ThreadingConcern
  include Quotes::Posting

  VISIBILITIES = %w(public unlisted private direct limited).freeze
  MEDIA_ATTACHMENTS_LIMIT = 4
  REAL_TIME_WINDOW = 6.hours
  MAX_UNTRUSTED_COUNT = 100_000_000

  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new
  I = ActiveModel::Type::Integer.new(limit: 8)
  IA = StatusGraph::Record::IntegerArrayType.new
  J = StatusGraph::Record::JsonType.new

  attribute :id, I
  attribute :account_id, I
  attribute :application_id, I
  attribute :conversation_id, I
  attribute :in_reply_to_account_id, I
  attribute :in_reply_to_id, I
  attribute :poll_id, I
  attribute :reblog_of_id, I
  attribute :created_at, T
  attribute :updated_at, T
  attribute :deleted_at, T
  attribute :edited_at, T
  attribute :fetched_replies_at, T
  attribute :language, ActiveModel::Type::String.new
  attribute :local, B
  attribute :ordered_media_attachment_ids, IA
  attribute :quote_approval_policy, ActiveModel::Type::Integer.new, default: 0
  attribute :reply, B, default: false
  attribute :sensitive, B, default: false
  attribute :spoiler_text, ActiveModel::Type::String.new, default: ''
  attribute :text, ActiveModel::Type::String.new, default: ''
  attribute :trendable, B
  attribute :uri, ActiveModel::Type::String.new
  attribute :url, ActiveModel::Type::String.new
  attribute :visibility, ActiveModel::Type::Integer.new, default: 0
  attribute :rate_limit, ActiveModel::Type::Boolean.new, default: false

  alias_method :visibility_value, :visibility
  alias_method :visibility_value=, :visibility=

  attr_accessor :override_timestamps

  def visibility
    VISIBILITIES[visibility_value] if visibility_value && visibility_value >= 0
  end

  def visibility=(value)
    self.visibility_value = if value.is_a?(String) || value.is_a?(Symbol)
                              VISIBILITIES.index(value.to_s) || -1
                            else
                              value
                            end
  end

  def public_visibility? = visibility == 'public'
  def unlisted_visibility? = visibility == 'unlisted'
  def private_visibility? = visibility == 'private'
  def direct_visibility? = visibility == 'direct'
  def limited_visibility? = visibility == 'limited'
  def distributable? = public_visibility? || unlisted_visibility?
  alias sign? distributable?
  def hidden? = !distributable?

  validate :validate_visibility_value
  validate :validate_uri_uniqueness
  validate :validate_text_presence
  validates_with StatusLengthValidator
  validates_with DisallowedHashtagsValidator
  validate :validate_reblog_uniqueness, if: :reblog?

  before_validation :prepare_contents, if: :local?
  before_validation :set_reblog
  before_validation :set_conversation
  before_validation :set_local
  before_validation :set_visibility, if: -> { visibility_value.nil? }
  before_validation :downgrade_quote_policy, if: -> { local? && !distributable? }

  def initialize(attributes = nil, account: nil, application: nil, thread: nil, reblog: nil, conversation: nil,
                 quote: nil, poll: nil, poll_attributes: nil, media_attachments: nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    poll_attributes = attrs.delete('poll_attributes') if poll_attributes.nil? && attrs.key?('poll_attributes')
    media_attachments = attrs.delete('media_attachments') if media_attachments.nil? && attrs.key?('media_attachments')
    account = attrs.delete('account') if attrs.key?('account') && account.nil?
    application = attrs.delete('application') if attrs.key?('application') && application.nil?
    thread = attrs.delete('thread') if attrs.key?('thread') && thread.nil?
    reblog = attrs.delete('reblog') if attrs.key?('reblog') && reblog.nil?
    conversation = attrs.delete('conversation') if attrs.key?('conversation') && conversation.nil?
    quote = attrs.delete('quote') if attrs.key?('quote') && quote.nil?
    poll = attrs.delete('poll') if attrs.key?('poll') && poll.nil?
    override_timestamps = attrs.delete('override_timestamps') if attrs.key?('override_timestamps')
    @media_attachment_ids = attrs.delete('media_attachment_ids') if attrs.key?('media_attachment_ids')
    attrs['account_id'] ||= account.id if account&.id
    attrs['application_id'] ||= application.id if application&.id
    attrs['in_reply_to_id'] ||= thread.id if thread&.id
    attrs['reblog_of_id'] ||= reblog.id if reblog&.id
    attrs['conversation_id'] ||= conversation.id if conversation&.id
    @account = account if account
    @application = application if application
    @thread = thread if thread
    @reblog = reblog if reblog
    @conversation = conversation if conversation
    @preloadable_poll = poll if poll
    @poll_attributes = poll_attributes if poll_attributes
    preload_media_attachments(media_attachments) if media_attachments
    self.override_timestamps = override_timestamps if override_timestamps
    super(attrs)
    self.quote = quote if quote
    build_poll_from_attributes if @poll_attributes
  end

  def rate_limit?
    !!self[:rate_limit]
  end

  def sensitive?
    !!self[:sensitive]
  end

  def spoiler_text?
    self[:spoiler_text].present?
  end

  def rate_limit=(value)
    self[:rate_limit] = value
  end

  # --- protocol helpers ---

  def reply?
    !in_reply_to_id.nil? || self[:reply]
  end

  def local?
    self[:local] || uri.nil?
  end

  def reblog?
    !reblog_of_id.nil?
  end

  def discarded?
    !deleted_at.nil?
  end

  def kept?
    deleted_at.nil?
  end

  def within_realtime_window?
    created_at.present? && created_at >= REAL_TIME_WINDOW.ago
  end

  def verb
    destroyed? ? :delete : (reblog? ? :share : :post)
  end

  def object_type
    reply? ? :comment : :note
  end

  def proper
    reblog? ? reblog : self
  end

  def content
    proper.text
  end

  def target
    reblog
  end

  def cache_key
    "v3:statuses/#{id}-#{updated_at.utc.iso8601(9)}"
  end

  def to_log_human_identifier
    account&.acct
  end

  def to_log_permalink
    ActivityPub::TagManager.instance.uri_for(self)
  end

  # --- graph accessors (explicit preload setters; lazy reads are named qsql) ---

  def account
    return @account if defined?(@account)

    @account = account_id && ::Account.find_by(id: account_id)
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  def preload_account(record)
    @account = record
    self
  end

  def in_reply_to_account
    return @in_reply_to_account if defined?(@in_reply_to_account)

    @in_reply_to_account = in_reply_to_account_id && ::Account.find_by(id: in_reply_to_account_id)
  end

  def preload_in_reply_to_account(record)
    @in_reply_to_account = record
    self
  end

  def application
    return @application if defined?(@application)

    @application = application_id && Doorkeeper::Application.find_by(id: application_id)
  end

  def application=(record)
    @application = record
    self.application_id = record&.id
  end

  def preload_application(record)
    @application = record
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

  def thread
    return @thread if defined?(@thread)

    @thread = in_reply_to_id && Status.find_by(id: in_reply_to_id)
  end

  def thread=(record)
    @thread = record
    self.in_reply_to_id = record&.id
  end

  def preload_thread(record)
    @thread = record
    self
  end

  def reblog
    return @reblog if defined?(@reblog)

    @reblog = reblog_of_id && Status.find_by(id: reblog_of_id)
  end

  def reblog=(record)
    @reblog = record
    self.reblog_of_id = record&.id
  end

  def preload_reblog(record)
    @reblog = record
    self
  end

  def preloadable_poll
    return @preloadable_poll if defined?(@preloadable_poll)

    @preloadable_poll = poll_id && Poll.find_by(id: poll_id)
  end

  def preload_poll(value)
    @preloadable_poll = value
    remove_instance_variable(:@owned_poll) if defined?(@owned_poll)
    self
  end
  alias preload_preloadable_poll preload_poll

  def poll_loaded?
    defined?(@preloadable_poll) ? true : false
  end

  def poll
    return preloadable_poll if new_record? || !id
    return @owned_poll if defined?(@owned_poll)

    candidate = preloadable_poll if poll_id || poll_loaded?
    @owned_poll = candidate&.status_id == id ? candidate : Poll.find_by(status_id: id)
    @owned_poll&.preload_status(self)
  end

  def poll=(record)
    preload_poll(record)
    self.poll_id = record&.id
  end
  alias preloadable_poll= poll=

  def poll_attributes=(attributes)
    @poll_attributes = attributes
    build_poll_from_attributes if attributes.present?
  end

  def status_stat
    return @status_stat if defined?(@status_stat) && @status_stat

    @status_stat = id ? StatusStat.find_by(status_id: id) : nil
    unless @status_stat
      @status_stat = StatusStat.new(status_id: id)
      @status_stat.preload_status(self)
    end
    @status_stat
  end

  def preload_status_stat(stat)
    @status_stat = stat
    self
  end

  def create_status_stat!(attributes = {})
    StatusStat.create!(attributes, status: self)
  end

  def update_remote_counts!(likes:, shares:)
    max = StatusStat::MAX_UNTRUSTED_COUNT
    likes = StatusStat::I.cast(likes)&.clamp(0, max)
    shares = StatusStat::I.cast(shares)&.clamp(0, max)
    return if likes.nil? && shares.nil?

    row = self.class.write do |db|
      StatusGraphQueries::SetRemoteStatusCounts.call(db, status_id: id, likes: likes, shares: shares)
    end
    preload_status_stat(StatusStat.instantiate(row.to_h).preload_status(self))
  end

  def reset_status_stat
    @status_stat = nil
  end

  class AssociationList < Array
    attr_reader :owner

    def initialize(owner, records = nil)
      @owner = owner
      super(records || read_records)
    end

    def reload
      replace(read_records)
    end

    def pluck(*columns)
      map { |record| columns.size == 1 ? record.public_send(columns.first) : columns.map { |column| record.public_send(column) } }
    end

    private

    def read_records
      return [] unless owner.persisted?

      rows = Status.read { |db| self.class::QUERY.call(db, status_id: owner.id) }
      rows.map do |row|
        record = self.class::MODEL.instantiate(row.to_h)
        record.preload_status(owner) if record.respond_to?(:preload_status)
        record
      end
    end
  end

  class MentionList < AssociationList
    QUERY = StatusGraphQueries::MentionsForStatus
    MODEL = Mention

    def build(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      account = attrs.delete(:account)
      attrs[:account_id] ||= account.id if account&.id
      attrs[:status_id] ||= owner.id if owner&.id
      mention = Mention.new(attrs)
      mention.preload_account(account) if account
      mention.preload_status(owner)
      push(mention)
      mention
    end

    def create(attributes = {})
      mention = build(attributes)
      mention.save
      mention
    end

    def create!(attributes = {})
      mention = build(attributes)
      mention.save!
      mention
    end

    def <<(mention)
      return self if include?(mention)

      mention.status = owner
      mention.save! if owner.persisted?
      super
    end

    def sole
      raise Mastodon::Persistence::RecordNotFound, 'Expected one record, found none' if empty?
      raise Mastodon::Persistence::RecordNotUnique, 'Expected one record, found many' if size > 1

      first
    end
  end

  class ActiveMentionList < AssociationList
    QUERY = StatusGraphQueries::ActiveMentionsForStatus
    MODEL = Mention
  end

  def mentions
    @mentions ||= MentionList.new(self)
  end

  def preload_mentions(records)
    @mentions = MentionList.new(self, records || [])
    self
  end

  def mentions=(records)
    records = Array(records).uniq
    if persisted?
      self.class.write do
        (MentionList.new(self) - records).each(&:destroy)
        records.each { |mention| persist_mention!(mention) }
      end
    end
    preload_mentions(records)
    preload_active_mentions(@mentions.reject(&:silent?))
    self
  end

  def build_mention(account:, silent: false)
    mention = mentions.build(account: account, silent: silent)
    preload_active_mentions(mentions.reject(&:silent?))
    mention
  end

  def active_mentions
    @active_mentions ||= ActiveMentionList.new(self)
  end

  def reset_mentions
    remove_instance_variable(:@mentions) if defined?(@mentions)
    reset_active_mentions
  end

  def reset_active_mentions
    @active_mentions = nil
    self
  end

  def preload_active_mentions(records)
    @active_mentions = ActiveMentionList.new(self, records || [])
    self
  end

  class MediaList < AssociationList
    QUERY = StatusGraphQueries::MediaForStatus
    MODEL = MediaAttachment

    def ordered
      OrderedMediaList.new(owner, sort_by { |record| record.id || 0 })
    end

    def build(attributes = {})
      media = MediaAttachment.new(attributes, status: @owner)
      push(media) unless include?(media)
      yield media if block_given?
      media
    end

    def <<(media)
      super(media)
      @owner.persist_added_media(media)
      self
    end
  end

  class OrderedMediaList < MediaList
    private

    def read_records
      super.sort_by(&:id)
    end
  end

  def media_attachments
    return @media_attachments if defined?(@media_attachments)

    @media_attachments = MediaList.new(self)
  end

  def preload_draft_media_attachment(media)
    attachments = media_attachments
    attachments.push(media) unless attachments.include?(media)
  end

  def preload_media_attachments(records)
    @media_attachments = MediaList.new(self, records || [])
    self
  end

  def media_attachments=(records)
    preload_media_attachments(records)
  end

  def persist_added_media(media)
    return unless media&.id

    media.status_id = id if id
    media.preload_status(self) if media.respond_to?(:preload_status)
    return unless persisted?

    MediaAttachment.attach_to_status([media.id], id)
  end

  def media_attachments_loaded?
    defined?(@media_attachments) ? true : false
  end

  class TagList < AssociationList
    QUERY = StatusGraphQueries::TagsForStatus
    MODEL = Tag

    def <<(*tags)
      tags.flatten.each do |tag|
        next if include?(tag)

        @owner.persist_added_tag(tag)
        super(tag)
      end
      self
    end
  end

  def persist_added_tag(tag)
    return unless persisted?

    self.class.write do |db|
      tag.save! if tag.new_record?
      StatusGraphQueries::AddStatusTag.call(db, status_id: id, tag_id: tag.id)
    end
  end

  def tags
    return @tags if defined?(@tags)

    @tags = TagList.new(self)
  end

  def preload_tags(records)
    @tags = TagList.new(self, records || [])
    self
  end

  def tags=(records)
    records = Array(records)
    previous = tags
    @tags = TagList.new(self, records)
    persist_tag_delta(previous, records) if persisted?
    self
  end

  def tagged_objects
    @tagged_objects ||= if persisted?
                          self.class.read { |db| StatusGraphQueries::TaggedObjectsForStatus.call(db, status_id: id) }
                            .map { |row| TaggedObject.instantiate(row.to_h).preload_status(self) }
                        else
                          []
                        end
  end

  def preload_tagged_objects(records)
    @tagged_objects = Array(records).dup
    self
  end

  def tagged_objects=(records)
    preload_tagged_objects(records)
  end

  def build_tagged_object(ap_type:, object: nil, uri: nil)
    tagged = TaggedObject.new(ap_type: ap_type, object_type: object ? object.class.name : nil,
                              object_id: object&.id, uri: uri, status_id: id)
    tagged.preload_object(object)
    tagged.preload_status(self)
    tagged_objects << tagged
    tagged
  end

  def preview_cards_status
    return @preview_cards_status if defined?(@preview_cards_status)

    @preview_cards_status = id && PreviewCardsStatus.find_by(status_id: id)
  end

  def preload_preview_cards_status(record)
    @preview_cards_status = record
    self
  end

  def preview_card
    preview_cards_status&.preview_card&.tap { |x| x.original_url = preview_cards_status.url }
  end

  def reset_preview_card!
    self.class.write { |db| StatusGraphQueries::DeletePreviewCardsStatus.call(db, status_id: id) }
    @preview_cards_status = nil
  end

  def owned_conversation
    return @owned_conversation if defined?(@owned_conversation)

    @owned_conversation = if id
                            row = self.class.read { |db| StatusGraphQueries::ConversationByParentStatus.call(db, parent_status_id: id) }
                            row && Conversation.instantiate(row.to_h.stringify_keys)
                          end
  end

  def edits
    return [] unless persisted?

    self.class.read { |db| StatusGraphQueries::StatusEditsForStatus.call(db, status_id: id) }
      .map { |row| StatusEdit.instantiate(row.to_h).preload_status(self) }
  end

  def reblogs
    Collection.new { statuses_reblogging(deleted_at: nil) }
  end

  def removal_reblogs
    statuses_reblogging(deleted_at: deleted_at)
  end

  def reblogged_by_accounts
    ids = id ? self.class.read { |db| StatusGraphQueries::RebloggerAccountIdsForStatus.call(db, status_id: id) }.map(&:account_id) : []
    ::Account.where(id: ids)
  end

  def replies
    @replies ||= Collection.new do
      id ? self.class.read { |db| StatusGraphQueries::StatusesByInReplyTo.call(db, status_id: id) }.map { |row| self.class.instantiate(row.to_h.stringify_keys) } : []
    end
  end

  def account_domain
    account&.domain
  end

  def account_indexable?
    !!account&.indexable?
  end

  def in_reply_to_local_account?
    reply? && thread&.account&.local?
  end

  def with_media?
    ordered_media_attachments.any?
  end

  def with_quote?
    quote.present?
  end

  def with_preview_card?
    preview_cards_status.present?
  end

  def with_poll?
    preloadable_poll.present?
  end

  def non_sensitive_with_media?
    !sensitive? && with_media?
  end

  def reported?
    @reported ||= Report.open_evidence?(target_account_id: account_id, status_id: id) ||
                  self.class.read { |db| StatusGraphQueries::StatusHasWarning.call(db, account_id: account_id, status_id: id.to_s) }
  end

  def emojis(source: Qsql.source)
    return @emojis if defined?(@emojis)

    fields = [spoiler_text, text]
    poll = preloadable_poll
    fields += poll.options unless poll.nil?

    @emojis = CustomEmoji.from_text(fields.join(' '), account.domain, source:)
  end

  def ordered_media_attachments
    rows = media_attachments
    if ordered_media_attachment_ids.nil?
      rows.sort_by(&:id)
    else
      map = rows.index_by(&:id)
      ordered_media_attachment_ids.filter_map { |media_attachment_id| map[media_attachment_id] }
    end.take(MEDIA_ATTACHMENTS_LIMIT)
  end

  def replies_count
    status_stat&.replies_count || 0
  end

  def reblogs_count
    status_stat&.reblogs_count || 0
  end

  def favourites_count
    status_stat&.favourites_count || 0
  end

  def quotes_count
    status_stat&.quotes_count || 0
  end

  def untrusted_reblogs_count
    status_stat&.untrusted_reblogs_count unless local?
  end

  def untrusted_favourites_count
    status_stat&.untrusted_favourites_count unless local?
  end

  def increment_count!(key)
    adjust_count!(key, 1)
  end

  def decrement_count!(key)
    adjust_count!(key, -1)
  end

  def trend
    @trend ||= id && StatusTrend.find_by(status_id: id)
  end

  def preload_trend(record)
    @trend = record
    self
  end

  def trendable?
    if has_attribute?('trendable') && !self[:trendable].nil?
      self[:trendable]
    else
      account.trendable?
    end
  end

  def requires_review?
    self[:trendable].nil? && account.requires_review?
  end

  def requires_review_notification?
    self[:trendable].nil? && account.requires_review_notification?
  end

  # --- quote interaction policy ---

  def quote_interaction_policy
    InteractionPolicy.new(quote_approval_policy || 0)
  end

  def quote_policy_as_keys(kind)
    raise ArgumentError unless kind.in?(%i(automatic manual))

    quote_interaction_policy.public_send(kind).as_keys
  end

  def quote_policy_for_account(other_account, follow_source: nil)
    Quotes::Approval.decision(self, other_account&.id, quote_interaction_policy) do |group|
      if group == :followers
        other_account.following?(account, source: follow_source)
      else
        account.following?(other_account, source: follow_source)
      end
    end
  end

  # --- class methods ---

  class Collection
    include Enumerable

    def initialize(with_discarded: nil, account_id: nil, &loader)
      @loader = loader
      @with_discarded_loader = with_discarded
      @account_id = account_id
    end

    def build(attributes = nil, **kwargs)
      attrs = (attributes || {}).to_h.symbolize_keys.merge(kwargs)
      attrs[:account_id] ||= @account_id if @account_id
      Status.new(attrs)
    end

    def create(attributes = nil, **kwargs, &block)
      record = build(attributes, **kwargs)
      block&.call(record)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs, &block)
      record = build(attributes, **kwargs)
      block&.call(record)
      record.save!
      record
    end

    def with_discarded
      @with_discarded_loader ? Collection.new(&@with_discarded_loader) : self
    end

    def to_a_paginated_by_id(limit, options = nil, **kwargs)
      options = (options || {}).to_h.symbolize_keys.merge(kwargs)
      max_id = options[:max_id]
      since_id = options[:since_id]
      min_id = options[:min_id]
      rows = to_a
      if min_id.present?
        rows = rows.select { |r| r.id > min_id.to_i && (max_id.blank? || r.id < max_id.to_i) }.sort_by(&:id).first(limit.to_i).reverse
      else
        rows = rows.select { |r| (max_id.blank? || r.id < max_id.to_i) && (since_id.blank? || r.id > since_id.to_i) }
        rows.sort_by { |r| -r.id }.first(limit.to_i)
      end
    end

    def to_a = @to_a ||= @loader.call
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def +(other) = to_a + other

    def empty? = to_a.empty?
    def ==(other) = other.respond_to?(:to_a) ? to_a == other.to_a : to_a == other
    def size = to_a.size
    alias length size
    def count(*args, &block) = @loader.call.count(*args, &block)
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def [](index) = to_a[index]
    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.key?(:account) && !attrs.key?(:account_id)
        value = attrs.delete(:account)
        attrs[:account_id] = value.respond_to?(:id) ? value.id : value
      end
      if attrs.key?(:status) && !attrs.key?(:status_id)
        value = attrs.delete(:status)
        attrs[:status_id] = value.respond_to?(:id) ? value.id : value
      end
      if attrs.key?(:reblog) && !attrs.key?(:reblog_of_id)
        value = attrs.delete(:reblog)
        attrs[:reblog_of_id] = value.respond_to?(:id) ? value.id : value
      end
      to_a.find { |r| attrs.all? { |key, value| r.public_send(key) == value } }
    end
    def find(*ids, &block)
      return to_a.find(*ids, &block) if block

      expects_array = ids.first.is_a?(Array)
      ids = ids.first if expects_array
      return [] if expects_array && ids.empty?

      rows = to_a
      found = ids.map do |id|
        cast = Status.cast_id(id)
        rows.find { |r| r.id == cast } or raise Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id.inspect}"
      end
      expects_array ? found : found.first
    end
    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find Status')
    end
    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end
    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size) { |batch| yield batch }
    end
    def unscoped = self
    def kept = Collection.new { to_a.reject(&:discarded?) }
    def discarded = Collection.new { to_a.select(&:discarded?) }
    def where_not(conditions) = Collection.new { to_a.reject { |r| conditions.all? { |k, v| r.public_send(k) == v } } }
    def rewhere(conditions)
      Collection.new do
        to_a.select do |record|
          conditions.all? do |key, value|
            actual = record.public_send(key)
            value.is_a?(Array) ? value.include?(actual) : actual == value
          end
        end
      end
    end
    def select(*columns, &block)
      return to_a.select(&block) if block || columns.empty?

      columns.size == 1 ? pluck(columns.first) : to_a.map { |r| columns.map { |c| r.public_send(c) } }
    end
    def exists?(conditions = nil)
      return !to_a.empty? if conditions.nil?

      attrs = conditions.to_h.symbolize_keys
      if attrs.key?(:account) && !attrs.key?(:account_id)
        value = attrs.delete(:account)
        attrs[:account_id] = value.respond_to?(:id) ? value.id : value
      end
      if attrs.key?(:status) && !attrs.key?(:id)
        value = attrs.delete(:status)
        attrs[:id] = value.respond_to?(:id) ? value.id : value
      end
      to_a.any? { |record| attrs.all? { |key, value| record.public_send(key) == value } }
    end
    def pluck(*columns)
      to_a.map do |record|
        columns.size == 1 ? record.public_send(columns.first) : columns.map { |column| record.public_send(column) }
      end
    end
    def ids = pluck(:id)
    def map(&block) = to_a.map(&block)
    def reject(&block) = to_a.reject(&block)
    def index_by(&block) = to_a.index_by(&block)
    def where(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.key?(:account) && !attrs.key?(:account_id)
        value = attrs.delete(:account)
        attrs[:account_id] = value.respond_to?(:id) ? value.id : value
      end
      if attrs.key?(:status) && !attrs.key?(:status_id)
        value = attrs.delete(:status)
        attrs[:status_id] = value.respond_to?(:id) ? value.id : value
      end
      if attrs.key?(:reblog) && !attrs.key?(:reblog_of_id)
        value = attrs.delete(:reblog)
        attrs[:reblog_of_id] = value.respond_to?(:id) ? value.id : value
      end
      Collection.new do
        to_a.select do |record|
          attrs.all? do |key, value|
            actual = record.public_send(key)
            value.is_a?(Array) ? value.map { |v| v.respond_to?(:id) ? v.id : v }.include?(actual) : (value.respond_to?(:id) && !value.is_a?(Integer) ? value.id : value) == actual
          end
        end
      end
    end
    def order(*args) = Collection.new { sorted = to_a.sort_by { |r| r.public_send(args.first.is_a?(Hash) ? args.first.keys.first : args.first) }; sorted.reverse! if args.last == :desc || args.first.is_a?(Hash) && args.first.values.first == :desc; sorted }
    def limit(count) = Collection.new { to_a.first(count) }
    def to_h(&block) = to_a.to_h(&block)
  end

  class ScopedCollection < Collection
    PARTS_ORDER = %i(
      kept discarded reblog_only poll_only no_polls without_replies not_reply without_reblogs reply_to_account
      not_replying_to remote local tagged_any tagged_all tagged_none excluded_accounts excluded_domains
      without_empty_attachments uri text language visibility in_reply_to_id reblog_of_id account_page account_ids ids
      fetch_replies do_not_fetch_replies unsubscribed created_from created_before created_through none
    ).freeze

    def initialize(parts = [], binds = {}, kept: true)
      @parts = self.class.normalize_parts(parts)
      @binds = binds.dup
      @kept = kept
      super(account_id: (@parts.include?(:account_page) ? binds[:account_id] : nil)) { self.class.load_rows(query_parts, @binds) }
    end

    attr_reader :parts, :binds

    def self.normalize_parts(parts)
      parts.uniq.sort_by { |part| PARTS_ORDER.index(part) || PARTS_ORDER.size }
    end

    def count(*args, &block)
      return super unless args.empty? && !block && @parts == [:account_page]

      query = @kept ? StatusGraphQueries::CountAccountStatuses.variant(:kept) : StatusGraphQueries::CountAccountStatuses
      Status.read { |db| query.call(db, account_id: @binds[:account_id]) }
    end

    def first(number = nil)
      return number ? super(number) : super() if @to_a

      limit = number.nil? ? 1 : Integer(number)
      raise ArgumentError, 'negative array size' if limit.negative?

      rows = self.class.load_rows(query_parts + [:limit], @binds.merge(limit: limit))
      number.nil? ? rows.first : rows
    end

    def exists?(conditions = nil)
      conditions.nil? ? first.present? : where(conditions).first.present?
    end

    def find_each
      return enum_for(:find_each) unless block_given?

      find_in_batches { |batch| batch.each { |record| yield record } }
    end

    def find_in_batches(batch_size: 1000)
      return enum_for(:find_in_batches, batch_size: batch_size) unless block_given?
      batch_size = Integer(batch_size)
      raise ArgumentError, 'batch_size must be positive' unless batch_size.positive?

      parts = query_parts + [:limit]
      binds = @binds.merge(limit: batch_size)
      loop do
        batch = self.class.load_rows(parts, binds)
        break if batch.empty?

        page_size = batch.size
        last_id = batch.last.id
        yield batch
        break if page_size < batch_size

        parts = query_parts + %i(batch_before limit)
        binds[:batch_before_id] = last_id
      end
    end

    def all = self

    def with_discarded = ScopedCollection.new(@parts, @binds, kept: false)
    def kept = ScopedCollection.new(@parts, @binds)
    def discarded = ScopedCollection.new(@parts + [:discarded], @binds, kept: false)

    def find(*ids, &block)
      return super if block

      expects_array = ids.first.is_a?(Array)
      ids = ids.first if expects_array
      matches = where(id: ids).index_by(&:id)
      found = ids.map do |id|
        matches[Status.cast_id(id)] || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id.inspect}")
      end
      expects_array ? found : found.first
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      return where(attrs).first if attrs.keys.in?([[:uri], [:id]])

      super
    end

    def where(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:uri]
        uris = Array(attrs[:uri]).compact
        uris &= @binds[:uris] if @parts.include?(:uri)
        return ScopedCollection.new(@parts + [:uri], @binds.merge(uris: uris), kept: @kept)
      end
      if attrs.keys == [:id]
        ids = Array(attrs[:id]).filter_map { |id| Status.cast_id(id.is_a?(Status) ? id.id : id) }
        ids &= @binds[:ids] if @parts.include?(:ids)
        return ScopedCollection.new(@parts + [:ids], @binds.merge(ids: ids), kept: @kept)
      end
      if attrs.keys == [:created_at] && attrs[:created_at].is_a?(Range)
        range = attrs[:created_at]
        bounds = {}
        bounds[:created_from] = [@binds[:created_from], range.begin].compact.max if range.begin
        if range.end
          key = range.exclude_end? ? :created_before : :created_through
          bounds[key] = [@binds[key], range.end].compact.min
        end
        return ScopedCollection.new(@parts + bounds.keys, @binds.merge(bounds), kept: @kept)
      end
      super
    end

    def merge!(other)
      if other.is_a?(ScopedCollection)
        @parts = self.class.normalize_parts(@parts + other.parts)
        @binds = @binds.merge(other.binds)
        @to_a = nil
        self
      else
        super
      end
    end

    # Maintenance writes operate only on an explicitly selected set. They do
    # not invoke per-status lifecycle callbacks, like the CLI's prune path.
    def delete_all
      selected_ids = writable_ids
      return 0 if selected_ids.empty?

      count = Status.write { |db| BatchedRemoveStatusQueries::DeleteStatusesByIds.call(db, ids: selected_ids) }
      @to_a = nil
      count
    end

    def update_all(attributes)
      attrs = attributes.to_h.symbolize_keys
      allowed = %i(deleted_at quote_approval_policy text visibility)
      raise ArgumentError, 'Unsupported bulk status columns' unless (attrs.keys - allowed).empty?
      return 0 if attrs.empty?

      selected_ids = writable_ids
      return 0 if selected_ids.empty?

      draft = Status.new(attrs)
      count = Status.write do |db|
        StatusGraphQueries::PatchStatusesByIds.call(
          db, ids: selected_ids, include_discarded: !@kept, columns: attrs.keys.map(&:to_s),
          deleted_at: draft.deleted_at&.getutc&.floor(6), quote_approval_policy: draft.quote_approval_policy,
          text: draft.text, visibility: draft.visibility_value
        )
      end
      @to_a = nil
      count
    end

    def writable_ids
      unless @parts.intersect?(%i(ids account_page account_ids))
        raise ArgumentError, 'Status bulk writes require explicit IDs or owners'
      end

      return @binds.fetch(:ids) if @parts == [:ids] && !@kept

      self.class.load_rows(query_parts, @binds).map(&:id)
    end
    private :writable_ids

    def query_parts
      @kept ? [:kept, *@parts] : @parts
    end
    private :query_parts

    def self.load_rows(parts, binds)
      normalized = normalize_parts(parts)
      query = normalized.empty? ? StatusGraphQueries::StatusScoped : StatusGraphQueries::StatusScoped.variant(*normalized)
      Status.read { |db| query.call(db, **binds) }.map { |row| Status.instantiate(row.to_h.stringify_keys) }
    end
  end

  def self.scoped(part, **binds)
    ScopedCollection.new([part], binds)
  end

  class << self
    def find(id)
      find_one(id)
    end

    def find_one(id)
      cast = cast_id(id)
      row = cast && read { |db| StatusGraphQueries::FindStatus.call(db, id: cast) }
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      attrs[:account_id] ||= attrs.delete(:account)&.id if attrs.key?(:account)
      attrs[:reblog_of_id] ||= attrs.delete(:reblog)&.id if attrs.key?(:reblog)
      if attrs.keys == [:id]
        cast = cast_id(attrs[:id])
        return unless cast

        row = read { |db| StatusGraphQueries::FindStatus.call(db, id: cast) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      if attrs.keys.sort == %i(account_id id)
        cast = cast_id(attrs[:id])
        return unless cast

        row = read { |db| StatusGraphQueries::StatusByAccountAndId.call(db, account_id: attrs[:account_id], id: cast) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      if attrs.keys.sort == %i(account_id reblog_of_id)
        return Reblogs::Persistence.find_owned(attrs[:account_id], attrs[:reblog_of_id])
      end
      if attrs.keys.sort == %i(account_id uri)
        row = read { |db| StatusGraphQueries::StatusesByUriAndAccount.call(db, uri: attrs[:uri], account_id: attrs[:account_id]) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      if attrs.keys == [:uri]
        row = read { |db| StatusGraphQueries::FindStatusByUri.call(db, uri: attrs[:uri]) }
        return row && instantiate(row.to_h.stringify_keys)
      end

      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Status")
    end

    def find_unscoped(id)
      cast = cast_id(id)
      return unless cast

      row = read { |db| StatusGraphQueries::FindStatusAny.call(db, id: cast) }
      row && instantiate(row.to_h.stringify_keys)
    end

    def find_many(ids)
      cast = Array(ids).map { |id| cast_id(id) }.compact.uniq
      return [] if cast.empty?

      read { |db| StatusGraphQueries::FindStatuses.call(db, ids: cast) }.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def by_ids(ids)
      cast_ids = Array(ids).filter_map { |id| cast_id(id.is_a?(Status) ? id.id : id) }
      read { |db| StatusGraphQueries::StatusesByIds.call(db, ids: cast_ids) }.map { |row| instantiate(row.to_h) }
    end

    def by_uris(uris)
      read { |db| StatusGraphQueries::StatusesByUri.call(db, uris: Array(uris).compact) }.map { |row| instantiate(row.to_h) }
    end

    def find_for_account!(account_id, id)
      find_by(account_id: account_id, id: id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id.inspect}")
    end

    def find_including_discarded!(id)
      find_unscoped(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id.inspect}")
    end

    # CLI removal has already selected the IDs in a separate, bounded batch.
    # Purging bypasses callbacks and includes rows discarded since selection.
    def purge_ids(ids)
      cast_ids = ids.filter_map { |id| cast_id(id) }
      return 0 if cast_ids.empty?

      write { |db| BatchedRemoveStatusQueries::DeleteStatusesByIds.call(db, ids: cast_ids) }
    end

    def account_has_statuses?(account_id)
      read { |db| StatusGraphQueries::HasKeptAccountStatuses.call(db, account_id: account_id) }
    end

    def kept_count_for_account(account_id)
      read { |db| StatusGraphQueries::CountAccountStatuses.variant(:kept).call(db, account_id: account_id) }
    end

    def latest_for_account(account_id)
      read { |db| StatusGraphQueries::StatusesByAccount.call(db, account_id: account_id, limit: 1) }
        .map { |row| instantiate(row.to_h) }.first
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      if attrs.key?(:account) && !attrs.key?(:account_id)
        account_value = attrs.delete(:account)
        attrs[:account_id] = account_value.respond_to?(:id) ? account_value.id : account_value
      end
      if attrs.key?(:reblog) && !attrs.key?(:reblog_of_id)
        attrs[:reblog_of_id] = attrs.delete(:reblog)&.id
      end
      if attrs.keys == [:uri]
        uris = Array(attrs[:uri]).compact
        return Collection.new { read { |db| StatusGraphQueries::StatusesByUri.call(db, uris: uris) }.map { |row| instantiate(row.to_h.stringify_keys) } }
      end
      if attrs.keys == [:reblog_of_id]
        ids = Array(attrs[:reblog_of_id]).compact
        return Collection.new { read { |db| StatusGraphQueries::StatusesByReblogOf.call(db, ids: ids) }.map { |row| instantiate(row.to_h.stringify_keys) } }
      end
      created_filter = attrs.slice(:created_at)
      attrs.delete(:created_at)
      parts = []
      binds = {}
      if attrs.key?(:account_id)
        value = attrs.delete(:account_id)
        if value.is_a?(Array)
          parts << :account_ids
          binds[:account_ids] = value.map { |v| v.respond_to?(:id) ? v.id : v }.compact
        else
          value = value.id if value.respond_to?(:id)
          parts << :account_page
          binds[:account_id] = value
        end
      end
      if attrs.key?(:id)
        parts << :ids
        binds[:ids] = Array(attrs.delete(:id)).map { |id| cast_id(id.respond_to?(:id) ? id.id : id) }.compact
      end
      if attrs.key?(:text)
        parts << :text
        binds[:text] = attrs.delete(:text)
      end
      if attrs.key?(:language)
        parts << :language
        binds[:languages] = Array(attrs.delete(:language)).compact
      end
      if attrs.key?(:visibility)
        value = attrs.delete(:visibility)
        values = Array(value).map { |v| v.is_a?(String) || v.is_a?(Symbol) ? VISIBILITIES.index(v.to_s) : v.to_i }
        parts << :visibility
        binds[:visibilities] = values
      end
      if attrs.key?(:in_reply_to_id)
        parts << :in_reply_to_id
        binds[:in_reply_to_id] = attrs.delete(:in_reply_to_id)
      end
      if attrs.key?(:reblog_of_id)
        parts << :reblog_of_id
        binds[:reblog_of_id] = Array(attrs.delete(:reblog_of_id)).map { |v| v.respond_to?(:id) ? v.id : v }
      end
      raise ArgumentError, "Unsupported Status condition: #{attributes.inspect}" unless attrs.empty?

      scope = ScopedCollection.new(parts, binds)
      created_filter.empty? ? scope : scope.where(created_filter)
    end

    def count
      read { |db| StatusGraphQueries::CountStatuses.call(db) }
    end

    def all
      ScopedCollection.new
    end

    def none
      scoped(:none)
    end

    def first(*args) = all.first(*args)

    def recent
      ScopedCollection.new
    end

    def remote
      scoped(:remote)
    end

    def local
      scoped(:local)
    end

    def selectable_visibilities = VISIBILITIES.first(3)
    def distributable_visibility = where(visibility: %i(public unlisted))
    def list_eligible_visibility = where(visibility: selectable_visibilities)
    def not_direct_visibility = where(visibility: VISIBILITIES - ['direct'])

    def without_replies
      scoped(:without_replies)
    end

    def not_reply
      scoped(:not_reply)
    end

    def without_reblogs
      scoped(:without_reblogs)
    end

    def only_reblogs
      scoped(:reblog_only)
    end

    def only_polls
      scoped(:poll_only)
    end

    def without_polls
      scoped(:no_polls)
    end

    def reply_to_account
      scoped(:reply_to_account)
    end

    def not_replying_to_account(account)
      account_id = account.respond_to?(:id) ? account.id : account
      scoped(:not_replying_to, account_id: account_id)
    end

    def tagged_with(tag_ids)
      ids = Array(tag_ids).map { |id| id.respond_to?(:id) ? id.id : id.to_i }.uniq
      return scoped(:none) if ids.empty?

      scoped(:tagged_any, tag_ids: ids)
    end

    def tagged_with_all(tag_ids)
      ids = Array(tag_ids).map { |id| id.respond_to?(:id) ? id.id : id.to_i }.uniq
      return ScopedCollection.new if ids.empty?

      scoped(:tagged_all, tag_ids: ids, tag_count: ids.size)
    end

    def tagged_with_none(tag_ids)
      ids = Array(tag_ids).map { |id| id.respond_to?(:id) ? id.id : id.to_i }.uniq
      return ScopedCollection.new if ids.empty?

      scoped(:tagged_none, tag_ids: ids)
    end

    def without_empty_attachments
      scoped(:without_empty_attachments)
    end

    def not_excluded_by_account(account)
      ids = account.excluded_from_timeline_account_ids
      return ScopedCollection.new if ids.blank?

      scoped(:excluded_accounts, excluded_account_ids: ids)
    end

    def not_domain_blocked_by_account(account)
      domains = account.excluded_from_timeline_domains
      return ScopedCollection.new if domains.blank?

      scoped(:excluded_domains, excluded_domains: domains)
    end

    def transaction(&block)
      write(&block)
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

    def with_discarded = ScopedCollection.new(kept: false)
    alias unscoped with_discarded

    def with_accounts(ids)
      Collection.new { find_many(ids) }
    end

    def permitted_statuses_from_ids(ids, account, stable: false)
      statuses = Status.find_many(ids)
      account_ids = statuses.map(&:account_id).uniq
      domains = statuses.filter_map(&:account_domain).uniq

      account&.preload_relations!(account_ids, domains) if account.respond_to?(:preload_relations!)

      statuses.reject! { |status| StatusFilter.new(status, account).filtered? }

      if stable
        statuses.sort_by! { |status| ids.index(status.id) }
      else
        statuses
      end
    end

    def favourites_map(status_ids, account)
      account_id = account.respond_to?(:id) ? account.id : account
      ids = Array(status_ids).map { |id| id.respond_to?(:id) ? id.id : id }.compact
      FavouriteRepository.status_ids(account_id, ids).index_with(true)
    end

    def bookmarks_map(status_ids, account)
      account_id = account.respond_to?(:id) ? account.id : account
      ids = Array(status_ids).map { |id| id.respond_to?(:id) ? id.id : id }.compact
      BookmarkRepository.status_ids(account_id, ids).index_with(true)
    end

    def reblogs_map(status_ids, account)
      account_id = account.respond_to?(:id) ? account.id : account
      ids = Array(status_ids).map { |id| id.respond_to?(:id) ? id.id : id }.compact
      return {} if ids.empty?

      read { |db| StatusGraphQueries::ReblogOfByAccount.call(db, account_id:, ids:) }.index_with(true)
    end

    def mutes_map(conversation_ids, account)
      account_id = account.respond_to?(:id) ? account.id : account
      ids = Array(conversation_ids).map { |id| id.respond_to?(:id) ? id.id : id }.compact
      ConversationMutes.mutes_map(ids, account_id)
    end

    def pins_map(status_ids, account)
      account_id = account.respond_to?(:id) ? account.id : account
      ids = Array(status_ids).map { |id| id.respond_to?(:id) ? id.id : id }.compact
      return {} if ids.empty?

      read { |db| StatusPins::Queries::PinnedStatusIds.call(db, account_id: account_id, ids: ids) }
        .to_h { |row| [row.status_id, true] }
    end

    def from_text(text)
      return [] if text.blank?

      Extractor.extract_urls_with_indices(text).map { |entity| entity[:url] }.uniq.filter_map do |url|
        status = if TagManager.instance.local_url?(url)
                   ActivityPub::TagManager.instance.uri_to_resource(url, Status)
                 else
                   EntityCache.instance.status(url)
                 end

        status&.distributable? ? status : nil
      end
    end

    def indexable
      where({}).to_a.select { |s| !s.reblog? && s.distributable? && s.account&.indexable? }
    end

    def account_feed_statuses(account_id, limit:, visibilities: nil, reblog: nil, before_id: nil, after_id: nil)
      parts = []
      binds = { account_id: account_id, limit: limit }
      if visibilities
        parts << :visibilities
        binds[:visibilities] = visibilities.map { |v| v.is_a?(String) || v.is_a?(Symbol) ? VISIBILITIES.index(v.to_s) : v }
      end
      if reblog == false
        parts << :reblog_none
      elsif reblog == true
        parts << :reblog_only
      end
      if before_id
        parts << :before_id
        binds[:before_id] = before_id
      end
      if after_id
        parts << :after_id
        binds[:after_id] = after_id
      end
      query = parts.empty? ? StatusGraphQueries::AccountFeedStatuses : StatusGraphQueries::AccountFeedStatuses.variant(*parts)
      read { |db| query.call(db, **binds) }.map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def find_by_ids_and_account(ids, account_id)
      return [] if ids.empty?

      read { |db| StatusGraphQueries::StatusesByIdsAndAccount.call(db, ids: ids, account_id: account_id) }
        .map { |row| instantiate(row.to_h.stringify_keys) }
    end

    def active_mention_status_ids(status_ids, account_id)
      return [] if status_ids.empty?

      read { |db| StatusGraphQueries::ActiveMentionsByStatusesAndAccount.call(db, ids: status_ids, account_id: account_id) }
        .map(&:status_id)
    end

    def chewy_public_scope(ids: nil)
      load_search_documents(StatusGraphQueries::ChewyPublicStatuses, ids)
    end

    def chewy_statuses_scope(ids: nil)
      load_search_documents(StatusGraphQueries::ChewyStatuses, ids)
    end

    def load_search_documents(query, ids)
      rows = read { |db| ids ? query.variant(:ids).call(db, ids: ids) : query.call(db) }
      rows.map { |row| instantiate(row.to_h) }
    end
    private :load_search_documents
  end

  # --- convenience collection readers ---

  def where(attributes)
    self.class.where(attributes)
  end

  # --- persistence ---

  # Stock saves a persisted status again after scanning mentions. Even if
  # no mention changed, the successful save fires the update callbacks. Do
  # not rewrite a concurrent edit or bump updated_at for a no-op scan.
  def commit_mention_scan!
    return save! if changed?

    self.class.write { |_, transaction| transaction.after_commit { after_update_commit } }
  end

  def save(**options)
    validate = options.fetch(:validate, true)
    prepare_timestamps
    return false if validate && !valid?

    was_new = new_record?
    if was_new
      self.class.write do |db, transaction|
        insert_record(db)
        after_create
        if transaction.respond_to?(:after_commit)
          transaction.after_commit do
            @rate_limit_recorded = false
            after_create_commit
          end
          transaction.after_rollback { rollback_rate_limit } if transaction.respond_to?(:after_rollback)
        else
          after_create_commit
        end
      end
    else
      self.class.write do |db, transaction|
        update_record(db)
        if transaction.respond_to?(:after_commit)
          transaction.after_commit { after_update_commit }
        else
          after_update_commit
        end
      end
    end
    true
  rescue Mastodon::Persistence::RecordInvalid, Mastodon::Persistence::RecordNotUnique
    rollback_rate_limit
    raise
  rescue PG::Error => e
    rollback_rate_limit
    translated = self.class::PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
    raise translated, "#{e.class}: #{e.message}" if translated

    raise
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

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

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    save(validate: false)
  end

  def update_column(name, value)
    update_columns(name => value)
  end

  def update_columns(attributes)
    raise Mastodon::Persistence::RecordNotSaved, 'Cannot update a status without a persisted row' unless persisted?

    columns = attributes.keys.map(&:to_sym)
    writable = status_binds.keys - [:created_at]
    raise ArgumentError, 'Unsupported status columns' unless (columns - writable).empty?
    return true if columns.empty?

    assign_attributes(attributes)
    row = self.class.write { |db| write_status_columns(db, columns) }
    return false unless row

    columns.each { |column| public_send(:"#{column}=", row.public_send(column)) }
    sync_saved_snapshot!(*columns)
    invalidate_stale_associations
    if columns.include?(:poll_id)
      remove_instance_variable(:@preloadable_poll) if defined?(@preloadable_poll) && @preloadable_poll&.id != poll_id
      remove_instance_variable(:@owned_poll) if defined?(@owned_poll) && @owned_poll&.id != poll_id
    end
    true
  end

  def touch
    self.class.write do |_db, transaction|
      next false unless update_column(:updated_at, Time.current)

      transaction.after_commit { after_update_commit }
      true
    end
  end

  def discard
    persist_discard(include_already_discarded: false)
  end

  def discard!
    discard || raise(Mastodon::Persistence::RecordNotDestroyed, 'Status was not discarded')
  end

  def discard_with_reblogs
    persist_discard(include_already_discarded: true)
    self
  end

  def destroy
    return self if destroyed?

    if persisted?
      self.class.write do |db, transaction|
        row = StatusGraphQueries::LockStatus.call(db, id: id)
        next unless row

        assign_from_row(row)
        invalidate_stale_associations
        unlink_from_conversations!
        quote&.destroy
        destroy_favourite_entries
        destroy_bookmark_entries
        StatusGraphQueries::DeleteStatus.call(db, id: id)
        delete_children(db)
        decrement_counter_caches(db, transaction)
        transaction.after_commit { announce_deleted_content_to_subscribed_fasp }
      end
    end
    mark_destroyed
    self
  end

  def delete
    if persisted?
      # Antispam assigns a synthetic response ID before deleting the stored row.
      # Like a raw delete, this must not run destroy callbacks or rewrite the response.
      self.class.write { |db| StatusGraphQueries::DeleteStatus.call(db, id: @saved_snapshot.fetch('id')) }
    end

    mark_destroyed
    self
  end

  def destroy!
    destroy
    self
  end

  def reload
    row = self.class.read { |db| StatusGraphQueries::FindStatusAny.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id}" unless row

    hydrate_persisted_row(row)
  end

  def reload_for_federated_edit
    loaded_quote = @quote if @quote&.persisted?
    reload
    if loaded_quote && kept? && quote == loaded_quote
      loaded_quote.refresh_from_snapshot!(quote)
      preload_quote(loaded_quote.preload_status(self))
    end
    self
  end

  # Local edits must snapshot the previous text and attachments only after
  # competing writers have finished. Scope the locked row to the same author
  # that the caller observed before entering the transaction.
  def lock_for_edit!(db)
    row = StatusGraphQueries::LockStatus.call(db, id: id)
    if row.nil? || row.deleted_at || row.account_id != account_id
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id}"
    end

    hydrate_persisted_row(row)
  end

  def reset_association_caches_for_reload
    %i[@account @in_reply_to_account @application @conversation @thread @reblog @preloadable_poll @owned_poll
       @quote @status_stat @media_attachments @tags @mentions @active_mentions @tagged_objects @trend
       @preview_cards_status @media_attachment_ids @pending_quote @edits @replies @emojis @reported].each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
  end
  private :reset_association_caches_for_reload

  def changed?
    return true if new_record?
    return false unless @saved_snapshot

    attributes != @saved_snapshot
  end

  def previously_new_record?
    persisted? && @previously_new_record == true
  end

  def has_changes_to_save?
    changed?
  end

  def text_previously_changed?
    !@previous_snapshot.nil? && !@saved_snapshot.nil? && @previous_snapshot['text'] != @saved_snapshot['text']
  end

  def quote_approval_policy_previously_changed?
    !@previous_snapshot.nil? && @previous_snapshot['quote_approval_policy'] != @saved_snapshot['quote_approval_policy']
  end

  def marked_for_destruction?
    false
  end

  def strict_loading?
    false
  end

  def readonly?
    false
  end

  def id_in_database
    id if persisted?
  end

  def unlink_from_conversations!
    return unless direct_visibility? && conversation_id && persisted?

    # A recipient or participant list may have changed after an edit. Remove
    # from the conversations that actually contain this status, rather than
    # reconstructing the original inboxes from its current mentions.
    self.class.write do |db|
      rows = AccountConversations::Queries::AccountConversationsContainingStatus.call(db, conversation_id: conversation_id, status_id: id)
      rows.each do |row|
        entry = AccountConversation.instantiate(row.to_h)
        remaining = entry.status_ids - [id]
        remaining.empty? ? entry.destroy : entry.update!(status_ids: remaining)
      end
    end
  end

  def reset_media_attachments
    remove_instance_variable(:@media_attachments) if defined?(@media_attachments)
    self
  end

  def reset_tags
    remove_instance_variable(:@tags) if defined?(@tags)
    self
  end
  

  private

  def hydrate_persisted_row(row)
    reset_association_caches_for_reload
    assign_from_row(row)
    mark_persisted
    @previous_snapshot = nil
    @previously_new_record = false
    errors.clear
    self
  end

  def statuses_reblogging(deleted_at:)
    return [] unless persisted?

    self.class.read do |db|
      StatusGraphQueries::StatusesByReblogOfWithDeletedAt.call(db, ids: [id], deleted_at: cast_bind_time(deleted_at))
    end.map { |row| self.class.instantiate(row.to_h).preload_reblog(self) }
  end

  def persist_discard(include_already_discarded:)
    return false unless persisted?

    discard_time = self.class.write do |db, transaction|
      current = StatusGraphQueries::LockStatus.call(db, id: id)
      next if current.nil? || (current.deleted_at && !include_already_discarded)

      now = Time.now.utc.floor(6)
      StatusGraphQueries::DiscardStatus.variant(:updated_at).call(db, id: id, deleted_at: now, updated_at: now)
      if current.reblog_of_id.nil?
        StatusGraphQueries::DiscardReblogs.call(db, id: id, deleted_at: now, old_deleted_at: current.deleted_at)
      end
      transaction.after_commit { after_update_commit }
      now
    end
    return false unless discard_time

    self.deleted_at = discard_time
    self.updated_at = discard_time
    sync_saved_snapshot!(:deleted_at, :updated_at)
    true
  end

  def sync_saved_snapshot!(*names)
    return unless @saved_snapshot

    @saved_snapshot = @saved_snapshot.dup
    names.each do |name|
      key = name.to_s
      @saved_snapshot[key] = self[key].deep_dup if @saved_snapshot.key?(key)
    end
    @saved_snapshot
  end

  def prepare_timestamps
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now if !new_record? || updated_at.nil?
    self.reply = false if self[:reply].nil?
    self.sensitive = false if self[:sensitive].nil?
    self.spoiler_text = '' if self[:spoiler_text].nil?
    self.text = '' if self[:text].nil?
    self.quote_approval_policy = 0 if self[:quote_approval_policy].nil?
  end

  FOREIGN_KEY_CACHES = {
    account_id: %i(@account), application_id: %i(@application), conversation_id: %i(@conversation),
    in_reply_to_account_id: %i(@in_reply_to_account), in_reply_to_id: %i(@thread),
    reblog_of_id: %i(@reblog),
  }.freeze
  private_constant :FOREIGN_KEY_CACHES

  def invalidate_stale_associations
    FOREIGN_KEY_CACHES.each do |key, variables|
      variables.each do |name|
        next unless instance_variable_defined?(name)

        associated_id = instance_variable_get(name)&.id
        remove_instance_variable(name) if self[key] != associated_id
      end
    end
  end

  def persist_status_associations!
    # A draft may hold an association that was assigned while unsaved and
    # has just received its ID through another graph write. Copy that ID to
    # the draft rather than treating the old, nil foreign key as authoritative.
    invalidate_stale_associations unless new_record?
    persist_belongs_to_records!([@account, @application, @in_reply_to_account, @thread, @reblog, @conversation, @built_conversation])
    self.account_id = @account.id if @account&.id
    self.application_id = @application.id if @application&.id
    self.in_reply_to_account_id = @in_reply_to_account.id if @in_reply_to_account&.id
    self.in_reply_to_id = @thread.id if @thread&.id
    self.reblog_of_id = @reblog.id if @reblog&.id
    self.conversation_id = @conversation.id if @conversation&.id
    if @built_conversation&.id
      self.conversation_id = @built_conversation.id
      @conversation = @built_conversation
    end
  end

  def insert_record(db)
    persist_status_associations!
    Reblogs::Persistence.require_kept_target!(db, reblog_of_id) if reblog?
    binds = status_binds
    row = if backdated_id?
            insert_with_backdated_id(db, binds)
          elsif id
            StatusGraphQueries::InsertStatusWithId.call(db, id: id, **binds)
          else
            StatusGraphQueries::InsertStatus.call(db, **binds)
          end
    assign_from_row(row)
    mark_persisted
    persist_children(db)
    @previous_snapshot = nil
    @previously_new_record = true
    @saved_snapshot = attributes.deep_dup
    self
  end

  def backdated_id?
    !override_timestamps && created_at < Time.now.utc && created_at != updated_at
  end

  def insert_with_backdated_id(db, binds)
    query = StatusGraphQueries::InsertStatusWithId.variant(:ignore_id_collision)
    101.times do
      self.id = Mastodon::Snowflake.id_at(created_at)
      row = query.call(db, id: id, **binds)
      return row if row
    end

    # Surface the actual uniqueness error if the bounded ID retries fail.
    self.id = Mastodon::Snowflake.id_at(created_at)
    StatusGraphQueries::InsertStatusWithId.call(db, id: id, **binds)
  end

  def update_record(db)
    @previous_snapshot = @saved_snapshot
    @previously_new_record = false
    persist_status_associations!
    row = write_status_columns(db, changes.keys.map(&:to_sym))
    raise Mastodon::Persistence::RecordNotFound, "Couldn't update Status with 'id'=#{id}" unless row

    assign_from_row(row)
    invalidate_stale_associations
    mark_persisted
    persist_children(db)
    @saved_snapshot = attributes.deep_dup
    self
  end

  def write_status_columns(db, columns)
    binds = status_binds.except(:created_at)
    StatusGraphQueries::UpdateStatus.call(db, id: id, columns: (columns & binds.keys).map(&:to_s), **binds)
  end

  def persist_children(db)
    if @media_attachment_ids.present?
      ids = Array(@media_attachment_ids).map(&:to_i).uniq
      @media_attachment_ids = nil
      StatusGraphQueries::AttachMediaAttachmentsByIds.call(db, ids: ids, status_id: id, updated_at: Time.now.utc.floor(6)) unless ids.empty?
    end
    Array(@media_attachments).each do |media|
      next if media.nil? || media.destroyed?

      if media.new_record?
        media.status = self
        media.account ||= account
        media.save!
        next
      end
      next if media.status_id == id

      StatusGraphQueries::AttachMediaAttachment.variant(:timestamp).call(
        db, id: media.id, status_id: id, updated_at: Time.now.utc.floor(6)
      )
      media.status_id = id
      media.preload_status(self) if media.respond_to?(:preload_status)
    end
    @mentions&.each { |mention| persist_mention!(mention) unless mention.destroyed? }
    if defined?(@tagged_objects) && @tagged_objects
      @tagged_objects.each do |tagged|
        next if tagged.destroyed? || tagged.persisted?

        tagged.status_id = id
        tagged.save!
      end
    end
    if @preloadable_poll && (!@preloadable_poll.persisted? || @preloadable_poll.status_id.nil?)
      @preloadable_poll.account_id ||= account_id
      @preloadable_poll.status_id = id
      @preloadable_poll.save!
      self.poll_id = @preloadable_poll.id
      (@extra_attributes ||= {})['poll_id'] = poll_id
      StatusGraphQueries::UpdateStatusPollId.call(db, id: id, poll_id: poll_id) if persisted?
    end
    persist_quote!(@pending_quote) if @pending_quote
    if defined?(@tags) && @tags
      @tags.each do |tag|
        next if tag.destroyed?

        tag.save! if tag.new_record?
        StatusGraphQueries::AddStatusTag.call(db, status_id: id, tag_id: tag.id)
      end
    end
  end

  def persist_mention!(mention)
    return if mention.persisted? && mention.status_id == id && !mention.changes.key?('status_id')

    mention.status = self
    mention.save!
  end

  def delete_children(db)
    StatusGraphQueries::DeleteStatusTags.call(db, status_id: id)
    StatusGraphQueries::DeletePreviewCardsStatus.call(db, status_id: id)
  end

  def persist_tag_delta(previous, current)
    old_ids = previous.map(&:id).compact
    new_ids = current.map(&:id).compact
    removed = old_ids - new_ids
    added = new_ids - old_ids
    self.class.write do |db|
      removed.each { |tag_id| StatusGraphQueries::RemoveStatusTag.call(db, status_id: id, tag_id: tag_id) }
      added.each { |tag_id| StatusGraphQueries::AddStatusTag.call(db, status_id: id, tag_id: tag_id) }
    end
  end

  def assign_from_row(row)
    row.to_h.each do |key, value|
      key = key.to_s
      if self.class.attribute_names.include?(key)
        public_send(:"#{key}=", value)
      else
        @extra_attributes[key] = value
      end
    end
  end

  def status_binds
    {
      account_id: account_id, application_id: application_id, conversation_id: conversation_id,
      created_at: cast_bind_time(created_at), deleted_at: cast_bind_time(deleted_at),
      edited_at: cast_bind_time(edited_at), fetched_replies_at: cast_bind_time(fetched_replies_at),
      language: language, local: self[:local], ordered_media_attachment_ids: ordered_media_attachment_ids,
      poll_id: poll_id, quote_approval_policy: quote_approval_policy || 0,
      reblog_of_id: reblog_of_id, reply: reply? || false, sensitive: sensitive?,
      spoiler_text: spoiler_text.to_s, text: text.to_s, trendable: self[:trendable],
      updated_at: cast_bind_time(updated_at || Time.now.utc), uri: uri, url: url,
      visibility: visibility_value || 0, in_reply_to_account_id: in_reply_to_account_id,
      in_reply_to_id: in_reply_to_id,
    }
  end

  def cast_bind_time(value)
    return nil if value.nil?
    return value.getutc.floor(6) if value.is_a?(Time)
    return value.to_time.getutc.floor(6) if value.respond_to?(:to_time)

    value
  end

  def after_create
    update_conversation if conversation && in_reply_to_id.nil?
    record_rate_limit if rate_limit? && account&.local?
  end

  def after_create_commit
    reset_active_mentions
    trigger_create_webhooks if local?
    increment_counter_caches
    store_uri if local?
    update_statistics if local?
    announce_new_content_to_subscribed_fasp
    announce_trends_to_subscribed_fasp
  end

  def rollback_rate_limit
    return unless @rate_limit_recorded

    RateLimiter.new(account, family: :statuses).rollback!
    @rate_limit_recorded = false
  rescue StandardError
    nil
  end

  def record_rate_limit
    RateLimiter.new(account, family: :statuses).record!
    @rate_limit_recorded = true
  end

  def after_update_commit
    trigger_update_webhooks if local?
    announce_updated_content_to_subscribed_fasp
  end

  def prepare_contents
    text&.strip!
    spoiler_text&.strip!
  end

  def set_reblog
    return unless reblog?

    target = @reblog || Status.find_by(id: reblog_of_id)
    return unless target&.reblog?

    self.reblog_of_id = target.reblog_of_id
    remove_instance_variable(:@reblog) if defined?(@reblog)
  end

  def set_conversation
    self.thread = thread.reblog if thread&.reblog?

    self.reply = !(in_reply_to_id.nil? && thread.nil?) unless self[:reply]

    if reply? && !thread.nil?
      self.in_reply_to_account_id = carried_over_reply_to_account_id
      self.conversation_id = thread.conversation_id if conversation_id.nil?
    elsif conversation_id.nil?
      @built_conversation ||= Conversation.new
    end
  end

  def carried_over_reply_to_account_id
    if thread.account_id == account_id && thread.reply?
      thread.in_reply_to_account_id
    else
      thread.account_id
    end
  end

  def update_conversation
    return if reply? || conversation.nil? || conversation.parent_status_id.present?

    conversation.set_root!(self)
  end

  def set_visibility
    self.visibility = reblog&.visibility || (account&.locked? ? :private : :public)
  end

  def set_local
    self.local = account.local? if account
  end

  def set_poll_id
    update_column(:poll_id, @preloadable_poll.id)
  end

  def store_uri
    return unless uri.nil?

    local_uri = ActivityPub::TagManager.instance.uri_for(self)
    # Join an active write when present. After a quote commit this single
    # statement uses PostgreSQL autocommit, like stock update_column.
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      StatusGraphQueries::UpdateStatusUri.call(db, id: id, uri: local_uri)
    end
    self.uri = local_uri
    sync_saved_snapshot!(:uri)
  end

  def update_statistics
    return unless distributable?

    ActivityTracker.increment('activity:statuses:local')
  end

  def increment_counter_caches
    return if direct_visibility?

    # The stock callbacks commit the account increment before touching a
    # related status. A related counter failure must not undo the post.
    account&.increment_count!(:statuses_count, status_created_at: created_at)
    reblog&.increment_count!(:reblogs_count) if reblog?
    thread&.increment_count!(:replies_count) if in_reply_to_id && distributable?
  end

  def destroy_favourite_entries
    FavouriteRepository.destroy_for_status(self)
  end

  def destroy_bookmark_entries
    BookmarkRepository.destroy_for_status(self)
  end

  def decrement_counter_caches(db, transaction)
    return if direct_visibility?

    stat = StatusGraphQueries::DecrementAccountStatusCount.call(db, account_id: account_id)
    preload_written_account_stat(stat, transaction)
    adjust_related_status_counters(db, StatusGraphQueries::DecrementStatusStatCount)
  end

  def preload_written_account_stat(row, transaction)
    author = @account
    return unless row && author.respond_to?(:preload_account_stat)

    transaction.after_commit { author.preload_account_stat(AccountStat.instantiate(row.to_h)) }
  end

  def adjust_related_status_counters(db, query)
    if reblog_of_id
      query.call(db, status_id: reblog_of_id, replies_delta: 0, reblogs_delta: 1)
      @reblog.reset_status_stat if @reblog.respond_to?(:reset_status_stat)
    end
    return unless in_reply_to_id && distributable?

    query.call(db, status_id: in_reply_to_id, replies_delta: 1, reblogs_delta: 0)
    @thread.reset_status_stat if @thread.respond_to?(:reset_status_stat)
  end

  def trigger_create_webhooks
    TriggerWebhookWorker.perform_async('status.created', 'Status', id)
  end

  def trigger_update_webhooks
    TriggerWebhookWorker.perform_async('status.updated', 'Status', id)
  end

  def validate_visibility_value
    unless visibility_value.is_a?(Integer) && visibility_value >= 0 && visibility_value < VISIBILITIES.size
      errors.add(:visibility, :inclusion)
    end
    return unless reblog? && [3, 4].include?(visibility_value)

    errors.add(:visibility, :exclusion)
  end

  def validate_uri_uniqueness
    return if local?

    if uri.blank?
      errors.add(:uri, :blank)
      return
    end

    existing = self.class.read { |db| StatusGraphQueries::FindStatusByUri.call(db, uri: uri) }
    errors.add(:uri, :taken) if existing && existing.id != id
  end

  def validate_text_presence
    return if text.present? || with_media? || reblog? || with_quote?

    errors.add(:text, :blank)
  end

  def validate_reblog_uniqueness
    return unless account_id && reblog_of_id

    exists = self.class.read do |db|
      StatusGraphQueries::ReblogExists.call(db, account_id: account_id, reblog_of_id: reblog_of_id, exclude_id: id || 0)
    end
    errors.add(:reblog, :taken) if exists
  end

  def downgrade_quote_policy
    self.quote_approval_policy = 0
  end

  def adjust_count!(key, delta)
    return unless persisted?
    return Quotes::Counter.call(self, delta) if key == :quotes_count

    self.class.write do |db|
      case key
      when :favourites_count
        Favourites::Queries::ChangeStat.call(db, status_id: id, delta: delta, local: local?, cap: StatusStat::MAX_UNTRUSTED_COUNT, now: Time.now.utc.floor(6))
      when :reblogs_count, :replies_count
        query = delta.positive? ? StatusGraphQueries::IncrementStatusStatCount : StatusGraphQueries::DecrementStatusStatCount
        query.call(db, status_id: id, replies_delta: key == :replies_count ? 1 : 0, reblogs_delta: key == :reblogs_count ? 1 : 0)
      else
        raise ArgumentError, "Unsupported status counter #{key.inspect}"
      end
    end
    reset_status_stat
  end

  def build_poll_from_attributes
    attrs = @poll_attributes.to_h.transform_keys(&:to_sym)
    poll_account = attrs.delete(:account) || account
    attrs[:account_id] ||= poll_account&.id || account_id
    attrs[:status_id] = id
    @preloadable_poll = Poll.new(attrs, account: poll_account, status: self)
  end

  def validate_text_presence_placeholder; end
end
