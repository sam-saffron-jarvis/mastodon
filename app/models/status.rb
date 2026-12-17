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

# A draft or a hydrated post. Posting::Insert owns publication; edits never
# save the graph. Readers can preload graph members or resolve them lazily.
class Status
  include StatusGraph::Record
  include Redisable
  include Status::SearchConcern

  VISIBILITIES = %w(public unlisted private direct limited).freeze
  MEDIA_ATTACHMENTS_LIMIT = 4
  REAL_TIME_WINDOW = 6.hours

  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new
  I = ActiveModel::Type::Integer.new(limit: 8)
  IA = StatusGraph::Record::IntegerArrayType.new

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

  alias_method :visibility_value, :visibility

  attr_accessor :override_timestamps

  def visibility
    VISIBILITIES[visibility_value] if visibility_value && visibility_value >= 0
  end

  def visibility=(value)
    self[:visibility] = if value.is_a?(String) || value.is_a?(Symbol)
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

  def should_fetch_replies?
    FederationReplies::FetchPolicy.due?(local: local?, distributable: distributable?, created_at:, fetched_replies_at:)
  end

  alias sign? distributable?
  def hidden? = !distributable?

  validate :validate_visibility_value
  validate :validate_uri_uniqueness
  validate :validate_text_presence
  validates_with StatusLengthValidator
  validates_with DisallowedHashtagsValidator
  validate :validate_reblog_uniqueness, if: :reblog?

  before_validation :prepare_contents, if: :local?
  before_validation :set_reblog, if: :new_record?
  before_validation :set_conversation, if: :new_record?
  before_validation :set_local, if: :new_record?
  before_validation :set_visibility, if: -> { visibility_value.nil? }
  before_validation :downgrade_quote_policy, if: -> { local? && !distributable? }

  attr_writer :media_attachment_ids

  # A nested poll needs the complete draft, irrespective of argument order.
  def initialize(attributes = nil, **options)
    values = (attributes || {}).to_h.symbolize_keys.merge(options)
    poll = values.delete(:poll_attributes)
    super(values)
    self.poll_attributes = poll if poll.present?
  end

  def sensitive?
    !!self[:sensitive]
  end

  def spoiler_text?
    self[:spoiler_text].present?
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
    return if attributes.blank?

    attrs = attributes.to_h.symbolize_keys
    poll_account = attrs.delete(:account) || account
    attrs[:account_id] ||= poll_account&.id || account_id
    attrs[:status_id] = id
    @preloadable_poll = Poll.new(attrs, account: poll_account, status: self)
  end

  def status_stat
    return @status_stat if defined?(@status_stat) && @status_stat

    @status_stat = (id && StatusStat.for_status(id)) || StatusStat.new(status: self)
  end

  def preload_status_stat(stat)
    @status_stat = stat
    self
  end

  def reset_status_stat
    @status_stat = nil
  end

  def mentions
    @mentions ||= Posting::Mentions.for_status(self)
  end

  def preload_mentions(records)
    @mentions = Array(records).dup
    self
  end

  def build_mention(account:, silent: false)
    mention = Mention.new(account: account, status: self, silent: silent)
    mentions << mention
    preload_active_mentions(mentions.reject(&:silent?))
    mention
  end

  def active_mentions
    @active_mentions ||= if persisted?
                           self.class.read { |db| StatusGraphQueries::ActiveMentionsForStatus.call(db, status_id: id) }
                             .map { |row| Mention.instantiate(row.to_h).preload_status(self) }
                         else
                           []
                         end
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
    @active_mentions = Array(records).dup
    self
  end

  def media_attachments
    @media_attachments ||= if persisted?
                             self.class.read { |db| StatusGraphQueries::MediaForStatus.call(db, status_id: id) }
                               .map { |row| MediaAttachment.instantiate(row.to_h).preload_status(self) }
                           else
                             []
                           end
  end

  def preload_draft_media_attachment(media)
    attachments = media_attachments
    attachments << media unless attachments.include?(media)
  end

  def preload_media_attachments(records)
    @media_attachments = Array(records).dup
    self
  end

  def media_attachments=(records)
    preload_media_attachments(records)
  end

  def attach_media(media)
    media_attachments << media
    if media.id
      media.status_id = id if id
      media.preload_status(self)
      MediaAttachment.attach_to_status([media.id], id) if persisted?
    end
    media
  end

  def media_attachments_loaded?
    defined?(@media_attachments) ? true : false
  end

  def add_tag(tag)
    return tag if tags.include?(tag)

    Posting::Tags.add(id, tag) if persisted?
    tags << tag
    tag
  end

  def tags
    @tags ||= if persisted?
                self.class.read { |db| StatusGraphQueries::TagsForStatus.call(db, status_id: id) }
                  .map { |row| Tag.instantiate(row.to_h) }
              else
                []
              end
  end

  def preload_tags(records)
    @tags = Array(records).dup
    self
  end

  def tags=(records)
    records = Array(records)
    previous = tags
    preload_tags(records)
    Posting::Tags.replace(id, previous:, current: records) if persisted?
    self
  end

  def tagged_objects
    @tagged_objects ||= if persisted?
                          self.class.read { |db| StatusGraphQueries::TaggedObjectsForStatus.call(db, status_id: id) }
                            .map { |row| TaggedObject.from_row(row.to_h).preload_status(self) }
                        else
                          []
                        end
  end

  def preload_tagged_objects(records)
    @tagged_objects = Array(records).dup
    self
  end

  def quote
    return @quote if defined?(@quote) && !@quote&.destroyed?
    return unless persisted?

    @quote = Quote.find_by(status_id: id)
    @quote&.preload_status(self)
  end

  def preload_quote(record)
    @quote = record
    self
  end

  def quote=(record)
    @pending_quote = record
    preload_quote(record)
  end

  def preview_cards_status
    return @preview_cards_status if defined?(@preview_cards_status)

    @preview_cards_status = id && PreviewCardsStatus.for_status(id)
  end

  def preload_preview_cards_status(record)
    @preview_cards_status = record
    self
  end

  def preview_card
    preview_cards_status&.preview_card&.tap { |x| x.original_url = preview_cards_status.url }
  end

  def reset_preview_card!
    self.class.read { |db| StatusGraphQueries::DeletePreviewCardsStatus.call(db, status_id: id) }
    @preview_cards_status = nil
  end

  def owned_conversation
    return @owned_conversation if defined?(@owned_conversation)

    @owned_conversation = if id
                            row = self.class.read { |db| StatusGraphQueries::ConversationByParentStatus.call(db, parent_status_id: id) }
                            row && Conversation.instantiate(row.to_h.stringify_keys)
                          end
  end

  def edited?
    edited_at.present?
  end

  def edits
    return [] unless persisted?

    self.class.read { |db| StatusGraphQueries::StatusEditsForStatus.call(db, status_id: id) }
      .map { |row| StatusEdit.from_row(row.to_h).preload_status(self) }
  end

  def reblogs
    Reblogs::Removal.kept_boosts_for(id)
  end

  def self_reply_ids_and_uris(limit)
    Status.read do |db|
      StatusGraphQueries::SelfRepliesForStatus.call(db, account_id: account_id, status_id: id, limit: limit)
    end
  end

  def reply_account_ids
    @reply_account_ids ||= id ? self.class.read { |db| StatusGraphQueries::ReplyAccountIdsForStatus.call(db, status_id: id) } : []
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
    @reported ||= Report.retains_status_evidence?(target_account_id: account_id, status_id: id)
  end

  def emojis(source: nil)
    return @emojis if defined?(@emojis)

    @emojis = StatusContent.emojis(self, source:)
  end

  def ordered_media_attachments
    StatusContent.ordered_media(media_attachments, ordered_media_attachment_ids)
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
    Quotes::Approval.for_account(self, other_account, quote_interaction_policy, follow_source:)
  end

  # --- class methods ---

  class << self
    def find_one(id)
      cast = cast_id(id)
      row = cast && read { |db| StatusGraphQueries::FindStatus.call(db, id: cast) }
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id.inspect}"
    end

    def find_including_discarded(id)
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

    def find_for_account(account_id, id)
      cast = cast_id(id)
      return unless cast

      row = read { |db| StatusGraphQueries::StatusByAccountAndId.call(db, account_id:, id: cast) }
      instantiate(row.to_h) if row
    end

    def find_for_account!(account_id, id)
      find_for_account(account_id, id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id.inspect}")
    end

    def find_including_discarded!(id)
      find_including_discarded(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id.inspect}")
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
      read { |db| StatusGraphQueries::CountKeptAccountStatuses.call(db, account_id: account_id) }
    end

    def latest_for_account(account_id)
      account_feed_statuses(account_id, limit: 1).first
    end

    def count
      read { |db| StatusGraphQueries::CountStatuses.call(db) }
    end

    def selectable_visibilities = VISIBILITIES.first(3)

    def latest_kept_boost
      row = read { |db| StatusGraphQueries::LatestKeptBoost.call(db) }
      instantiate(row.to_h) if row
    end

    def recent_public_posts_for_email(limit:)
      read { |db| StatusGraphQueries::RecentPublicPostsForEmail.call(db, limit:) }.map { |row| instantiate(row.to_h) }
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

    def account_feed_statuses(account_id, limit:, visibilities: nil)
      query = StatusGraphQueries::AccountFeedStatuses
      binds = { account_id:, limit: }
      if visibilities
        query = query.variant(:visibilities)
        binds[:visibilities] = visibilities.map { |v| v.is_a?(Integer) ? v : VISIBILITIES.index(v.to_s) }
      end
      read { |db| query.call(db, **binds) }.map { |row| instantiate(row.to_h) }
    end
  end

  # --- persistence ---

  # Graph construction may persist a new parent. An existing post must go
  # through the operation that owns the change, never a graph-wide save.
  def save!(validate: true)
    Posting::Insert.call(self, validate:)
  end

  def prepare_draft!(validate: true)
    raise ArgumentError, 'expected a status draft' unless new_record? && !destroyed?

    now = Time.now.utc
    self.created_at ||= now
    self.updated_at ||= now
    self.reply ||= false
    self.sensitive ||= false
    self.spoiler_text ||= ''
    self.text ||= ''
    self.quote_approval_policy ||= 0
    raise Mastodon::Persistence::RecordInvalid, self if validate && !valid?
  end

  def insert_draft!(db, defer_quote: false, transaction: nil)
    @pending_quote = nil if defer_quote
    persist_status_associations!(db)
    assign_attributes(Posting::Rows.insert(db, self).to_h)
    mark_persisted
    persist_children(db, transaction)
    conversation&.set_root!(db, self) unless reply?
    @previously_new_record = true
    self
  end

  def accept_revision!(row)
    raise Mastodon::Persistence::RecordNotFound, "Couldn't update Status with 'id'=#{id}" unless row

    @previously_new_record = false
    assign_attributes(row.to_h)
    invalidate_stale_associations
    mark_persisted
  end

  def persist_pending_quote!(quote)
    quote.status = self
    quote.save!
    @pending_quote = nil
  end

  def restore_quote_draft!(quote, id:, conversation_id:)
    self.id = id
    self.conversation_id = conversation_id
    @conversation = nil unless conversation_id
    @saved_snapshot = nil
    mark_new_record
    quote.id = nil
    quote.status = self
    quote.mark_new_record
    self.quote = quote
  end

  def record_stored_uri!(uri)
    self.uri = uri
    @saved_snapshot['uri'] = self.uri.dup
  end

  def discard
    Posting::Discard.call(self)
  end

  def discard!
    discard || raise(Mastodon::Persistence::RecordNotDestroyed, 'Status was not discarded')
  end

  def record_discard!(at)
    self.deleted_at = self.updated_at = at
    @saved_snapshot['deleted_at'] = @saved_snapshot['updated_at'] = at
  end

  def destroy
    Posting::Destroy.call(self)
  end

  def refresh_for_destruction!(row)
    assign_attributes(row.to_h)
    invalidate_stale_associations
  end

  # Counter cleanup must refresh only already-loaded objects; no extra reads.
  def loaded_author = @account
  def loaded_reblog = @reblog
  def loaded_thread = @thread

  def delete
    if persisted?
      # Antispam assigns a synthetic response ID before deleting the stored row.
      # Like a raw delete, this must not run destroy callbacks or rewrite the response.
      self.class.write do |db|
        Posting::Queries::DeleteStatus.call(db, id: @saved_snapshot.fetch('id'), author: @saved_snapshot.fetch('account_id'))
      end
    end

    mark_destroyed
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

  def stored_identity?(row)
    persisted? && id == @saved_snapshot['id'] && account_id == @saved_snapshot['account_id'] &&
      row.id == id && row.account_id == account_id
  end

  # A late inbox delivery is ignored if the post changed hands or vanished.
  # An interactive edit of the same stale post must fail instead.
  def lock_for_edit(db)
    row = StatusGraphQueries::LockStatus.call(db, id:)
    hydrate_persisted_row(row) if row && !row.deleted_at && stored_identity?(row)
  end

  def lock_for_edit!(db)
    lock_for_edit(db) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{id}")
  end

  def reset_association_caches_for_reload
    %i[@account @in_reply_to_account @application @conversation @thread @reblog @preloadable_poll @owned_poll
       @quote @status_stat @media_attachments @tags @mentions @active_mentions @tagged_objects @trend
       @preview_cards_status @media_attachment_ids @pending_quote @reply_account_ids @emojis @reported].each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
  end
  private :reset_association_caches_for_reload

  def previously_new_record?
    persisted? && @previously_new_record == true
  end

  def reset_media_attachments
    remove_instance_variable(:@media_attachments) if defined?(@media_attachments)
    self
  end

  private

  def hydrate_persisted_row(row)
    reset_association_caches_for_reload
    assign_attributes(row.to_h)
    mark_persisted
    @previously_new_record = false
    errors.clear
    self
  end

  def invalidate_stale_associations
    remove_instance_variable(:@account) if defined?(@account) && @account&.id != account_id
    remove_instance_variable(:@application) if defined?(@application) && @application&.id != application_id
    remove_instance_variable(:@conversation) if defined?(@conversation) && @conversation&.id != conversation_id
    remove_instance_variable(:@in_reply_to_account) if defined?(@in_reply_to_account) && @in_reply_to_account&.id != in_reply_to_account_id
    remove_instance_variable(:@thread) if defined?(@thread) && @thread&.id != in_reply_to_id
    remove_instance_variable(:@reblog) if defined?(@reblog) && @reblog&.id != reblog_of_id
    return unless defined?(@preloadable_poll) && @preloadable_poll&.id != poll_id

    remove_instance_variable(:@preloadable_poll)
    remove_instance_variable(:@owned_poll) if defined?(@owned_poll)
  end

  def persist_status_associations!(db = nil)
    # A draft may hold an association that was assigned while unsaved and
    # has just received its ID through another graph write. Copy that ID to
    # the draft rather than treating the old, nil foreign key as authoritative.
    @conversation ||= Conversation.new unless conversation_id || thread
    if db && @conversation && !@conversation.persisted?
      persist_belongs_to_records!([@account, @application, @in_reply_to_account, @thread, @reblog])
      @conversation.save!(db:)
    else
      persist_belongs_to_records!([@account, @application, @in_reply_to_account, @thread, @reblog, @conversation])
    end
    self.account_id = @account.id if @account&.id
    self.application_id = @application.id if @application&.id
    self.in_reply_to_account_id = @in_reply_to_account.id if @in_reply_to_account&.id
    self.in_reply_to_id = @thread.id if @thread&.id
    self.reblog_of_id = @reblog.id if @reblog&.id
    self.conversation_id ||= @conversation&.id || @thread&.conversation_id
  end

  # The poll is inserted after its parent. Only its foreign key changes
  # after the row snapshot; don't duplicate the whole post a second time.
  def persist_poll(db, poll, transaction = nil)
    return unless poll && (!poll.persisted? || poll.status_id.nil?)

    poll.account_id ||= account_id
    poll.status_id = id
    if transaction
      poll.save!(db:, transaction:)
    else
      poll.save!
    end
    self.poll_id = poll.id
    StatusGraphQueries::UpdateStatusPollId.call(db, id:, poll_id:)
    @saved_snapshot['poll_id'] = poll_id
  end

  def persist_children(db, transaction = nil)
    attachment_ids = @media_attachment_ids
    @media_attachment_ids = nil if attachment_ids.present?
    Posting::Media.persist_for_status(db, self, attachment_ids:, attachments: @media_attachments, transaction:)
    Posting::Mentions.persist_assigned(self, @mentions.reject(&:destroyed?), db:) if @mentions
    Posting::TaggedCollections.attach(db, id, @tagged_objects) if @tagged_objects
    persist_poll(db, @preloadable_poll, transaction)
    persist_pending_quote!(@pending_quote) if @pending_quote
    @tags&.each { |tag| Posting::Tags.link(db, id, tag) unless tag.destroyed? }
  end

  def prepare_contents
    text&.strip!
    spoiler_text&.strip!
  end

  def set_reblog
    return unless reblog?

    original_id = Reblogs::Target.redirect_id(reblog_of_id, target: @reblog)
    return unless original_id

    self.reblog_of_id = original_id
    remove_instance_variable(:@reblog) if defined?(@reblog)
  end

  def set_conversation
    Posting::DraftConversation.prepare(self)
  end

  def set_visibility
    self.visibility = reblog&.visibility || (account&.locked? ? :private : :public)
  end

  def set_local
    self.local = account.local? if account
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

    errors.add(:uri, :taken) if Posting::FederatedUri.taken?(uri, excluding: id)
  end

  def validate_text_presence
    return if text.present? || with_media? || reblog? || with_quote?

    errors.add(:text, :blank)
  end

  def validate_reblog_uniqueness
    errors.add(:reblog, :taken) if Reblogs::Target.taken?(account_id:, reblog_of_id:, excluding: id)
  end

  def downgrade_quote_policy
    self.quote_approval_policy = 0
  end
end
