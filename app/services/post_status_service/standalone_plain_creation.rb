# frozen_string_literal: true

# Standalone writer for the narrow, local root text case. Unsupported requests
# still use the normal model save and all of its callbacks and associations.
class PostStatusService::StandalonePlainCreation
  Queries = NativeStatusCreationQueries
  INPUTS = %i(text media_attachments ordered_media_attachment_ids sensitive spoiler_text visibility language application rate_limit quote_approval_policy).freeze
  private_constant :Queries, :INPUTS

  def self.supported?(account, attributes)
    return false unless HomeTimelineDatabase.direct_available? && ActiveRecord.default_timezone == :utc
    return false if Chewy.enabled? || Mastodon::Feature.fasp_enabled?
    return false unless ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes
    return false if DatabaseHelper.replica_enabled? || ApplicationRecord.connection_pool.active_connection?
    return false unless account.instance_of?(Account) && account.persisted? && account.local? && !account.unavailable? && !account.has_changes_to_save?
    return false if account.association(:statuses).loaded? || account.association(:statuses).target.present? || account.association(:account_stat).loaded?
    text = attributes[:text]
    return false unless attributes[:visibility].to_s == 'public' && text.is_a?(String) && !Account::MENTION_RE.match?(text) && Extractor.extract_urls_with_indices(text).empty?
    return false unless attributes[:media_attachments] == [] && attributes[:ordered_media_attachment_ids] == []
    return false unless attributes.keys.all? { |key| INPUTS.include?(key) }

    pool = ApplicationRecord.connection_pool
    [Status, Conversation, AccountStat].all? { |model| model.connection_pool.equal?(pool) && model.current_scope.nil? } &&
      Status.native_plain_insert_schema? && Conversation.column_names.sort == %w(created_at id parent_account_id parent_status_id updated_at uri) &&
      !Conversation.default_scopes? && !AccountStat.default_scopes?
  end

  def self.build_draft(account, attributes)
    Status.new(attributes.merge(account:)).tap { |draft| draft.standalone_plain_creation = true }
  end

  def initialize(account, attributes)
    @account = account
    @application = attributes[:application]
    @draft = self.class.build_draft(account, attributes)
  end

  def call
    Antispam.new(@draft).local_preflight_check!
    # The same model validates length, text, tags, visibility, and the owner.
    # No nested children are accepted by this adapter.
    raise ActiveRecord::RecordInvalid, @draft unless @draft.valid?

    ActiveRecord::Base.clear_query_caches_for_current_thread if Status.connection_pool.dirties_query_cache
    HomeTimelineDatabase.with_status_creation_writer do |db|
      status = persist(db)
      after_commit(db, status)
      status
    end
  rescue PG::UniqueViolation => e
    raise ActiveRecord::RecordNotUnique, e.message
  end

  private

  def persist(db)
    rate_limiter = @draft.rate_limiter(@account, family: :statuses) if @draft.rate_limit?
    rate_recorded = false
    committed = false
    status = db.transaction do
      conversation_time = Time.now.utc.floor(6)
      conversation_id = Queries::InsertRootConversation.call(db, created_at: conversation_time, updated_at: conversation_time)
      now = Time.now.utc.floor(6)
      row = Queries::InsertStandalonePlainStatus.call(
        db, account_id: @account.id, application_id: @application&.id, conversation_id:, created_at: now, updated_at: now,
        language: @draft.language, quote_approval_policy: @draft.quote_approval_policy, sensitive: @draft.sensitive,
        spoiler_text: @draft.spoiler_text, text: @draft.text, visibility: Status.visibilities.fetch(@draft.visibility)
      )
      if rate_limiter
        rate_limiter.record!
        rate_recorded = true
      end
      linked_at = Time.now.utc.floor(6)
      Queries::LinkRootConversation.variant(:timestamp).call(db, id: conversation_id, parent_status_id: row.id, parent_account_id: @account.id, updated_at: linked_at)
      hydrate(row, conversation_time, linked_at)
    end
    committed = true
    status
  ensure
    rate_limiter.rollback! if rate_recorded && !committed
  end

  def hydrate(row, conversation_time, linked_at)
    status = Status.instantiate(row.to_h.stringify_keys)
    root = Conversation.instantiate('id' => row.conversation_id, 'uri' => nil, 'parent_status_id' => status.id,
                                    'parent_account_id' => @account.id, 'created_at' => conversation_time, 'updated_at' => linked_at)
    root.association(:parent_status).target = status
    root.association(:parent_account).target = @account
    status.association(:account).target = @account
    status.association(:application).target = @application
    status.association(:conversation).target = root
    status
  end

  # Preserve the model's create-commit order. FASP and Chewy use the Rails
  # path above; distribution and other service-level work still run later.
  def after_commit(db, status)
    TriggerWebhookWorker.perform_async('status.created', 'Status', status.id)
    Queries::IncrementAccountStatusCount.call(db, account_id: @account.id, status_created_at: status.created_at.utc.floor(6))
    uri = ActivityPub::TagManager.instance.uri_for(status)
    status[:uri] = uri
    status.clear_attribute_changes([:uri])
    Queries::StoreLocalUri.call(db, id: status.id, uri:)
    ActivityTracker.increment('activity:statuses:local')
  end
end
