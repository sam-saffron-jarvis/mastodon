# frozen_string_literal: true

module Polls
  # A ballot is not an AR record. Its parent Poll still owns validation of
  # tallies, its optimistic lock, and status-cache invalidation.
  class Vote
    include ActiveModel::Model
    include ActiveModel::Attributes

    attribute :id, :integer, limit: 8
    attribute :choice, :integer, default: 0
    attribute :uri, :string

    attr_accessor :account, :poll, :duplicate_snapshot

    validates :account, :poll, :choice, presence: true
    validates_with VoteValidator

    delegate :local?, to: :account
    delegate :multiple?, :expired?, to: :poll, prefix: true

    def self.i18n_scope = :activerecord
    def self.model_name = (@model_name ||= ActiveModel::Name.new(self, nil, 'PollVote'))

    def self.create!(**attributes)
      new(**attributes).tap(&:save!)
    end

    def object_type = :vote
    def account_id = account&.id
    def poll_id = poll&.id

    def duplicate?
      return duplicate_snapshot unless duplicate_snapshot.nil?
      return false unless poll_id && account_id

      query = PollVoteQueries::Duplicate
      params = { poll_id:, account_id: }
      parts = []
      if poll_multiple?
        # AR treats an out-of-range integer predicate as unsatisfiable. The
        # option bounds validator still emits the original invalid-choice error.
        return false unless choice.between?(-(2**31), (2**31) - 1)

        params[:choice] = choice
        parts << :choice
      end
      if id
        params[:except_id] = id
        parts << :except_id
      end
      PollVoteRepository.run(query.variant(*parts), **params).present?
    end

    def save!
      ApplicationRecord.transaction do
        raise Mastodon::Persistence::RecordInvalid, self unless valid?

        self.id = PollVoteRepository.run(PollVoteQueries::Insert, poll_id:, account_id:, choice:, uri:, now: PollVoteRepository.timestamp)
        ApplicationRecord.with_connection { |connection| connection.add_transaction_record(CommitEffect.new(self)) }
      end
      true
    rescue PG::ForeignKeyViolation => e
      raise Mastodon::Persistence::InvalidForeignKey, e.message
    rescue PG::NotNullViolation => e
      raise Mastodon::Persistence::NotNullViolation, e.message
    end

    def increment_counter_cache
      poll.cached_tallies[choice] = (poll.cached_tallies[choice] || 0) + 1
      poll.save
    rescue Mastodon::Persistence::StaleObjectError
      poll.reload
      retry
    end
  end
end
