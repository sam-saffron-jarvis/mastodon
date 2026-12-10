# frozen_string_literal: true

# == Schema Information
#
# Table name: quotes
#
#  id                :bigint(8)        not null, primary key
#  activity_uri      :string
#  approval_uri      :string
#  legacy            :boolean          default(FALSE), not null
#  state             :integer          default("pending"), not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint(8)        not null
#  quoted_account_id :bigint(8)
#  quoted_status_id  :bigint(8)
#  status_id         :bigint(8)        not null
#
class Quote < ApplicationRecord
  include Paginable
  include Quote::NativePendingInsert
  include Quote::NativeAcceptance

  has_one :notification, as: :activity, dependent: :destroy

  BACKGROUND_REFRESH_INTERVAL = 1.week.freeze
  REFRESH_DEADLINE = 6.hours

  enum :state,
       { pending: 0, accepted: 1, rejected: 2, revoked: 3, deleted: 4 },
       validate: true

  belongs_to :status
  belongs_to :quoted_status, class_name: 'Status', optional: true

  belongs_to :account
  belongs_to :quoted_account, class_name: 'Account', optional: true

  before_validation :set_accounts
  before_validation :set_activity_uri, on: :create, if: -> { account.local? && quoted_account&.remote? }
  validates :activity_uri, presence: true, if: -> { account.local? && quoted_account&.remote? }
  validates :approval_uri, absence: true, if: -> { quoted_account&.local? }
  validate :validate_visibility
  validate :validate_original_quoted_status

  after_create_commit :increment_counter_caches!
  after_destroy_commit :decrement_counter_caches!
  after_update_commit :update_counter_caches!

  # Only the callbacks declared by this model (and its stock ancestors) may
  # participate in a save without a Rails transaction.
  STANDALONE_ACCEPTANCE_CALLBACKS = %i(validation validate save update before_commit commit rollback).index_with do |event|
    get_callbacks(event).to_a.freeze
  end.freeze
  private_constant :STANDALONE_ACCEPTANCE_CALLBACKS

  def accept!(approval_uri: nil, native_sql: false)
    previous_native_acceptance = @native_quote_acceptance
    marked = native_sql && approval_uri.nil? && native_quote_acceptance_available?
    @native_quote_acceptance = marked if marked || previous_native_acceptance
    if approval_uri.present?
      update!(state: :accepted, approval_uri:)
    elsif !marked || !try_standalone_quote_acceptance
      update!(state: :accepted)
    end

    reset_parent_cache! if attribute_previously_changed?(:state)
  ensure
    @native_quote_acceptance = previous_native_acceptance if marked || previous_native_acceptance
  end

  def reject!
    if accepted?
      update!(state: :revoked, approval_uri: nil)
    elsif !revoked?
      update!(state: :rejected, approval_uri: nil)
    end
  end

  def acceptable?
    accepted? || !legacy?
  end

  def ensure_quoted_access(native_sql: false)
    marked_mention = nil
    mentions = status.mentions
    quotee = quoted_account
    if native_sql && pending? && persisted? && !legacy? && quotee.instance_of?(Account) && quotee.persisted? && quotee.local? && Mention.native_quote_access_available?
      if instance_of?(Quote) && !Quote.current_scope && !Quote.global_current_scope && !Quote.default_scopes?
        standalone = Mention::NativeQuoteAccess.create_standalone(mentions, quotee, status_id:, quoted_account_id:)
        return standalone if standalone
      end

      mentions.create!(account: quotee, silent: true) do |mention|
        marked_mention = mention
        mention.native_quote_silent_access = true
      end
    else
      mentions.create!(account: quotee, silent: true)
    end
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    nil
  ensure
    marked_mention.native_quote_silent_access = false if marked_mention
  end

  def schedule_refresh_if_stale!
    return unless quoted_status_id.present? && approval_uri.present? && updated_at <= BACKGROUND_REFRESH_INTERVAL.ago

    ActivityPub::QuoteRefreshWorker.perform_in(rand(REFRESH_DEADLINE), id)
  end

  def sign?
    true
  end

  private

  def stock_acceptance_callbacks?
    STANDALONE_ACCEPTANCE_CALLBACKS.all? { |event, callbacks| self.class.__callbacks[event].to_a == callbacks }
  end

  def reset_parent_cache!
    return if status_id.nil?

    Rails.cache.delete("v3:statuses/#{status_id}")

    # This clears the web cache for the ActivityPub representation
    Rails.cache.delete("statuses/show:v3:statuses/#{status_id}")
  end

  def set_accounts
    self.account = status.account
    self.quoted_account = quoted_status&.account
  end

  def validate_visibility
    return if account_id == quoted_account_id || quoted_status.nil? || quoted_status.distributable?

    errors.add(:quoted_status_id, :visibility_mismatch)
  end

  def validate_original_quoted_status
    errors.add(:quoted_status_id, :reblog_unallowed) if quoted_status&.reblog?
  end

  def set_activity_uri
    self.activity_uri = [ActivityPub::TagManager.instance.uri_for(account), '/quote_requests/', SecureRandom.uuid].join
  end

  def increment_counter_caches!
    return unless accepted?

    quoted_status&.increment_count!(:quotes_count)
  end

  def decrement_counter_caches!
    return unless accepted?

    quoted_status&.decrement_count!(:quotes_count)
  end

  def update_counter_caches!
    return if legacy? || !state_previously_changed?

    if accepted?
      target = quoted_status
      if @native_quote_acceptance && state_before_last_save == 'pending' && target.instance_of?(Status) && !target.frozen?
        target.increment_quote_count_with_native_sql!
      else
        target&.increment_count!(:quotes_count)
      end
    else
      # TODO: are there cases where this would not be correct?
      quoted_status&.decrement_count!(:quotes_count)
    end
  end
end
