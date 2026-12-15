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
    @account       = account
    @options       = options
    @text          = @options[:text] || ''
    @in_reply_to   = @options[:thread]
    @quoted_status = @options[:quoted_status]

    preprocess_attributes!

    with_idempotency do
      validate_media!
      @status = if scheduled?
                  schedule_status!
                else
                  Posting::Create.call(@account, status_attributes, allowed_mentions: @options[:allowed_mentions],
                                         quoted_status: @quoted_status, visibility: @visibility)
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

  private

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
    draft = Status.new(status_attributes, account: @account)
    if @options[:allowed_mentions] || (@quoted_status && @visibility.to_s == 'direct')
      ProcessMentionsService.new.call(draft)
      Posting::Create.validate_mentions!(draft, allowed_mentions: @options[:allowed_mentions], quoted_status: @quoted_status, visibility: @visibility)
    end
    Quotes::Draft.attach(draft, @quoted_status) if @quoted_status
    Antispam.new(draft).local_preflight_check!
    raise Mastodon::Persistence::RecordInvalid, draft unless draft.valid?

    draft.delete
    persist_scheduled_status!
  rescue Antispam::SilentlyDrop
    NativeScheduledStatus.unsaved(account_id: @account.id, **scheduled_status_attributes)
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

  def postprocess_status!
    process_hashtags_service.call(@status)
    Trends.tags.register(@status)
    LinkCrawlWorker.perform_async(@status.id)
    DistributionWorker.perform_async(@status.id)
    process_email_subscriptions!
    ActivityPub::DistributionWorker.perform_async(@status.id)
    poll = @status.poll
    PollExpirationNotifyWorker.perform_at(poll.expires_at, poll.id) if poll&.expires_at
    quote = @status.quote
    ActivityPub::QuoteRequestWorker.perform_async(quote.id) if quote&.quoted_status.present? && !quote.quoted_status.local?
  end

  def process_email_subscriptions!
    return unless Rails.application.config.x.email_subscriptions && Setting.email_subscriptions &&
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

  def validate_media!
    ids = @options[:media_ids]
    @media = []
    return if ids.blank? || !ids.is_a?(Enumerable)

    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.too_many') if ids.size > Status::MEDIA_ATTACHMENTS_LIMIT

    ids = ids.map(&:to_i)
    @media = read_unattached_media(ids)
    validate_media_claim!(ids, @media)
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
    if scheduled?
      NativeScheduledStatus.find_owned!(@account.id, @idempotency_duplicate)
    else
      Status.find_by!(id: @idempotency_duplicate, account_id: @account.id)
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
      options_hash[:in_reply_to_id]  = options_hash.delete(:thread)&.id
      options_hash[:application_id]  = options_hash.delete(:application)&.id
      options_hash[:quoted_status_id] = options_hash.delete(:quoted_status)&.id
      options_hash[:scheduled_at]    = nil
      options_hash[:idempotency]     = nil
      options_hash[:with_rate_limit] = false
    end
  end
end
