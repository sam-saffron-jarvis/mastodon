# frozen_string_literal: true

# Standalone writer for plain local roots (optionally with a completed local
# photo or an API poll) and plain replies to a visible local root. Other shapes use Rails.
class PostStatusService::StandalonePlainCreation
  Queries = NativeStatusCreationQueries
  INPUTS = %i(text media_attachments ordered_media_attachment_ids sensitive spoiler_text visibility language application rate_limit quote_approval_policy thread poll_attributes).freeze
  POLL_INPUTS = %w(account expires_in hide_totals multiple options voters_count).freeze
  POLL_COLUMNS = %w(account_id cached_tallies created_at expires_at hide_totals id last_fetched_at lock_version multiple options status_id updated_at voters_count votes_count).freeze
  STATUS_STAT_COLUMNS = %w(created_at favourites_count id quotes_count reblogs_count replies_count status_id untrusted_favourites_count untrusted_reblogs_count updated_at).freeze
  MEDIA_COLUMNS = %w(account_id blurhash created_at description file_content_type file_file_name file_file_size file_meta
                    file_storage_schema_version file_updated_at id processing remote_url scheduled_status_id shortcode status_id
                    thumbnail_content_type thumbnail_file_name thumbnail_file_size thumbnail_remote_url thumbnail_storage_schema_version
                    thumbnail_updated_at type updated_at).freeze
  PHOTO_TYPES = %w(image/jpeg image/png image/webp).freeze
  private_constant :Queries, :INPUTS, :POLL_INPUTS, :POLL_COLUMNS, :STATUS_STAT_COLUMNS, :MEDIA_COLUMNS, :PHOTO_TYPES

  def self.supported?(account, attributes)
    return false unless writer_available? && supported_account?(account)

    text = attributes[:text]
    return false unless attributes[:visibility].to_s == 'public' && text.is_a?(String)
    parent = attributes[:thread]
    if parent.nil?
      return false if Account::MENTION_RE.match?(text) || Extractor.extract_urls_with_indices(text).any?
    else
      return false unless plain_reply_text?(text) && reply_parent?(parent) && reply_stat_schema?
    end
    return false unless attributes[:media_attachments] == [] && attributes[:ordered_media_attachment_ids] == []
    return false unless attributes.keys.all? { |key| INPUTS.include?(key) }
    return false if attributes.key?(:poll_attributes) && !poll_supported?(attributes[:poll_attributes], account, text)

    creation_schema?
  end

  def self.reply_candidate?(account)
    writer_available? && supported_account?(account) && creation_schema? && reply_stat_schema? &&
      Account.connection_pool.equal?(Status.connection_pool) && Account.current_scope.nil? && !Account.default_scopes?
  end

  def self.reply_parent?(parent)
    parent.instance_of?(Status) && parent.persisted? && !parent.has_changes_to_save? && !parent.marked_for_destruction? &&
      parent.local? && parent.public_visibility? && !parent.reply? && !parent.reblog? && !parent.discarded? &&
      !parent.association(:status_stat).loaded? && !parent.association(:status_stat).target
  end

  def self.plain_reply_text?(text)
    text.is_a?(String) && text.valid_encoding? && !text.match?(%r{[#@:/]}) && !Account::MENTION_RE.match?(text) &&
      Extractor.extract_hashtags(text).empty? && Extractor.extract_urls_with_indices(text).empty?
  end

  def self.writer_available?
    return false if Status.respond_to?(:plain_record?) && Status.plain_record?
    return false unless defined?(ActiveRecord) && ActiveRecord.respond_to?(:default_timezone)

    HomeTimelineDatabase.direct_available? && ActiveRecord.default_timezone == :utc &&
      !Chewy.enabled? && !Mastodon::Feature.fasp_enabled? && !DatabaseHelper.replica_enabled? &&
      ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes &&
      !ApplicationRecord.connection_pool.active_connection?
  end

  def self.supported_account?(account)
    account.instance_of?(Account) && account.persisted? && account.local? && !account.unavailable? && !account.has_changes_to_save? &&
      !account.association(:statuses).loaded? && account.association(:statuses).target.blank? && !account.association(:account_stat).loaded?
  end

  def self.creation_schema?
    pool = ApplicationRecord.connection_pool
    [Status, Conversation, AccountStat].all? { |model| model.connection_pool.equal?(pool) && model.current_scope.nil? } &&
      Status.native_plain_insert_schema? && Conversation.column_names.sort == %w(created_at id parent_account_id parent_status_id updated_at uri) &&
      !Conversation.default_scopes? && !AccountStat.default_scopes?
  end

  def self.reply_stat_schema?
    Status.current_role == :writing && !Status.current_preventing_writes &&
      StatusStat.connection_pool.equal?(Status.connection_pool) && !StatusStat.current_scope && !StatusStat.default_scopes? &&
      StatusStat.primary_key == 'id' && StatusStat.column_names.sort == STATUS_STAT_COLUMNS &&
      StatusStat.record_timestamps && StatusStat.partial_updates? && !StatusStat.partial_inserts?
  end

  def self.poll_supported?(attributes, account, text)
    return false unless ApplicationRecord.current_shard == :default && Extractor.extract_hashtags(text.strip).empty?
    return false unless attributes.keys.all? { |key| POLL_INPUTS.include?(key.to_s) } && attributes[:account].equal?(account) && attributes[:voters_count] == 0
    # These explicit values cast to NULL; keep their database errors on Rails.
    return false if %i(multiple hide_totals).any? { |key| attributes.key?(key) && attributes[key].in?([nil, '']) }

    Poll.connection_pool.equal?(ApplicationRecord.connection_pool) && !Poll.current_scope && !Poll.default_scopes? && Poll.column_names.sort == POLL_COLUMNS
  end
  private_class_method :writer_available?, :supported_account?, :creation_schema?, :reply_stat_schema?, :poll_supported?

  def self.photo_supported?(account, attributes)
    return false if attributes.key?(:poll_attributes)
    return false unless attributes[:thread].nil? && HomeTimelineDatabase.status_photo_creation_writer_available? && supported?(account, attributes)
    return false if Account.current_scope || Account.default_scopes? || MediaAttachment.current_scope || MediaAttachment.default_scopes?
    return false unless [Status, Conversation, MediaAttachment].all?(&:record_timestamps) && MediaAttachment.partial_updates?
    return false unless MediaAttachment.connection_pool.equal?(Status.connection_pool) && MediaAttachment.column_names.sort == MEDIA_COLUMNS
    return false if MediaAttachment.locking_enabled? || MediaAttachment.composite_query_constraints_list != %w(id)
    return false unless Paperclip::Attachment.default_options[:storage] == :filesystem

    text = attributes[:text]
    attributes[:sensitive] == false && attributes[:spoiler_text] == '' && text.strip.present? && Extractor.extract_hashtags(text).empty?
  end

  def self.build_draft(account, attributes)
    # A nested poll builds during attribute assignment, before Status.new returns.
    return Status.new(standalone_plain_creation: true, **attributes, account:) if attributes.key?(:poll_attributes)

    Status.new(attributes.merge(account:)).tap { |draft| draft.standalone_plain_creation = true }
  end

  def initialize(account, attributes)
    @account = account
    @application = attributes[:application]
    @parent = attributes[:thread]
    @standalone_poll = attributes.key?(:poll_attributes)
    @draft = self.class.build_draft(account, attributes)
  end

  def call(photo: nil)
    return create_photo(photo) if photo

    validate_draft!
    clear_query_cache
    HomeTimelineDatabase.with_status_creation_writer do |db|
      status = persist(db)
      after_commit(db, status)
      status
    end
  end

  private

  def validate_draft!
    Antispam.new(@draft).local_preflight_check!
    raise Mastodon::Persistence::RecordInvalid, @draft unless @draft.valid?
  end

  def create_photo(photo)
    return unless eligible_photo?(photo)

    # The fresh draft has no children or add callbacks. Install the target
    # and inverse without building the Rails collection scope (which leases).
    media = @draft.association(:media_attachments)
    media.set_inverse_instance(photo)
    media.target = [photo]
    @draft.ordered_media_attachment_ids = [photo.id]
    Antispam.new(@draft).local_preflight_check!

    HomeTimelineDatabase.with_status_photo_creation_writer do |db|
      photo_updated = false
      status = persist(db, photo:) { |updated| photo_updated = updated }
      next unless status

      after_commit(db, status, photo: true)
      # Rails enrolls the status before the attachment. Only a one-row media
      # update gets the attachment's update-commit callback.
      photo.send(:reset_parent_cache) if photo_updated
      status
    end
  end

  def clear_query_cache
    ActiveRecord::Base.clear_query_caches_for_current_thread if Status.connection_pool.dirties_query_cache
  end

  def persist(db, photo: nil)
    rate_limiter = @draft.rate_limiter(@account, family: :statuses) if @draft.rate_limit?
    rate_recorded = false
    committed = commit_pending = photo_write_started = photo_updated = false
    status = db.transaction do
      if photo
        # Only a declined admission with no writes can go back to Rails.
        next unless valid_photo_draft?(photo)

        clear_query_cache
        photo_write_started = true
      end

      conversation_id = @draft.conversation_id
      unless @parent
        conversation_time = Time.now.utc.floor(6)
        conversation_id = Queries::InsertRootConversation.call(db, created_at: conversation_time, updated_at: conversation_time)
      end
      row = insert_status(db, conversation_id, photo)
      if rate_limiter
        rate_limiter.record!
        rate_recorded = true
      end
      if photo
        status = hydrate(row, conversation_time, conversation_time)
        photo_updated = attach_photo(db, status, photo)
        clear_query_cache
      elsif @standalone_poll && @draft.association_cached?(:poll) && @draft.poll
        poll_row = persist_poll(db, row.id)
      end
      unless @parent
        linked_at = Time.now.utc.floor(6)
        Queries::LinkRootConversation.variant(:timestamp).call(db, id: conversation_id, parent_status_id: row.id, parent_account_id: @account.id, updated_at: linked_at)
      end
      if photo
        status.conversation.updated_at = linked_at
        status.conversation.clear_attribute_changes([:updated_at])
      else
        status = hydrate(row, conversation_time, linked_at, poll_row:)
      end
      commit_pending = true if photo
      status
    end
    committed = true
    yield photo_updated if block_given?
    status
  rescue Qsql::TransactionRolledBack
    commit_pending = false
    raise
  rescue PG::Error, Mastodon::Persistence::Error => e
    # An explicit server rejection of COMMIT means rollback. A lost outcome
    # does not: neither replay the post nor undo its possibly committed rate.
    error = e.is_a?(PG::Error) ? e : e.cause
    commit_pending = false if commit_pending && error.is_a?(PG::Error) && error.result && !db.pg.finished? && db.pg.status == PG::CONNECTION_OK && db.pg.transaction_status == PG::PQTRANS_IDLE
    raise
  ensure
    clear_query_cache if photo_write_started && !committed && !commit_pending
    rate_limiter.rollback! if rate_recorded && !committed && (!photo || !commit_pending)
  end

  def insert_status(db, conversation_id, photo)
    now = Time.now.utc.floor(6)
    binds = {
      account_id: @account.id, application_id: @application&.id, conversation_id:, created_at: now, updated_at: now,
      language: @draft.language, quote_approval_policy: @draft.quote_approval_policy, sensitive: @draft.sensitive,
      spoiler_text: @draft.spoiler_text, text: @draft.text, visibility: Status.visibilities.fetch(@draft.visibility),
    }
    if photo
      clear_query_cache
      Queries::InsertStandalonePlainStatus.variant(:photo).call(db, **binds, media_id: photo.id)
    elsif @parent
      Queries::InsertStandalonePlainReply.call(db, **binds, in_reply_to_id: @draft.in_reply_to_id, in_reply_to_account_id: @draft.in_reply_to_account_id)
    else
      Queries::InsertStandalonePlainStatus.call(db, **binds)
    end
  end

  def eligible_photo?(photo)
    # Stock can attach a scheduled row because the read only checks status_id.
    # Keep that case on Rails, along with other non-photo media.
    photo.scheduled_status_id.nil? && photo.remote_url == '' && photo.image? && photo.processing_complete? &&
      PHOTO_TYPES.include?(photo.file_content_type) && photo.file_file_name.present? && photo.thumbnail_file_name.nil? &&
      photo.association(:account).target.equal?(@account)
  end

  def valid_photo_draft?(photo)
    valid = @draft.valid?
    # A persisted but invalid child has special Rails autosave behavior. Do
    # not write it (or skip its association save) on the independent writer.
    return false if photo.errors.any? || photo.has_changes_to_save?

    raise Mastodon::Persistence::RecordInvalid, @draft unless valid

    true
  end

  def attach_photo(db, status, photo)
    photo.status = status
    rows = nil
    saved = photo.valid? && photo.run_callbacks(:save) do
      photo.run_callbacks(:update) do
        # Use the loaded row's dirty attributes, not the database's current
        # values, just as the association's partial update does.
        photo.updated_at = Time.now.utc unless photo.will_save_change_to_updated_at?
        unless (photo.changed_attribute_names_to_save - %w(status_id updated_at)).empty?
          raise Mastodon::Persistence::RecordInvalid, @draft
        end
        rows = update_photo(db, photo)
        photo.changes_applied
        # Even if the row disappeared, Rails treats 0 as a successful save
        # and continues synchronous callbacks with the loaded object.
        true
      end
    end
    unless saved
      @draft.errors.add(:media_attachments, :invalid)
      raise Mastodon::Persistence::RecordInvalid, @draft
    end
    status.association(:media_attachments).target = [photo]
    rows == 1
  end

  def update_photo(db, photo)
    clear_query_cache
    binds = { id: photo.id_in_database, status_id: photo.status_id }
    if photo.will_save_change_to_updated_at?
      Queries::AttachPhoto.variant(:timestamp).call(db, **binds, updated_at: photo.updated_at.getutc.floor(6))
    else
      Queries::AttachPhoto.call(db, **binds)
    end
  end

  # Rails records the rate limit first, autosaves the nested poll, and only then
  # runs Status#set_poll_id (update_column, without changing updated_at).
  def persist_poll(db, status_id)
    poll = @draft.poll
    now = Time.now.utc.floor(6)
    Queries::InsertStandalonePoll.call(
      db, account_id: @account.id, status_id:, created_at: now, updated_at: now,
      options: poll.options, cached_tallies: poll.cached_tallies, expires_at: poll.expires_at.getutc.floor(6),
      multiple: poll.multiple, hide_totals: poll.hide_totals, voters_count: poll.voters_count, votes_count: poll.votes_count
    ).tap { |row| Queries::LinkStandalonePoll.call(db, id: status_id, poll_id: row.id) }
  end

  def hydrate(row, conversation_time, linked_at, poll_row: nil)
    attributes = row.to_h.stringify_keys
    attributes['poll_id'] = poll_row.id if poll_row
    status = Status.instantiate(attributes)
    status.association(:account).target = @account
    status.association(:application).target = @application
    if @parent
      status.association(:thread).target = @parent
    else
      root = Conversation.instantiate('id' => row.conversation_id, 'uri' => nil, 'parent_status_id' => status.id,
                                      'parent_account_id' => @account.id, 'created_at' => conversation_time, 'updated_at' => linked_at)
      root.association(:parent_status).target = status
      root.association(:parent_account).target = @account
      status.association(:conversation).target = root
    end
    hydrate_poll(status, poll_row) if poll_row
    status
  end

  def hydrate_poll(status, row)
    # Leave the serializer's separate preloadable_poll association to load the
    # committed row in the usual way. Dispatch sees the autosaved child's time,
    # which Rails has not yet truncated to the persisted precision.
    poll = Poll.instantiate(row.to_h.stringify_keys.merge('expires_at' => @draft.poll.expires_at))
    poll.association(:account).target = @account
    poll.association(:status).target = status
    status.association(:poll).target = poll
  end

  # Preserve the model's create-commit order. FASP and Chewy use the Rails
  # path above; distribution and other service-level work still run later.
  def after_commit(db, status, photo: false)
    TriggerWebhookWorker.perform_async('status.created', 'Status', status.id)
    clear_query_cache if photo
    Queries::IncrementAccountStatusCount.call(db, account_id: @account.id, status_created_at: status.created_at.utc.floor(6))
    increment_parent_replies(db) if @parent
    uri = ActivityPub::TagManager.instance.uri_for(status)
    status[:uri] = uri
    status.clear_attribute_changes([:uri])
    clear_query_cache if photo
    Queries::StoreLocalUri.call(db, id: status.id, uri:)
    ActivityTracker.increment('activity:statuses:local')
  end

  def increment_parent_replies(db)
    row = Queries::ParentStatusStat.call(db, status_id: @parent.id)
    stat = row ? StatusStat.instantiate(row.to_h.stringify_keys) : StatusStat.new(status_id: @parent.id)
    stat.association(:status).target = @parent
    stat.replies_count += 1 # The stock getter clamps a negative stored count to zero.
    return unless stat.valid? # Also applies StatusStat's stock untrusted-count clamps.

    now = Time.now.utc
    ActiveRecord::Base.clear_query_caches_for_current_thread if StatusStat.connection_pool.dirties_query_cache
    # The read above is outside this write transaction. Preserve stock's race
    # boundaries (including a possible first-insert conflict), without retrying.
    db.transaction do
      if row
        stat.updated_at = now
        changes = stat.changes_to_save.transform_values(&:last).symbolize_keys
        changes[:updated_at] = changes[:updated_at].utc.floor(6) if changes.key?(:updated_at)
        Queries::UpdateParentStatusStat.variant(*(changes.keys - [:replies_count])).call(db, id: stat.id, **changes)
      else
        binds = stat.attributes.symbolize_keys.except(:id, :created_at, :updated_at)
        Queries::InsertParentStatusStat.call(db, **binds, now: now.floor(6))
      end
    end
  end
end
