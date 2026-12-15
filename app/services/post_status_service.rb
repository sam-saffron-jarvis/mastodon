# frozen_string_literal: true

class PostStatusService < BaseService
  include Redisable
  include Lockable
  include LanguagesHelper

  # How much to delay sending an e-mail about a new post, to allow grouping multiple posts
  EMAIL_DISTRIBUTION_DELAY = 5.minutes.freeze

  # If the job is not executed within this timeframe, it will lose its arguments
  EMAIL_DISTRIBUTION_TTL = 1.hour.to_i

  class UnexpectedMentionsError < StandardError
    attr_reader :accounts

    def initialize(message, accounts)
      super(message)
      @accounts = accounts
    end
  end

  class IdempotencyError < StandardError
    attr_reader :status

    def initialize(status)
      super()
      @status = status
    end
  end

  # Post a text status update, fetch and notify remote users mentioned
  # @param [Account] account Account from which to post
  # @param [Hash] options
  # @option [String] :text Message
  # @option [Status] :thread Optional status to reply to
  # @option [Status] :quoted_status Optional status to quote
  # @option [String] :quote_approval_policy Approval policy for quotes, one of `public`, `followers` or `nobody`
  # @option [Boolean] :sensitive
  # @option [String] :visibility
  # @option [String] :spoiler_text
  # @option [String] :language
  # @option [String] :scheduled_at
  # @option [Hash] :poll Optional poll to attach
  # @option [Enumerable] :media_ids Optional array of media IDs to attach
  # @option [Doorkeeper::Application] :application
  # @option [String] :idempotency Optional idempotency key
  # @option [Boolean] :with_rate_limit
  # @option [Enumerable] :allowed_mentions Optional array of expected mentioned account IDs, raises `UnexpectedMentionsError` if unexpected accounts end up in mentions
  # @return [Status]
  def call(account, options = {})
    @standalone_status = @standalone_photo = @native_quote_immediate = false
    @plain_runtime = Status.respond_to?(:plain_record?) && Status.plain_record?
    @native_plain_commit = false if @plain_runtime
    @account     = account
    @options     = options
    @text        = @options[:text] || ''
    @in_reply_to = @options[:thread]
    @quoted_status = @options[:quoted_status]
    @native_plain_commit = @options[:native_plain_commit] && @in_reply_to.nil?
    @native_plain_response = @native_plain_commit
    @media = nil

    preprocess_attributes!

    with_idempotency do
      if (photo = create_standalone_photo)
        @status = photo
      else
        validate_media! unless @media
        if scheduled?
          schedule_status!
        else
          @status = create_immediate_status
        end
      end
    end

    unless scheduled?
      postprocess_status!
      bump_potential_friendship!
    end

    @status
  rescue Antispam::SilentlyDrop, IdempotencyError => e
    e.status
  end

  def native_plain_response?
    @native_plain_response
  end

  def standalone_status?
    @standalone_status
  end

  def standalone_photo?
    @standalone_photo
  end

  def standalone_poll_created?
    @standalone_status && @options[:native_poll_commit] && @status&.poll_id.present?
  end

  private

  def create_standalone_photo
    return if @plain_runtime
    return unless @options[:native_photo_commit] && @options[:scheduled_at].nil? && !idempotency_given? && @quoted_status.nil? && @options[:allowed_mentions].nil?

    ids = @options[:media_ids]
    return unless ids.is_a?(Array) && ids.size == 1 && (ids.first.is_a?(String) || ids.first.is_a?(Integer))

    id = ids.first.to_i
    return unless id.between?(-(2**63), (2**63) - 1)

    attributes = status_attributes(media: [])
    return unless StandalonePlainCreation.photo_supported?(@account, attributes)

    validate_media!(native_photo_id: id)
    photo = @media.sole
    snapshot = photo.attributes_before_type_cast.deep_dup
    # Draft validation can mutate both objects. If the writer declines before
    # writing, use the same media snapshot on Rails, not a second eligibility read.
    attributes[:text] = attributes[:text].dup
    status = StandalonePlainCreation.new(@account, attributes).call(photo:)
    if status
      @standalone_status = @standalone_photo = true
    else
      @media = [instantiate_photo(snapshot)]
    end
    status
  end

  def create_immediate_status
    attributes = status_attributes
    if @plain_runtime
      @native_plain_commit = false
      return ImmediateCreation.call(@account, attributes, allowed_mentions: @options[:allowed_mentions],
                                    quoted_status: @quoted_status, visibility: @visibility)
    end
    if standalone_creation_requested?(attributes) && @options[:allowed_mentions].nil? && @quoted_status.nil? &&
       standalone_reply_options? && StandalonePlainCreation.supported?(@account, attributes)
      @standalone_status = true
      @native_plain_commit = true unless attributes.key?(:poll_attributes)
      StandalonePlainCreation.new(@account, attributes).call
    else
      native_quote_insert = @options[:native_quote_status_insert] && @visibility.to_s == 'public' && !@sensitive && @account.local?
      @native_quote_immediate = native_quote_insert && !@quoted_status.nil?
      ImmediateCreation.call(@account, attributes, allowed_mentions: @options[:allowed_mentions],
                             quoted_status: @quoted_status, visibility: @visibility, native_plain_commit: @native_plain_commit,
                             native_quote_status_insert: native_quote_insert)
    end
  end

  def standalone_creation_requested?(attributes)
    if attributes.key?(:poll_attributes)
      @options[:native_poll_commit] && @options[:scheduled_at].nil? && !idempotency_given? &&
        (@in_reply_to.nil? || @options[:native_plain_commit])
    else
      @options[:native_plain_commit] && (!idempotency_given? || @options[:native_keyed_create])
    end
  end

  def standalone_reply_options?
    @in_reply_to.nil? || (
      @options.values_at(:scheduled_at, :media_ids, :idempotency, :sensitive, :spoiler_text).all?(&:nil?) &&
        (@options[:poll].nil? || @options[:native_poll_commit])
    )
  end

  def preprocess_attributes!
    @sensitive    = (@options[:sensitive].nil? ? @account.user&.setting_default_sensitive : @options[:sensitive]) || @options[:spoiler_text].present?
    @text         = @options.delete(:spoiler_text) if @text.blank? && @options[:spoiler_text].present? && @quoted_status.blank?
    @visibility   = @options[:visibility] || @account.user&.setting_default_privacy
    @visibility   = :unlisted if @visibility&.to_sym == :public && @account.silenced?
    @visibility   = :private if @quoted_status&.private_visibility? && %i(public unlisted).include?(@visibility&.to_sym)
    @scheduled_at = @options[:scheduled_at]&.to_datetime
    @scheduled_at = nil if scheduled_in_the_past?
  rescue ArgumentError
    raise Mastodon::Persistence::RecordInvalid
  end

  def schedule_status!
    attributes = status_attributes
    if @plain_runtime
      draft = Status.new(attributes, account: @account)
      if @options[:allowed_mentions] || (@quoted_status && @visibility.to_s == 'direct')
        ProcessMentionsService.new.call(draft)
        ImmediateCreation.validate_mentions!(draft, allowed_mentions: @options[:allowed_mentions], quoted_status: @quoted_status, visibility: @visibility)
      end
      draft.assign_pending_quote(Quote.new(status: draft, quoted_status: @quoted_status)) if @quoted_status
      Antispam.new(draft).local_preflight_check!
      raise Mastodon::Persistence::RecordInvalid, draft unless draft.valid?

      draft.delete
      return @status = persist_scheduled_status!
    end
    standalone = standalone_schedule?(attributes)
    status_for_validation = if standalone
                              StandalonePlainCreation.build_draft(@account, attributes)
                            else
                              @account.statuses.build(attributes)
                            end
    ImmediateCreation.check_private_mention_quote!(status_for_validation, @quoted_status, @visibility)
    Antispam.new(status_for_validation).local_preflight_check!
    raise Mastodon::Persistence::RecordInvalid unless status_for_validation.valid?

    # There is nothing to autosave from the standalone draft. Only the
    # scheduled row should reach the independent writer.
    if standalone && plain_validation_draft?(status_for_validation) && HomeTimelineDatabase.scheduled_status_creation_writer_available?
      @status = NativeScheduledStatus.create_standalone!(account_id: @account.id, scheduled_at: @scheduled_at, params: scheduled_options)
    else
      # Destroy the validation draft so it cannot be persisted when its media
      # attachments are updated. Keep those updates in the Rails transaction.
      status_for_validation.destroy
      ApplicationRecord.transaction do
        @status = NativeScheduledStatus.create!(account_id: @account.id, **scheduled_status_attributes)
      end
    end
  rescue Antispam::SilentlyDrop
    @status = NativeScheduledStatus.unsaved(account_id: @account.id, **scheduled_status_attributes)
  end

  def persist_scheduled_status!
    return NativeScheduledStatus.create!(account_id: @account.id, **scheduled_status_attributes) if @media.empty?

    Status.write do |db|
      ids = @media.map(&:id)
      locked = read_unattached_media(ids, db: db)
      validate_media_claim!(ids, locked)
      @media = locked
      NativeScheduledStatus.create!(account_id: @account.id, **scheduled_status_attributes)
    end
  end

  def standalone_schedule?(attributes)
    @options[:native_plain_schedule] && !idempotency_given? && @options[:allowed_mentions].nil? && @quoted_status.nil? &&
      HomeTimelineDatabase.scheduled_status_creation_writer_available? && !Account.current_scope && !Account.default_scopes? &&
      !attributes.key?(:poll_attributes) && StandalonePlainCreation.supported?(@account, attributes) && Extractor.extract_hashtags(attributes[:text]).empty?
  end

  def plain_validation_draft?(draft)
    draft.new_record? && draft.id.nil? && !draft.destroyed? && Status.reflect_on_all_associations.none? do |reflection|
      name = reflection.name
      !%i(account application).include?(name) && draft.association_cached?(name) && draft.association(name).target.present?
    end
  end

  def postprocess_status!
    if @plain_runtime
      process_hashtags_service.call(@status)
      Trends.tags.register(@status)
      LinkCrawlWorker.perform_async(@status.id)
      DistributionWorker.perform_async(@status.id)
      process_email_subscriptions!
      ActivityPub::DistributionWorker.perform_async(@status.id)
      poll = poll_for_notification
      PollExpirationNotifyWorker.perform_at(poll.expires_at, poll.id) if poll&.expires_at
      ActivityPub::QuoteRequestWorker.perform_async(@status.quote.id) if @status.quote&.quoted_status.present? && !@status.quote&.quoted_status&.local?
      return
    end
    if @native_plain_commit || @standalone_status
      source = @standalone_status && !Status.connection_pool.active_connection? ? HomeTimelineDatabase : Qsql.source
      process_hashtags_service.call(@status, empty_tags_source: source)
    elsif @native_quote_immediate
      process_hashtags_service.call(@status, quote_reconciliation: true)
    else
      process_hashtags_service.call(@status)
    end
    Trends.tags.register(@status)
    LinkCrawlWorker.perform_async(@status.id)
    DistributionWorker.perform_async(@status.id)
    process_email_subscriptions!
    ActivityPub::DistributionWorker.perform_async(@status.id)
    preload_standalone_dispatch_children if @standalone_status
    poll = poll_for_notification
    PollExpirationNotifyWorker.perform_at(poll.expires_at, poll.id) if poll
    preload_standalone_poll_quote if standalone_poll_created?
    ActivityPub::QuoteRequestWorker.perform_async(@status.quote.id) if @status.quote&.quoted_status.present? && !@status.quote&.quoted_status&.local?
  end

  def preload_standalone_poll_quote
    association = @status.association(:quote)
    return unless NativeStatusPollRender.unloaded?(association)

    # This is the first stock quote read, after expiry was enqueued. A late
    # quote (including one attached by a dispatch hook) uses the stock loader.
    present = HomeTimelineDatabase.read_status_creation(Quote) do |db|
      NativeStatusCreationQueries::QuotePresent.call(db, status_id: @status.id)
    end
    association.target = nil if present == false
  end

  def preload_standalone_dispatch_children
    pool = Status.connection_pool
    return if pool.active_connection? || @status.poll_id || Status.current_role != :writing || Status.current_preventing_writes

    associations = %i(poll quote).to_h { |name| [name, @status.association(name)] }
    return if associations.values.any? do |association|
      model = association.klass
      association.loaded? || association.target || model.current_scope || model.default_scopes? || !model.connection_pool.equal?(pool)
    end

    result = HomeTimelineDatabase.with(connection_owner: Status) do |db|
      read_dispatch_children(db)
    end
    return unless result

    associations.each { |name, association| association.target = nil unless result.public_send(name) }
  end

  def read_dispatch_children(db)
    NativeStatusCreationQueries::DispatchChildren.call(db, status_id: @status.id)
  rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
    raise unless QsqlReadFallback.recoverable?(e, db)

    nil
  end

  def poll_for_notification
    return @status.poll if @plain_runtime
    return @status.poll unless @native_plain_commit && @status.instance_of?(Status) && @status.persisted?

    association = @status.association(:poll)
    pool = Status.connection_pool
    return @status.poll if association.loaded? || association.target || @status.poll_id || Poll.current_scope || Poll.default_scopes? || !Poll.connection_pool.equal?(pool)

    poll = if @standalone_status && !pool.active_connection?
             HomeTimelineDatabase.with(connection_owner: Status) { |db| poll_exists_on_writer?(db) }
           else
             pool.with_connection(prevent_permanent_checkout: true) do
               Qsql.source.with(connection_owner: Status) { |db| poll_exists_on_writer?(db) }
             end
           end
    return @status.poll if poll

    association.target = nil
  end

  def poll_exists_on_writer?(db)
    NativeStatusCreationQueries::PollPresent.call(db, status_id: @status.id)
  rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
    raise unless QsqlReadFallback.recoverable?(e, db)

    true
  end

  def process_email_subscriptions!
    return unless Rails.application.config.x.email_subscriptions && email_subscriptions_enabled? &&
      @status.public_visibility? && (!@status.reply? || @status.in_reply_to_account_id == @status.account_id) &&
      @status.account.user_can?(:manage_email_subscriptions) &&
      @status.account.user_email_subscriptions_enabled?

    # To allow e-mail grouping, pass the arguments via a redis set and schedule
    # a unique worker a few minutes in the future, in case the user makes subsequent
    # posts within that time window
    redis.sadd("email_subscriptions:#{@status.account_id}:next_batch", @status.id)
    redis.expire("email_subscriptions:#{@status.account_id}:next_batch", EMAIL_DISTRIBUTION_TTL)
    EmailDistributionWorker.perform_in(EMAIL_DISTRIBUTION_DELAY, @status.account_id)
  end

  def email_subscriptions_enabled?
    return Setting.email_subscriptions if @plain_runtime

    native_quote_read = @native_quote_immediate && HomeTimelineDatabase.quote_setting_reader_available?
    if native_quote_read || (@standalone_status && !Status.connection_pool.active_connection?)
      Setting['email_subscriptions', source: HomeTimelineDatabase]
    else
      Setting.email_subscriptions
    end
  end

  def validate_media!(native_photo_id: nil)
    ids = @options[:media_ids]
    if ids.blank? || !ids.is_a?(Enumerable)
      @media = []
      return
    end

    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.too_many') if ids.size > Status::MEDIA_ATTACHMENTS_LIMIT

    @media = if native_photo_id
               read_photo_snapshot(native_photo_id)
             elsif @plain_runtime
               read_unattached_media(ids.take(Status::MEDIA_ATTACHMENTS_LIMIT).map(&:to_i))
             else
               @account.media_attachments.where(status_id: nil).where(id: ids.take(Status::MEDIA_ATTACHMENTS_LIMIT).map(&:to_i))
             end

    validate_media_claim!(ids.map(&:to_i), @media)
  end

  def validate_media_claim!(ids, media)
    not_found_ids = ids - media.map(&:id)
    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.not_found', ids: not_found_ids.join(', ')) if not_found_ids.any?

    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.images_and_video') if media.size > 1 && media.any?(&:audio_or_video?)
    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.not_ready') if media.any?(&:not_processed?)
  end

  def read_unattached_media(ids, db: nil)
    return [] if ids.empty?

    query = StatusGraphQueries::UnattachedMediaForAccount
    args = { account_id: @account.id, ids: ids }
    rows = if db
             query.variant(:lock).call(db, **args)
           else
             Status.read { |reader| query.call(reader, **args) }
           end
    rows.map do |row|
      MediaAttachment.instantiate(row.to_h.stringify_keys).tap { |media| media.preload_account(@account) }
    end
  end

  def read_photo_snapshot(id)
    row = HomeTimelineDatabase.with(connection_owner: MediaAttachment) do |db|
      NativeStatusCreationQueries::FindUnattachedPhoto.call(db, id:, account_id: @account.id)
    end
    row ? [instantiate_photo(row.to_h.stringify_keys)] : []
  end

  def instantiate_photo(attributes)
    MediaAttachment.instantiate(attributes).tap do |photo|
      association = @account.association(:media_attachments)
      association.set_inverse_instance_from_queries(photo)
      association.set_strict_loading(photo)
    end
  end

  def process_hashtags_service
    ProcessHashtagsService.new
  end

  def scheduled?
    @scheduled_at.present?
  end

  def idempotency_key
    "idempotency:status:#{@account.id}:#{@options[:idempotency]}"
  end

  def idempotency_given?
    @options[:idempotency].present?
  end

  def idempotency_duplicate
    # A hit must select its response path from the stored status, not the new request.
    @native_plain_response = false
    if scheduled?
      NativeScheduledStatus.find_owned!(@account.id, @idempotency_duplicate)
    elsif @plain_runtime && !@options[:native_keyed_create]
      status = Status.find_by(id: @idempotency_duplicate)
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Status with 'id'=#{@idempotency_duplicate}" unless status && status.account_id == @account.id

      status
    elsif @options[:native_keyed_create] && (status = PlainIdempotencyHit.find(@account, @idempotency_duplicate))
      @native_plain_response = true
      status
    else
      @account.statuses.find(@idempotency_duplicate)
    end
  end

  def idempotency_duplicate?
    @idempotency_duplicate = redis.get(idempotency_key)
  end

  def with_idempotency
    return yield unless idempotency_given?

    with_redis_lock("idempotency:lock:status:#{@account.id}:#{@options[:idempotency]}") do
      raise IdempotencyError, idempotency_duplicate if idempotency_duplicate?

      yield

      redis.setex(idempotency_key, 3_600, @status.id)
    end
  end

  def scheduled_in_the_past?
    @scheduled_at.present? && @scheduled_at <= Time.now.utc
  end

  def bump_potential_friendship!
    return if !@status.reply? || @account.id == @status.in_reply_to_account_id

    ActivityTracker.increment('activity:interactions')
  end

  def status_attributes(media: @media)
    {
      text: @text,
      media_attachments: media,
      ordered_media_attachment_ids: (@options[:media_ids] || []).map(&:to_i) & media.map(&:id),
      thread: @in_reply_to,
      poll_attributes: poll_attributes,
      sensitive: @sensitive,
      spoiler_text: @options[:spoiler_text] || '',
      visibility: @visibility,
      language: valid_locale_cascade(@options[:language], @account.user&.settings&.[]('default_language'), @account.user&.locale, I18n.locale, I18n.default_locale),
      application: @options[:application],
      rate_limit: @options[:with_rate_limit],
      quote_approval_policy: @options[:quote_approval_policy],
    }.compact
  end

  def scheduled_status_attributes
    {
      scheduled_at: @scheduled_at,
      media_attachments: @media || [],
      params: scheduled_options,
    }
  end

  def poll_attributes
    return if @options[:poll].blank?

    @options[:poll].merge(account: @account, voters_count: 0)
  end

  def scheduled_options
    @options.dup.tap do |options_hash|
      # Execution hints are not persisted in scheduled post parameters.
      options_hash.delete(:native_plain_commit)
      options_hash.delete(:native_poll_commit)
      options_hash.delete(:native_plain_schedule)
      options_hash.delete(:native_quote_status_insert)
      options_hash.delete(:native_keyed_create)
      options_hash.delete(:native_photo_commit)
      options_hash[:in_reply_to_id]  = options_hash.delete(:thread)&.id
      options_hash[:application_id]  = options_hash.delete(:application)&.id
      options_hash[:quoted_status_id] = options_hash.delete(:quoted_status)&.id
      options_hash[:scheduled_at]    = nil
      options_hash[:idempotency]     = nil
      options_hash[:with_rate_limit] = false
    end
  end
end
