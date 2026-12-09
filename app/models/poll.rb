# frozen_string_literal: true

# == Schema Information
#
# Table name: polls
#
#  id              :bigint(8)        not null, primary key
#  cached_tallies  :bigint(8)        default([]), not null, is an Array
#  expires_at      :datetime
#  hide_totals     :boolean          default(FALSE), not null
#  last_fetched_at :datetime
#  lock_version    :integer          default(0), not null
#  multiple        :boolean          default(FALSE), not null
#  options         :string           default([]), not null, is an Array
#  voters_count    :bigint(8)
#  votes_count     :bigint(8)        default(0), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  account_id      :bigint(8)        not null
#  status_id       :bigint(8)        not null
#

class Poll < ApplicationRecord
  include Expireable

  MAKE_FETCH_HAPPEN = 1.minute

  belongs_to :account
  belongs_to :status

  has_many :notifications, as: :activity, dependent: :destroy

  validates :options, presence: true
  validates :expires_at, presence: true, if: :local?
  validates_with PollOptionsValidator, if: :local?
  validates_with PollExpirationValidator, if: -> { local? && expires_at_changed? }

  before_validation :prepare_options, if: :local?
  before_validation :prepare_votes_count
  before_validation :prepare_cached_tallies

  # Keep the explicit delete before dependent notifications; the FK still
  # cascades for callback-free poll deletion.
  before_destroy :delete_votes, prepend: true

  after_commit :reset_parent_cache, on: :update

  def loaded_options
    options.map.with_index { |title, key| Option.new(self, key.to_s, title, show_totals_now? ? (cached_tallies[key] || 0) : nil) }
  end

  def possibly_stale?
    remote? && last_fetched_before_expiration? && time_passed_since_last_fetch?
  end

  def voted?(account, source: nil)
    account.id == account_id || vote_exists?(account, source:)
  end

  def own_votes(account, source: nil)
    PollVoteRepository.choices(id, account.id, source:)
  end

  def vote_exists?(account, source: nil)
    PollVoteRepository.voted?(id, account.id, source:)
  end

  def votes_exist?
    id.present? && PollVoteRepository.run(PollVoteQueries::Exists, poll_id: id).present?
  end

  delegate :local?, :remote?, to: :account

  def emojis(source: nil)
    @emojis ||= begin
      domain = source.respond_to?(:poll_owner) ? source.poll_owner(self) { account }.domain : emoji_domain
      CustomEmoji.from_text(options.join(' '), domain, source:)
    end
  end

  class Option < ActiveModelSerializers::Model
    attributes :id, :title, :votes_count, :poll

    def initialize(poll, id, title, votes_count)
      super(
        poll: poll,
        id: id,
        title: title,
        votes_count: votes_count,
      )
    end
  end

  def reset_votes!
    self.cached_tallies = options.map { 0 }
    self.votes_count = 0
    self.voters_count = 0
    delete_votes unless new_record?
  end

  private

  def emoji_domain
    account.domain
  end

  def delete_votes
    PollVoteRepository.run(PollVoteQueries::DeleteForPoll, poll_id: id)
  end

  def prepare_cached_tallies
    self.cached_tallies = options.map { 0 } if cached_tallies.empty?
  end

  def prepare_votes_count
    self.votes_count = cached_tallies.sum unless cached_tallies.empty?
  end

  def prepare_options
    self.options = options.map(&:strip).compact_blank
  end

  def reset_parent_cache
    return if status_id.nil?

    Rails.cache.delete("v3:statuses/#{status_id}")
  end

  def last_fetched_before_expiration?
    last_fetched_at.nil? || expires_at.nil? || last_fetched_at < expires_at
  end

  def time_passed_since_last_fetch?
    last_fetched_at.nil? || last_fetched_at < MAKE_FETCH_HAPPEN.ago
  end

  def show_totals_now?
    expired? || !hide_totals?
  end
end
