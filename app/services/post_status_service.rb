# frozen_string_literal: true

class PostStatusService < BaseService
  include Redisable
  include Lockable
  include LanguagesHelper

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
      @media = Posting::Media.load(@account, @options[:media_ids])
      @status = if scheduled?
                  schedule_status!
                else
                  Posting::Create.call(@account, status_attributes, allowed_mentions: @options[:allowed_mentions],
                                         quoted_status: @quoted_status, visibility: @visibility)
                end
    end

    Posting::Publish.call(@status) unless scheduled?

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
    Posting::Schedule.create(@account, status_attributes, scheduled_at: @scheduled_at, options: @options) do |draft|
      if @options[:allowed_mentions] || (@quoted_status && @visibility.to_s == 'direct')
        ProcessMentionsService.new.call(draft)
        Posting::Create.validate_mentions!(draft, allowed_mentions: @options[:allowed_mentions], quoted_status: @quoted_status, visibility: @visibility)
      end
    end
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

  def poll_attributes
    return if @options[:poll].blank?

    @options[:poll].merge(account: @account, voters_count: 0)
  end

end
